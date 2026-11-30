import Foundation
import Combine
import SwiftUI
import UIKit

#if canImport(Supabase)
import Supabase
#endif

@MainActor
final class ScheduleViewModel: ObservableObject {
    @Published private(set) var tasks: [FamilyTask] = []

    /// 未按成员筛选的日程任务（深链等需完整集合）。
    var allScheduledTasks: [FamilyTask] {
        tasks.filter(\.isScheduledCalendarTask)
    }

    /// 日程 Tab：仅 `task_type == scheduled`（历史 `nil` 视为 scheduled），排除生日等系统任务；已套用成员头像筛选。
    var scheduledTasks: [FamilyTask] {
        filterScheduledTasks(allScheduledTasks)
    }

    /// 待办 Tab：`task_type == flexible`（排除账本行）。
    var flexibleTasks: [FamilyTask] {
        tasks.filter(\.isFlexibleTodoCandidate)
    }
    /// 当前群组下活跃成员（`household_memberships`），用于列表「谁去办」解析。
    @Published private(set) var householdMembers: [HouseholdMembership] = []
    /// 当前群组档案（`family_profiles`），用于列表「为了谁」头像。
    @Published private(set) var familyProfiles: [FamilyProfile] = []
    /// 日程成员筛选：选中的筛选项 id（正式=membership id，虚拟=profile id）；切换家庭后默认全选。
    @Published private(set) var selectedMemberFilterIds: Set<UUID> = []
    /// 下次花名册更新时全选成员（切换家庭 / 首次加载）。
    private var shouldSelectAllMembersOnNextRoster = true

    /// 筛选条：活跃正式成员 + 当前家庭虚拟档案。
    var scheduleFilterMembers: [ScheduleFilterMember] {
        Self.makeScheduleFilterMembers(
            memberships: householdMembers,
            profiles: familyProfiles
        )
    }
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    /// 当前查看上下文下是否已完成至少一次任务拉取（用于避免启动时空态 ↔ 有数据闪烁）。
    @Published private(set) var hasCompletedInitialScheduleLoad = false
    private var lastTaskLoadContextToken: String?
    /// 在 `task_attachments` 中有附件的任务 id（用于卡片角标）。
    @Published private(set) var taskIDsWithAttachments: Set<UUID> = []
    /// 附件仍在后台上传时的乐观标记；`refreshAttachmentPresence` 会与服务端结果合并。
    private var pendingOptimisticAttachmentTaskIDs: Set<UUID> = []
    /// 列表滚动时当前视野内的月份（用于顶栏动态标题）。
    @Published var currentVisibleDate: Date = Calendar.current.startOfDay(for: Date())

    // MARK: - AI 识图创建任务

    @Published var isShowingCamera = false
    @Published var isAIProcessing = false
    @Published var prefilledTaskForAI: AIPrefilledTaskDraft?
    @Published var aiProcessingError: String?
    @Published var pendingCropContext: AIPhotoCropPendingContext?

    private let aiTaskParserService = AITaskParserService()
    private var recognitionGeneration = UUID()
    private var recognitionTask: Task<Void, Never>?
    enum PhotoRecognitionMode {
        case apple, cloud, editableText
    }

    private struct PhotoRecognitionInput {
        let jpeg: Data
        let attachmentImage: UIImage
        let region: NormalizedCropQuad
        let source: AIPhotoTaskCreationLogger.CaptureSource
        let selectedDay: Date
        let referenceDate: Date
        let timeZone: TimeZone
        let locale: Locale
    }

    private var pendingPhoto: PhotoRecognitionInput?
    var hasPendingPhoto: Bool { pendingPhoto != nil }

    func cancelPendingPhoto() {
        recognitionGeneration = UUID()
        recognitionTask?.cancel()
        recognitionTask = nil
        isAIProcessing = false
        pendingPhoto = nil
        aiProcessingError = nil
    }

    func retryPhotoRecognition(hasPremiumAccess: Bool, mode: PhotoRecognitionMode) {
        guard let pendingPhoto else { return }
        startPhotoRecognition(pendingPhoto, hasPremiumAccess: hasPremiumAccess, mode: mode)
    }

    func presentRecognizedTask(_ task: AIParsedTaskPayload, image: UIImage? = nil, jpeg: Data? = nil, sourceText: String? = nil) {
        let match = AIParticipantHintMatcher.match(hints: task.participantHints, profiles: familyProfiles, memberships: householdMembers)
        var notes = task.description ?? ""
        if !task.participantHints.isEmpty {
            notes += "\n参与人（请核对）：" + task.participantHints.joined(separator: "、")
        }
        if let sourceText, !sourceText.isEmpty { notes += "\n识别原文：\n" + sourceText }
        prefilledTaskForAI = AIPrefilledTaskDraft(title: task.title, description: notes.isEmpty ? nil : notes,
            dueDate: task.dueDate, endDatetime: task.endDatetime, isAllDay: task.isAllDay,
            durationMinutes: task.durationMinutes, costDisplay: task.costDisplayString,
            locationName: task.spatialKeywords, assigneeMembershipIds: match.assigneeMembershipIds,
            targetProfileIds: match.targetProfileIds, isPriorityUrgent: task.isPriorityUrgent,
            prefersFlexibleTask: task.prefersFlexibleTask || task.dueDate == nil,
            attachmentImage: image, attachmentJPEGData: jpeg)
    }

    private let taskService: TaskDataService
    private let membershipService: HouseholdMembershipDataService
    private let familyProfileService: FamilyProfileDataService
    private var currentHouseholdId: UUID?
    /// 多组织查看集合；为空时回退 `currentHouseholdId`。
    private var viewHouseholdIds: [UUID] = []
    /// 避免在仅切换日期时重复拉取成员与档案。
    private var rosterLoadedForHouseholdId: UUID?

    #if canImport(Supabase)
    private var tasksRealtimeChannel: RealtimeChannelV2?
    private var tasksRealtimeSubscription: RealtimeSubscription?
    #endif

    /// Realtime 防抖：批量写入（如循环任务）时合并为单次拉取。
    private var realtimeRefreshTask: Task<Void, Never>?

    private var rosterChangeCancellable: AnyCancellable?
    private var disbandCancellable: AnyCancellable?
    private var attachmentChangeCancellable: AnyCancellable?

    init(
        taskService: TaskDataService,
        membershipService: HouseholdMembershipDataService,
        familyProfileService: FamilyProfileDataService
    ) {
        self.taskService = taskService
        self.membershipService = membershipService
        self.familyProfileService = familyProfileService

        rosterChangeCancellable = NotificationCenter.default
            .publisher(for: .scheduleHouseholdRosterDidChange)
            .compactMap { notification in
                notification.object as? UUID
            }
            .sink { [weak self] householdId in
                Task { @MainActor [weak self] in
                    await self?.refreshHouseholdRosterIfMatchesPostedHousehold(householdId)
                }
            }

        disbandCancellable = NotificationCenter.default
            .publisher(for: .householdDidDisband)
            .compactMap { $0.object as? UUID }
            .sink { [weak self] householdId in
                Task { @MainActor [weak self] in
                    self?.purgeLocalDataForDisbandedHousehold(householdId)
                }
            }

        attachmentChangeCancellable = NotificationCenter.default
            .publisher(for: .taskAttachmentsDidChange)
            .sink { [weak self] note in
                Task { @MainActor [weak self] in
                    self?.applyAttachmentChangeNotification(note)
                }
            }
    }

    func setHouseholdContext(_ householdId: UUID?) {
        let previous = currentHouseholdId
        if previous != householdId { cancelPendingPhoto(); prefilledTaskForAI = nil }
        currentHouseholdId = householdId
        if previous != householdId {
            // 切换家庭后等花名册到位再默认全选。
            selectedMemberFilterIds = []
            shouldSelectAllMembersOnNextRoster = true
        }
        if householdId == nil {
            tasks = []
            taskIDsWithAttachments = []
            pendingOptimisticAttachmentTaskIDs = []
            householdMembers = []
            familyProfiles = []
            selectedMemberFilterIds = []
            shouldSelectAllMembersOnNextRoster = true
            rosterLoadedForHouseholdId = nil
            invalidateScheduleLoadPresentation()
            publishScheduleWidgetSnapshot()
        } else if previous != householdId {
            taskIDsWithAttachments = []
            pendingOptimisticAttachmentTaskIDs = []
            if rosterLoadedForHouseholdId != householdId {
                rosterLoadedForHouseholdId = nil
            }
        } else if rosterLoadedForHouseholdId != householdId {
            rosterLoadedForHouseholdId = nil
        }
        if previous != householdId, householdId != nil {
            invalidateScheduleLoadPresentation()
        }
    }

    func toggleMemberFilter(id filterId: UUID) {
        var next = selectedMemberFilterIds
        if next.contains(filterId) {
            next.remove(filterId)
        } else {
            next.insert(filterId)
        }
        selectedMemberFilterIds = next
    }

    private func reconcileMemberFilterAfterRosterUpdate() {
        let allIds = Set(scheduleFilterMembers.map(\.id))
        if shouldSelectAllMembersOnNextRoster {
            selectedMemberFilterIds = allIds
            // 缓存可能早于网络；仅在已有成员时清 flag，空花名册留给后续网络结果继续全选。
            if allIds.isEmpty == false {
                shouldSelectAllMembersOnNextRoster = false
            }
        } else {
            selectedMemberFilterIds = selectedMemberFilterIds.intersection(allIds)
        }
    }

    private func filterScheduledTasks(_ tasks: [FamilyTask]) -> [FamilyTask] {
        let filterMembers = scheduleFilterMembers
        let allIds = Set(filterMembers.map(\.id))
        guard allIds.isEmpty == false else { return tasks }
        guard selectedMemberFilterIds.isEmpty == false else { return [] }
        if selectedMemberFilterIds == allIds {
            return tasks
        }
        let selectedMembers = filterMembers.filter { selectedMemberFilterIds.contains($0.id) }
        let selectedMembershipIds = Set(selectedMembers.compactMap(\.membershipId))
        let selectedProfileIds = Set(selectedMembers.compactMap(\.profileId))
        return tasks.filter { task in
            taskMatchesMemberFilter(
                task,
                selectedMembershipIds: selectedMembershipIds,
                selectedProfileIds: selectedProfileIds
            )
        }
    }

    private func taskMatchesMemberFilter(
        _ task: FamilyTask,
        selectedMembershipIds: Set<UUID>,
        selectedProfileIds: Set<UUID>
    ) -> Bool {
        if task.involvesWholeHousehold {
            return true
        }
        if let ids = task.involvedMemberIds,
           ids.contains(where: { selectedMembershipIds.contains($0) }) {
            return true
        }
        if let multi = task.targetProfileIds,
           multi.contains(where: { selectedProfileIds.contains($0) }) {
            return true
        }
        if let single = task.targetProfileId, selectedProfileIds.contains(single) {
            return true
        }
        return false
    }

    /// 正式成员（有活跃 membership）+ 虚拟档案（无 membership）；每人一条。
    static func makeScheduleFilterMembers(
        memberships: [HouseholdMembership],
        profiles: [FamilyProfile]
    ) -> [ScheduleFilterMember] {
        let activeMemberships = memberships.filter { $0.isActiveMembership() }
        let membershipByProfileId = Dictionary(
            activeMemberships.compactMap { membership -> (UUID, HouseholdMembership)? in
                guard let profileId = membership.profileId else { return nil }
                return (profileId, membership)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let membershipByUserId = Dictionary(
            activeMemberships.compactMap { membership -> (UUID, HouseholdMembership)? in
                guard let userId = membership.userId else { return nil }
                return (userId, membership)
            },
            uniquingKeysWith: { first, _ in first }
        )

        var items: [ScheduleFilterMember] = []
        var usedMembershipIds = Set<UUID>()
        var usedProfileIds = Set<UUID>()

        let sortedProfiles = profiles.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }

        for profile in sortedProfiles {
            let membership =
                membershipByProfileId[profile.id]
                ?? profile.userId.flatMap { membershipByUserId[$0] }
                ?? profile.primaryMembership.flatMap { candidate in
                    activeMemberships.contains(where: { $0.id == candidate.id }) ? candidate : nil
                }

            if let membership {
                usedMembershipIds.insert(membership.id)
                usedProfileIds.insert(profile.id)
                items.append(
                    ScheduleFilterMember(
                        id: membership.id,
                        membershipId: membership.id,
                        profileId: profile.id,
                        displayName: MemberDisplayName.displayName(for: membership, profiles: profiles),
                        avatarURL: profile.avatarUrl.flatMap { URL(string: $0) },
                        isVirtual: false
                    )
                )
            } else if profile.isVirtualUser {
                usedProfileIds.insert(profile.id)
                items.append(
                    ScheduleFilterMember(
                        id: profile.id,
                        membershipId: nil,
                        profileId: profile.id,
                        displayName: MemberDisplayName.nonEmpty(profile.displayName),
                        avatarURL: profile.avatarUrl.flatMap { URL(string: $0) },
                        isVirtual: true
                    )
                )
            }
        }

        let orphanMemberships = activeMemberships
            .filter { usedMembershipIds.contains($0.id) == false }
            .sorted { $0.createdAt < $1.createdAt }
        for membership in orphanMemberships {
            let profile = MemberDisplayName.profile(for: membership, in: profiles)
            items.append(
                ScheduleFilterMember(
                    id: membership.id,
                    membershipId: membership.id,
                    profileId: membership.profileId ?? profile?.id,
                    displayName: MemberDisplayName.displayName(for: membership, profiles: profiles),
                    avatarURL: profile?.avatarUrl.flatMap { URL(string: $0) },
                    isVirtual: false
                )
            )
        }

        return items
    }

    func setViewHouseholdIds(_ ids: [UUID]) {
        let previousToken = taskLoadContextToken(for: viewHouseholdIds)
        viewHouseholdIds = ids
        let nextToken = taskLoadContextToken(for: ids)
        if previousToken != nextToken {
            invalidateScheduleLoadPresentation()
        }
    }

    /// 首次加载完成前：日程 Tab 展示全屏 loading，不渲染周条/空态引导。
    var shouldBlockSchedulePresentation: Bool {
        hasCompletedInitialScheduleLoad == false
    }

    private func taskLoadContextToken(for householdIds: [UUID]) -> String {
        householdIds.map { $0.uuidString.lowercased() }.sorted().joined(separator: "|")
    }

    private func invalidateScheduleLoadPresentation() {
        ScheduleFreezeProbe.log("invalidateScheduleLoadPresentation", [
            "taskCount": "\(tasks.count)",
            "wasCompleted": hasCompletedInitialScheduleLoad ? "1" : "0",
        ])
        hasCompletedInitialScheduleLoad = false
        lastTaskLoadContextToken = nil
    }

    private var effectiveViewHouseholdIds: [UUID] {
        if viewHouseholdIds.isEmpty == false { return viewHouseholdIds }
        if let currentHouseholdId { return [currentHouseholdId] }
        return []
    }

    private static func tasksCacheKey(for householdId: UUID) -> String {
        HouseholdLocalCache.tasksCacheKey(for: householdId)
    }

    func loadTasks(silent: Bool = false) async {
        let probe = ScheduleFreezeProbe.begin("loadTasks", [
            "silent": silent ? "1" : "0",
            "taskCount": "\(tasks.count)",
            "hasCompletedInitial": hasCompletedInitialScheduleLoad ? "1" : "0",
        ])
        defer {
            publishScheduleWidgetSnapshot()
            ScheduleFreezeProbe.end(probe, "loadTasks", [
                "silent": silent ? "1" : "0",
                "taskCount": "\(tasks.count)",
                "hasCompletedInitial": hasCompletedInitialScheduleLoad ? "1" : "0",
                "isLoading": isLoading ? "1" : "0",
                "blockPresentation": shouldBlockSchedulePresentation ? "1" : "0",
            ])
        }
        let householdIds = effectiveViewHouseholdIds
        guard householdIds.isEmpty == false else {
            tasks = []
            hasCompletedInitialScheduleLoad = true
            if !silent {
                errorMessage = AppLocalized.localized(L10n.Family.noGroupIsCurrentlySelected)
            }
            return
        }

        let contextToken = taskLoadContextToken(for: householdIds)
        let contextChanged = lastTaskLoadContextToken != contextToken
        if contextChanged {
            lastTaskLoadContextToken = contextToken
            hasCompletedInitialScheduleLoad = false
            ScheduleFreezeProbe.log("loadTasks.contextChangedCleared", [
                "householdCount": "\(householdIds.count)",
            ])
            // 先清再灌缓存，避免短暂混入上一组组织的任务。
            tasks = []
        }

        var restoredFromDisk = false
        // 本地优先：每次加载都并入磁盘，避免离线 Outbox 写入后日程列表不更新。
        for householdId in householdIds {
            if await restoreTasksFromDiskIfNeeded(
                householdId: householdId,
                allowWhenSilent: true,
                merge: true
            ) {
                restoredFromDisk = true
            }
        }

        // 已有本地数据：立刻放开日程 UI，后台继续拉网，不再转全屏菊花。
        if tasks.isEmpty == false {
            hasCompletedInitialScheduleLoad = true
        }

        let primaryId = currentHouseholdId ?? householdIds[0]
        if rosterLoadedForHouseholdId != primaryId {
            await loadHouseholdRosterFromCache(in: primaryId)
        }

        let showBlockingLoad = !silent && tasks.isEmpty
        if showBlockingLoad {
            isLoading = true
            errorMessage = nil
        }
        defer {
            if showBlockingLoad {
                isLoading = false
            }
            hasCompletedInitialScheduleLoad = true
        }

        guard await NetworkMonitor.shared.isConnected else {
            if restoredFromDisk || tasks.isEmpty == false {
                errorMessage = nil
            }
            #if DEBUG
            print("[ScheduleViewModel] loadTasks skipped reason=offline households=\(householdIds.count) tasks=\(tasks.count)")
            #endif
            return
        }

        await LocalFirstSyncCoordinator.flushOutboxesOnly(reason: "scheduleLoadTasks")

        do {
            if rosterLoadedForHouseholdId != primaryId {
                await loadHouseholdRosterFromNetwork(in: primaryId)
            }
            var merged: [FamilyTask] = []
            var seen = Set<UUID>()
            let service = taskService
            try await withThrowingTaskGroup(of: [FamilyTask].self) { group in
                for householdId in householdIds {
                    group.addTask {
                        try await service.fetchTasks(in: householdId)
                    }
                }
                for try await batch in group {
                    for task in batch where seen.insert(task.id).inserted {
                        merged.append(task)
                    }
                }
            }
            var mergedByHousehold: [UUID: [FamilyTask]] = [:]
            for householdId in householdIds {
                let subset = merged.filter { $0.householdId == householdId }
                let reconciled = TaskLocalWriteSupport.mergeFetchedTasks(subset, householdId: householdId)
                mergedByHousehold[householdId] = reconciled
                LocalCacheManager.shared.save(reconciled, forKey: Self.tasksCacheKey(for: householdId))
            }
            merged = householdIds.flatMap { mergedByHousehold[$0] ?? [] }
            let tasksChanged = CacheFirstContent.areTasksEquivalent(tasks, merged) == false
            if tasksChanged {
                tasks = merged
                if yearCalendarSnapshot != nil {
                    rebuildYearViewSnapshot(locale: AppSettingsManager.shared.appLocale)
                }
            }
            await refreshAttachmentPresence(for: merged)
            if !silent {
                errorMessage = nil
            }
            #if DEBUG
            print("[ScheduleViewModel] loadTasks ok households=\(householdIds.count) count=\(merged.count) changed=\(tasksChanged)")
            #endif
        } catch {
            #if DEBUG
            print("[ScheduleViewModel] loadTasks failed error=\(error.localizedDescription)")
            #endif
            if !silent {
                if restoredFromDisk == false, tasks.isEmpty {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    func taskHasAttachments(_ task: FamilyTask) -> Bool {
        task.hasAttachmentURLs || taskIDsWithAttachments.contains(task.id)
    }

    private func applyAttachmentChangeNotification(_ note: Notification) {
        let strings = note.userInfo?["taskIdStrings"] as? [String] ?? []
        let ids = Set(strings.compactMap(UUID.init(uuidString:)))
        guard ids.isEmpty == false else { return }
        let removed = note.userInfo?["removed"] as? Bool ?? false
        if removed {
            pendingOptimisticAttachmentTaskIDs.subtract(ids)
            taskIDsWithAttachments.subtract(ids)
        } else {
            pendingOptimisticAttachmentTaskIDs.formUnion(ids)
            taskIDsWithAttachments.formUnion(ids)
        }
    }

    private func refreshAttachmentPresence(for tasks: [FamilyTask]) async {
        let ids = tasks.map(\.id)
        guard ids.isEmpty == false else {
            taskIDsWithAttachments = []
            pendingOptimisticAttachmentTaskIDs = []
            return
        }
        do {
            let found = try await TaskAttachmentSupabaseSupport.fetchTaskIDsHavingAttachments(taskIDs: ids)
            // 服务端已确认的从乐观集合去掉；其余乐观标记在上传完成前继续显示角标。
            pendingOptimisticAttachmentTaskIDs.subtract(found)
            taskIDsWithAttachments = found.union(pendingOptimisticAttachmentTaskIDs)
            #if DEBUG
            print("[ScheduleViewModel] attachment presence count=\(found.count)/\(ids.count) optimistic=\(pendingOptimisticAttachmentTaskIDs.count)")
            #endif
        } catch {
            #if DEBUG
            print("[ScheduleViewModel] attachment presence fetch failed: \(error.localizedDescription)")
            #endif
            // 保留已有集合，并叠加上 attachment_urls 回退（由 taskHasAttachments 处理）
        }
    }

    /// 非 silent 加载或列表为空时（含 silent 离线刷新）尝试恢复磁盘任务快照。
    private func restoreTasksFromDiskIfNeeded(
        householdId: UUID,
        allowWhenSilent: Bool,
        merge: Bool = false
    ) async -> Bool {
        guard allowWhenSilent || tasks.isEmpty || merge else { return false }
        guard let cached = await HouseholdLocalCache.loadTasks(for: householdId) else {
            return false
        }
        if merge {
            var seen = Set(tasks.map(\.id))
            var next = tasks
            for task in cached where seen.insert(task.id).inserted {
                next.append(task)
            }
            tasks = next
        } else {
            tasks = cached
        }
        errorMessage = nil
        return true
    }

    private func loadHouseholdRosterFromCache(in householdId: UUID) async {
        guard rosterLoadedForHouseholdId != householdId else { return }
        guard let snapshot = await HouseholdLocalCache.loadMembers(for: householdId) else {
            return
        }
        let filtered = snapshot.filteredToActiveMembers(in: householdId)
        HouseholdLocalCache.applyRosterSnapshot(
            filtered,
            to: &householdMembers,
            familyProfiles: &familyProfiles
        )
        reconcileMemberFilterAfterRosterUpdate()
        rosterLoadedForHouseholdId = householdId
    }

    private func loadHouseholdRosterFromNetwork(in householdId: UUID) async {
        do {
            let roster = try await membershipService.fetchMemberRoster(in: householdId, activeOnly: true)
                .filteredToActiveMembers(in: householdId)
            familyProfiles = roster.profiles
            let embedded = FamilyProfile.uniqueMembershipsFlattened(from: roster.profiles)
            let embeddedIds = Set(embedded.map(\.id))
            let orphans = roster.memberships.filter { embeddedIds.contains($0.id) == false }
            let merged = embedded + orphans
            householdMembers = merged
                .filter { $0.isActiveMembership() }
                .sorted { $0.createdAt < $1.createdAt }
            reconcileMemberFilterAfterRosterUpdate()
            rosterLoadedForHouseholdId = householdId
        } catch {
            if rosterLoadedForHouseholdId != householdId {
                householdMembers = []
                familyProfiles = []
                reconcileMemberFilterAfterRosterUpdate()
            }
        }
    }

    /// 群组页写入成员/档案后调用：`householdId` 须与当前日程上下文一致。
    func refreshHouseholdRosterIfMatchesPostedHousehold(_ householdId: UUID?) async {
        guard let householdId, householdId == currentHouseholdId else { return }
        rosterLoadedForHouseholdId = nil
        await loadHouseholdRosterFromNetwork(in: householdId)
    }

    func purgeLocalDataForDisbandedHousehold(_ householdId: UUID) {
        tasks = []
        householdMembers = []
        familyProfiles = []
        selectedMemberFilterIds = []
        shouldSelectAllMembersOnNextRoster = true
        rosterLoadedForHouseholdId = nil
        invalidateScheduleLoadPresentation()
        if currentHouseholdId == householdId {
            currentHouseholdId = nil
        }
        LocalCacheManager.shared.remove(forKey: Self.tasksCacheKey(for: householdId))
        #if canImport(Supabase)
        Task {
            await stopRealtimeListener()
        }
        #endif
    }

    #if canImport(Supabase)
    func setupRealtimeListener() async {
        await stopRealtimeListener()
        guard await NetworkMonitor.shared.isConnected else { return }
        guard let householdId = currentHouseholdId else { return }

        let client = SupabaseManager.shared.client
        let channelTopic = "public:tasks:\(householdId.uuidString.lowercased())"
        let channel = client.realtimeV2.channel(channelTopic)
        tasksRealtimeChannel = channel

        let filter = "household_id=eq.\(householdId.uuidString.lowercased())"
        tasksRealtimeSubscription = channel.onPostgresChange(
            AnyAction.self,
            schema: "public",
            table: "tasks",
            filter: filter
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedRealtimeReload()
            }
        }

        do {
            try await channel.subscribeWithError()
        } catch {
            tasksRealtimeSubscription?.cancel()
            tasksRealtimeSubscription = nil
            tasksRealtimeChannel = nil
        }
    }

    func stopRealtimeListener() async {
        realtimeRefreshTask?.cancel()
        realtimeRefreshTask = nil

        tasksRealtimeSubscription?.cancel()
        tasksRealtimeSubscription = nil

        guard let channel = tasksRealtimeChannel else { return }
        tasksRealtimeChannel = nil
        await SupabaseManager.shared.client.realtimeV2.removeChannel(channel)
    }
    #else
    func setupRealtimeListener() async {}
    func stopRealtimeListener() async {}
    #endif

    private func scheduleDebouncedRealtimeReload() {
        realtimeRefreshTask?.cancel()
        realtimeRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await self.loadTasks(silent: true)
        }
    }

    func clearErrorMessage() {
        errorMessage = nil
    }

    func presentErrorMessage(_ message: String) {
        errorMessage = message
    }

    func createTask(_ task: FamilyTask) async {
        guard let householdId = currentHouseholdId else {
            errorMessage = AppLocalized.localized(L10n.Family.noGroupIsCurrentlySelected)
            return
        }
        guard task.householdId == householdId else {
            errorMessage = AppLocalized.localized(L10n.Schedule.failedToSaveTaskInconsistentGroupContext)
            return
        }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let created = try await TaskLocalWriteSupport.commitCreate(task)
            applyOptimisticTaskUpsert(created)
            syncAlarms(for: created)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateTask(_ task: FamilyTask) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let updated = try await TaskLocalWriteSupport.commitUpdate(task)
            applyOptimisticTaskUpsert(updated)
            syncAlarms(for: updated)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyOptimisticTaskUpsert(_ task: FamilyTask) {
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index] = task
        } else {
            tasks.append(task)
        }
        tasks.sort { lhs, rhs in
            (lhs.dueDate ?? lhs.createdAt) < (rhs.dueDate ?? rhs.createdAt)
        }
        publishScheduleWidgetSnapshot()
    }

    private var viewerProfileId: UUID?

    func setViewerProfileId(_ profileId: UUID?) {
        viewerProfileId = profileId
        publishScheduleWidgetSnapshot()
    }

    private func publishScheduleWidgetSnapshot() {
        ScheduleWidgetPublisher.publish(
            tasks: tasks,
            householdId: currentHouseholdId,
            profileId: viewerProfileId
        )
    }

    private static func isLikelyNetworkFailure(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain { return true }
        let text = error.localizedDescription.lowercased()
        return text.contains("network")
            || text.contains("offline")
            || text.contains("timed out")
            || text.contains("internet")
    }

    func displayTitle(for task: FamilyTask) -> String {
        TaskDisplayResolver.resolvedTitle(
            for: task,
            profiles: familyProfiles,
            locale: AppSettingsManager.shared.appLocale
        )
    }

    /// 将本地通知与任务提醒规则对齐（保存 / 导入后可调用）。
    /// 必须为**同步**方法：在首行从 `FamilyTask` 拆出 `TaskAlarmPayload`，再 `Task` 派发到通知 actor。
    /// 若把大体积 `FamilyTask` 作为 `async` 函数入参，挂起恢复后帧内副本可能损坏（更新任务时 `memcpy`/LLDB parent NULL）。
    func syncAlarms(for task: FamilyTask) {
        let payload = TaskAlarmPayload(
            schedulingFrom: task,
            profiles: familyProfiles,
            locale: AppSettingsManager.shared.appLocale
        )
        #if DEBUG
        print(
            "[ScheduleViewModel] syncAlarms 从 FamilyTask 已抽出 DTO taskId=\(task.id) payloadTaskId=\(payload.id) isAllDay=\(payload.isAllDay)"
        )
        #endif
        Task {
            await NotificationManager.shared.syncTaskAlarms(for: payload)
        }
    }

    func updateTaskStatus(taskId: UUID, to status: TaskStatus) async {
        guard let currentTask = tasks.first(where: { $0.id == taskId }) else { return }
        var updatedTask = currentTask
        updatedTask.status = status
        await updateTask(updatedTask)
    }

    /// 成员详情页状态机：仅 PATCH `status`，避免整行写入与并发覆盖。
    func patchTaskStatus(
        taskId: UUID,
        to status: TaskStatus,
        completionLocation: TaskCompletionLocation? = nil,
        actingMembershipId: UUID? = nil
    ) async throws -> FamilyTask {
        errorMessage = nil
        let snapshot = tasks.first(where: { $0.id == taskId })
        do {
            let patched = try await TaskLocalWriteSupport.commitPatchStatus(
                taskId: taskId,
                status: status,
                localTask: snapshot,
                completionLocation: completionLocation,
                actingMembershipId: actingMembershipId
            )
            applyOptimisticTaskUpsert(patched)
            if status == .completed {
                await NotificationManager.shared.cancelAllPending(for: taskId)
            } else {
                syncAlarms(for: patched)
            }
            return patched
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    func noteVisibleMonth(containing day: Date) {
        let calendar = Calendar.current
        guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: day)) else {
            return
        }
        if calendar.isDate(monthStart, equalTo: currentVisibleDate, toGranularity: .month) == false {
            currentVisibleDate = monthStart
        }
    }

    // MARK: - Year view

    @Published private(set) var yearViewSelectedYear: Int = Calendar.current.component(.year, from: Date())
    @Published private(set) var yearCalendarSnapshot: YearCalendarSnapshot?

    func setYearViewYear(_ year: Int, locale: Locale) {
        let clamped = max(1970, min(2100, year))
        yearViewSelectedYear = clamped
        rebuildYearViewSnapshot(locale: locale)
    }

    func refreshYearViewSnapshot(locale: Locale) {
        rebuildYearViewSnapshot(locale: locale)
    }

    private func rebuildYearViewSnapshot(locale: Locale) {
        let density = yearTaskDensity(for: yearViewSelectedYear)
        yearCalendarSnapshot = YearCalendarBuilder.makeSnapshot(
            year: yearViewSelectedYear,
            locale: locale,
            taskDensityByDayKey: density
        )
    }

    /// 聚合当前已加载日程在指定年份的每日任务数；避免在视图 body 中遍历任务。
    func yearTaskDensity(for year: Int) -> [String: Int] {
        YearCalendarBuilder.taskDensity(
            for: year,
            tasks: scheduledTasks,
            taskAnchor: scheduleAnchorDate(for:)
        )
    }

    private func scheduleAnchorDate(for task: FamilyTask) -> Date {
        task.dueDate ?? task.originalDueDate ?? task.createdAt
    }

    /// 列表模式智能滚动：今天首个定时日程；若无则今天之后最近一条（不含灵活待办）。
    func getTargetTaskId() -> UUID? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let sorted = scheduledTasks.sorted { listAnchorDate(for: $0) < listAnchorDate(for: $1) }

        if let todayTask = sorted.first(where: { calendar.isDate(listAnchorDate(for: $0), inSameDayAs: today) }) {
            return todayTask.id
        }

        if let futureTask = sorted.first(where: { calendar.startOfDay(for: listAnchorDate(for: $0)) > today }) {
            return futureTask.id
        }

        return nil
    }

    private func listAnchorDate(for task: FamilyTask) -> Date {
        task.dueDate ?? task.originalDueDate ?? task.createdAt
    }

    func assigneeLabel(for task: FamilyTask, locale: Locale) -> String {
        if task.involvesWholeHousehold {
            return AppLocalized.string(L10n.Common.everyone, locale: locale)
        }
        guard let ids = task.involvedMemberIds, ids.isEmpty == false else {
            return AppLocalized.string(L10n.Common.everyone, locale: locale)
        }
        let names = ids.compactMap { id in
            MemberDisplayName.displayName(
                forMembershipId: id,
                members: householdMembers,
                profiles: familyProfiles
            )
        }
        if names.isEmpty {
            if ids.count == 1 {
                return AppLocalized.string(L10n.Family.member, locale: locale)
            }
            return String(
                format: AppLocalized.string(L10n.Common.lldPeople, locale: locale),
                ids.count
            )
        }
        return names.joined(separator: ", ")
    }

    func forWhomAvatarSources(for task: FamilyTask) -> [TaskCardAvatarSource] {
        let ids = orderedTargetProfileIDs(for: task)
        guard ids.isEmpty == false else { return [] }
        let profileById = Dictionary(uniqueKeysWithValues: familyProfiles.map { ($0.id, $0) })
        return ids.compactMap { id in
            guard let profile = profileById[id] else { return nil }
            return TaskCardAvatarSource(
                id: profile.id,
                displayName: profile.displayName,
                imageURL: profile.avatarUrl.flatMap { URL(string: $0) }
            )
        }
    }

    private func orderedTargetProfileIDs(for task: FamilyTask) -> [UUID] {
        var ordered: [UUID] = []
        var seen = Set<UUID>()
        if let multi = task.targetProfileIds {
            for id in multi where seen.insert(id).inserted {
                ordered.append(id)
            }
        }
        if let single = task.targetProfileId, seen.insert(single).inserted {
            ordered.append(single)
        }
        return ordered
    }

    func deleteTask(taskId: UUID) async throws {
        errorMessage = nil
        let snapshot = tasks.first(where: { $0.id == taskId })
        let householdId = snapshot?.householdId ?? currentHouseholdId
        TaskDeleteLogger.step(
            .begin,
            source: .unknown,
            taskId: taskId,
            householdId: householdId,
            detail: "ScheduleViewModel.deleteTask local_present=\(snapshot != nil)"
        )
        guard let householdId else {
            let message = AppLocalized.localized(L10n.Family.noGroupIsCurrentlySelected)
            errorMessage = message
            let error = ScheduleViewModelError.message(message)
            TaskDeleteLogger.failure(
                step: .failed,
                error: error,
                taskId: taskId,
                detail: "missing_household"
            )
            throw error
        }
        do {
            try await TaskLocalWriteSupport.commitDelete(taskId: taskId, householdId: householdId)
            await NotificationManager.shared.cancelAllPending(for: taskId)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                tasks.removeAll { $0.id == taskId }
            }
            publishScheduleWidgetSnapshot()
            syncUpcomingLocalNotifications()
            TaskDeleteLogger.succeeded(
                source: .unknown,
                taskId: taskId,
                householdId: householdId,
                detail: "ScheduleViewModel.deleteTask"
            )
        } catch {
            errorMessage = error.localizedDescription
            TaskDeleteLogger.failure(
                step: .failed,
                error: error,
                taskId: taskId,
                householdId: householdId,
                detail: "ScheduleViewModel.deleteTask"
            )
            throw error
        }
    }

    /// 预调度本地通知：取未来未完成任务，按时间升序后交给通知管理器（内部会截前 10 条）。
    private func syncUpcomingLocalNotifications() {
        let now = Date()
        var upcoming: [TaskAlarmPayload] = []
        var staleTaskIds: [UUID] = []

        for task in tasks {
            let payload = TaskAlarmPayload(
                schedulingFrom: task,
                profiles: familyProfiles,
                locale: AppSettingsManager.shared.appLocale
            )
            let isUpcoming: Bool = {
                guard let due = task.alarmAnchorDate else { return false }
                guard due > now else { return false }
                switch task.status {
                case .completed, .cancelled, .failed, .expired:
                    return false
                default:
                    return true
                }
            }()

            if isUpcoming {
                upcoming.append(payload)
            } else {
                staleTaskIds.append(task.id)
            }
        }

        upcoming.sort { lhs, rhs in
            (lhs.dueDate ?? .distantFuture) < (rhs.dueDate ?? .distantFuture)
        }

        for payload in upcoming.dropFirst(10) {
            staleTaskIds.append(payload.id)
        }

        Task {
            await NotificationManager.shared.syncLocalNotifications(
                upcomingTasks: upcoming,
                cancelForTaskIds: staleTaskIds
            )
        }
    }

    // MARK: - AI 识图创建任务

    func presentCrop(for image: UIImage, source: AIPhotoTaskCreationLogger.CaptureSource) {
        pendingCropContext = AIPhotoCropPendingContext(image: image, source: source)
    }

    func cancelCrop() {
        pendingCropContext = nil
    }

    func confirmCrop(
        normalizedQuad: NormalizedCropQuad,
        image: UIImage,
        source: AIPhotoTaskCreationLogger.CaptureSource,
        targetDate: Date,
        hasPremiumAccess: Bool,
        usePremiumQuality: Bool = false
    ) {
        pendingCropContext = nil

        guard normalizedQuad.isValidRegion else {
            aiProcessingError = L10n.Common.invalidRecognitionAreaAdjustTheRedBoxAnd.string()
            return
        }

        let compressed: Data?
        if usePremiumQuality {
            compressed = CameraImageCompression.compressForUploadPremium(image)
        } else {
            compressed = CameraImageCompression.compressForUpload(image)
        }
        guard let compressed else {
            aiProcessingError = L10n.Common.imageProcessingFailedPleaseTryAgain.string()
            return
        }

        let input = PhotoRecognitionInput(
            jpeg: compressed,
            attachmentImage: UIImage(data: compressed) ?? image,
            region: normalizedQuad,
            source: source,
            selectedDay: targetDate,
            referenceDate: Date(),
            timeZone: AppDisplayTimeZone.effectiveTimeZone,
            locale: Locale.current
        )
        startPhotoRecognition(input, hasPremiumAccess: hasPremiumAccess)
    }

    private func startPhotoRecognition(
        _ input: PhotoRecognitionInput,
        hasPremiumAccess: Bool,
        mode: PhotoRecognitionMode = .apple
    ) {
        guard !isAIProcessing,
              PremiumLimits.canUseAIPhotoTaskCreation(hasPremium: hasPremiumAccess) else { return }
        recognitionTask?.cancel()
        recognitionTask = Task {
            guard !Task.isCancelled else { return }
            await processCapturedImage(input, mode: mode)
        }
    }

    private func processCapturedImage(_ input: PhotoRecognitionInput, mode: PhotoRecognitionMode) async {
        isAIProcessing = true
        aiProcessingError = nil
        let generation = UUID()
        recognitionGeneration = generation
        defer { if generation == recognitionGeneration { isAIProcessing = false } }
        let household = currentHouseholdId
        do {
            let payload: AIParsedTaskPayload
            switch mode {
            case .editableText:
                let text = try await AppleTaskRecognitionService().editableImageText(
                    input.attachmentImage, region: input.region, locale: input.locale
                )
                guard generation == recognitionGeneration, household == currentHouseholdId else { return }
                pendingPhoto = nil
                prefilledTaskForAI = AIPrefilledTaskDraft(
                    title: "", description: text, isAllDay: false,
                    assigneeMembershipIds: [], targetProfileIds: [], isPriorityUrgent: false,
                    prefersFlexibleTask: false, attachmentImage: input.attachmentImage,
                    attachmentJPEGData: input.jpeg
                )
                return
            case .cloud:
                let result = try await aiTaskParserService.parseTask(
                    fromJPEGData: input.jpeg,
                    targetDate: input.selectedDay,
                    recognitionRegion: input.region,
                    referenceDate: input.referenceDate,
                    timeZone: input.timeZone,
                    locale: input.locale
                )
                await aiTaskParserService.deleteTemporaryUpload(result.temporaryUpload)
                payload = result.task
            case .apple:
                payload = try await AppleTaskRecognitionService().parseImage(
                    input.attachmentImage, region: input.region, referenceDate: input.referenceDate,
                    timeZone: input.timeZone, locale: input.locale, selectedCalendarDay: input.selectedDay
                )
            }
            guard generation == recognitionGeneration, household == currentHouseholdId else { return }
            pendingPhoto = nil
            presentRecognizedTask(payload, image: input.attachmentImage, jpeg: input.jpeg)
            AnalyticsManager.log(event: .aiPhotoTaskSucceeded)
        } catch {
            guard generation == recognitionGeneration, household == currentHouseholdId else { return }
            pendingPhoto = input
            aiProcessingError = error.localizedDescription
            AIPhotoTaskCreationLogger.failure(step: .flowFailed, error: error, source: input.source)
        }
    }
}

private enum ScheduleViewModelError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}
