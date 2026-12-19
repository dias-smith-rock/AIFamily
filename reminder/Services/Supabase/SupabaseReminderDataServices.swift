import Foundation

#if canImport(Supabase)
import Supabase

/// 将 `involved_member_ids` 明确写成 SQL `NULL`。库中 `[]` 在常见 RLS 下不等价于「全员可见」，成员会拉不到任务行。
private struct TasksInvolvedMemberIdsNullPatch: Encodable {
    enum CodingKeys: String, CodingKey {
        case involvedMemberIds = "involved_member_ids"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNil(forKey: .involvedMemberIds)
    }
}
#endif

// MARK: - PostgREST Select 片段

/// 成员列表 Left Join：`household_memberships` 子查询必须含 `role`、`status`，否则嵌套解码失败、UI 误判为虚拟档案。
enum SupabaseProfileSelect {
    static let nestedMembershipFields = """
        id,\
        household_id,\
        user_id,\
        profile_id,\
        nickname,\
        role,\
        status,\
        joined_at,\
        created_at,\
        updated_at,\
        is_tracked_device
        """

    /// 名册 / 连表拉取时 `family_profiles` 需返回的展示与编辑字段（有账号嵌套与虚拟单表共用）。
    private static let rosterProfileFields = """
        id,\
        household_id,\
        user_id,\
        name,\
        avatar_url,\
        gender,\
        birth_date,\
        school,\
        grade,\
        email,\
        mainphone,\
        secondphone,\
        id_card_num,\
        passport_num,\
        permit_num,\
        height,\
        weight,\
        created_at,\
        updated_at
        """

    static let nestedProfileFieldsForJoin = rosterProfileFields

    /// 无账号虚拟成员：`family_profiles.household_id` 绑定当前群组（无对应 membership 行）。
    static let virtualProfileFields = rosterProfileFields

    static let profilesWithMemberships =
        "*, household_memberships!profile_id(\(nestedMembershipFields))"

    /// 以 `household_memberships` 为主表；`profile:` 别名确保 JSON 键为 `profile`（非 `family_profiles`）。
    static let membershipsWithProfiles = """
        id,\
        household_id,\
        user_id,\
        role,\
        nickname,\
        status,\
        joined_at,\
        profile_id,\
        created_at,\
        updated_at,\
        is_tracked_device,\
        profile:family_profiles!profile_id(\(nestedProfileFieldsForJoin))
        """
}

#if canImport(Supabase)
/// 双轨制名册拉取：有账号成员（memberships 连表）+ 无账号虚拟成员（family_profiles 单表）。
enum SupabaseHouseholdRosterLoader {
    static func fetch(
        in householdId: UUID,
        client: SupabaseClient,
        activeOnly: Bool = true
    ) async throws -> HouseholdMemberRoster {
        #if DEBUG
        print("🔎 [FamilyDebug] fetchMemberRoster start — household_id=\(householdId.uuidString) activeOnly=\(activeOnly)")
        #endif

        async let realMembersData = fetchRegisteredMemberRows(
            in: householdId,
            client: client,
            activeOnly: activeOnly
        )
        async let virtualProfilesData = fetchVirtualOnlyProfiles(
            in: householdId,
            client: client
        )

        let realRows: [HouseholdMembership]
        let virtualProfiles: [FamilyProfile]
        do {
            (realRows, virtualProfiles) = try await (realMembersData, virtualProfilesData)
        } catch {
            logFetchMembersFailure(error, rawData: nil, phase: "concurrent fetch")
            throw error
        }

        #if DEBUG
        print("✅ [FetchMembers] 双轨合并前 — memberships=\(realRows.count) virtualProfiles=\(virtualProfiles.count)")
        #endif

        let registeredRoster = buildRoster(from: realRows)
        return mergeVirtualOnlyProfiles(virtualProfiles, into: registeredRoster, householdId: householdId)
    }

    /// 有账号成员：`household_memberships` 为主表，嵌套全局 `family_profiles`。
    private static func fetchRegisteredMemberRows(
        in householdId: UUID,
        client: SupabaseClient,
        activeOnly: Bool
    ) async throws -> [HouseholdMembership] {
        var query = client
            .from(SupabaseTable.memberships)
            .select(SupabaseProfileSelect.membershipsWithProfiles)
            .eq("household_id", value: householdId.uuidString)
        if activeOnly {
            query = query.eq("status", value: MembershipStatus.active.rawValue)
        }
        let rawResponse: PostgrestResponse<Void>
        do {
            rawResponse = try await query
                .order("created_at", ascending: true)
                .execute()
        } catch {
            logFetchMembersFailure(error, rawData: nil, phase: "memberships execute")
            throw error
        }
        #if DEBUG
        if let rawJSON = String(data: rawResponse.data, encoding: .utf8) {
            print("💡 [FamilyDebug] fetchMemberRoster memberships JSON:\n\(rawJSON)")
        }
        #endif
        do {
            return try SupabaseCodec.makeDecoder().decode([HouseholdMembership].self, from: rawResponse.data)
        } catch {
            logFetchMembersFailure(error, rawData: rawResponse.data, phase: "memberships decode")
            throw error
        }
    }

    /// 无账号虚拟成员：仅 `family_profiles`，`household_id` 等于当前群组。
    private static func fetchVirtualOnlyProfiles(
        in householdId: UUID,
        client: SupabaseClient
    ) async throws -> [FamilyProfile] {
        let rawResponse: PostgrestResponse<Void>
        do {
            rawResponse = try await client
                .from(SupabaseTable.familyProfiles)
                .select(SupabaseProfileSelect.virtualProfileFields)
                .eq("household_id", value: householdId.uuidString)
                .order("name", ascending: true)
                .execute()
        } catch {
            logFetchMembersFailure(error, rawData: nil, phase: "virtual profiles execute")
            throw error
        }
        #if DEBUG
        if let rawJSON = String(data: rawResponse.data, encoding: .utf8) {
            print("💡 [FamilyDebug] fetchMemberRoster virtual profiles JSON:\n\(rawJSON)")
        }
        #endif
        do {
            let rows = try SupabaseCodec.makeDecoder().decode([FamilyProfile].self, from: rawResponse.data)
            return rows.filter { $0.userId == nil }
        } catch {
            logFetchMembersFailure(error, rawData: rawResponse.data, phase: "virtual profiles decode")
            throw error
        }
    }

    private static func mergeVirtualOnlyProfiles(
        _ virtualProfiles: [FamilyProfile],
        into roster: HouseholdMemberRoster,
        householdId: UUID
    ) -> HouseholdMemberRoster {
        var profilesById = Dictionary(uniqueKeysWithValues: roster.profiles.map { ($0.id, $0) })
        let registeredProfileIds = Set(roster.memberships.compactMap(\.profileId))

        for profile in virtualProfiles {
            guard profile.householdId == householdId else { continue }
            guard profile.userId == nil else { continue }
            guard registeredProfileIds.contains(profile.id) == false else { continue }
            guard profilesById[profile.id] == nil else { continue }
            profilesById[profile.id] = profile
        }

        let profiles = profilesById.values.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        #if DEBUG
        let virtualCount = profiles.filter(\.isVirtualUser).count
        print("✅ [FetchMembers] 双轨合并后 — profiles=\(profiles.count) memberships=\(roster.memberships.count) virtual=\(virtualCount)")
        #endif
        return HouseholdMemberRoster(profiles: profiles, memberships: roster.memberships)
    }

    private static func logFetchMembersFailure(_ error: Error, rawData: Data?, phase: String) {
        print("❌ [FetchMembers] 获取或解析成员列表失败 (\(phase)): \(error)")
        if let decodingError = error as? DecodingError {
            print("🔍 详细解析错误: \(decodingError)")
        }
        if let rawData, let rawJSON = String(data: rawData, encoding: .utf8) {
            print("📦 [FetchMembers] raw JSON:\n\(rawJSON)")
        }
    }

    private static func buildRoster(from rows: [HouseholdMembership]) -> HouseholdMemberRoster {
        var memberships: [HouseholdMembership] = []
        var profilesById: [UUID: FamilyProfile] = [:]

        for var row in rows {
            let nestedProfile = row.profile
            row.profile = nil
            let membership = row
            memberships.append(membership)

            if let profile = nestedProfile {
                var enriched = profile.attachingMemberships(from: memberships, explicitFallback: [membership])
                if let existing = profilesById[profile.id] {
                    let mergedMemberships = FamilyProfile.uniqueMembershipsFlattened(from: [existing, enriched])
                    enriched = enriched.attachingMemberships(from: mergedMemberships)
                }
                profilesById[profile.id] = enriched
            } else if let profileId = membership.profileId {
                let synthetic = FamilyProfile.syntheticPlaceholder(
                    from: membership,
                    profileId: profileId,
                    relatedMemberships: [membership]
                )
                if let existing = profilesById[profileId] {
                    let mergedMemberships = FamilyProfile.uniqueMembershipsFlattened(from: [existing, synthetic])
                    profilesById[profileId] = synthetic.attachingMemberships(from: mergedMemberships)
                } else {
                    profilesById[profileId] = synthetic
                }
                #if DEBUG
                print("⚠️ [FetchMembers] membership id=\(membership.id) 无嵌套 profile，已使用 synthetic 占位 profile_id=\(profileId)")
                #endif
            }
        }

        let profiles = profilesById.values.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        return HouseholdMemberRoster(profiles: profiles, memberships: memberships)
    }
}
#endif

// MARK: - Table Names
private enum SupabaseTable {
    static let tasks = "tasks"
    static let feedbacks = "feedbacks"
    static let households = "households"
    static let memberships = "household_memberships"
    static let familyProfiles = "family_profiles"
    static let inviteLinkNonces = "invite_link_nonces"
    static let subscriptionOrders = "subscription_orders"
    static let locationStates = "location_states"
}

// MARK: - Task Service

struct SupabaseTaskDataService: TaskDataService {
    private let provider: SupabaseClientProviding

    init(provider: SupabaseClientProviding) {
        self.provider = provider
    }

    func fetchTasks(in householdId: UUID) async throws -> [FamilyTask] {
        #if canImport(Supabase)
        // 不添加基于 `involved_member_ids` + `auth.uid()` 的过滤：`involved_member_ids` 为 membership id 数组，与 user id 维度不同；隔离交给 RLS。
        // PostgREST 默认最多 1000 行。灵活待办 `due_date` 为空，按开始时间升序会排在有日期的日程之后，
        // 家庭任务超过 1000 条时待办整页被截掉。按页拉全，并用 id 作次序键避免翻页漏行、重行。
        let pageSize = 1000
        let maxPages = 20
        var merged: [FamilyTask] = []
        var seen = Set<UUID>()
        var offset = 0
        for _ in 0..<maxPages {
            let page: [FamilyTask] = try await provider.client
                .from(SupabaseTable.tasks)
                .select()
                .eq("household_id", value: householdId.uuidString)
                .order("due_date", ascending: true, nullsFirst: false)
                .order("id", ascending: true)
                .range(from: offset, to: offset + pageSize - 1)
                .execute()
                .value
            for task in page.map(Self.normalizeInvolvedMemberIdsForRowSemantics) where seen.insert(task.id).inserted {
                merged.append(task)
            }
            if page.count < pageSize {
                break
            }
            offset += pageSize
        }
        return merged
        #else
        _ = householdId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func createTask(_ task: FamilyTask, geofence: TaskGeofence?) async throws -> FamilyTask {
        #if canImport(Supabase)
        let toInsert = preparedInsertRow(task, geofence: geofence)

        // 本地优先：优先带客户端 UUID 直插，保证 Outbox 身份稳定、一次成功即入库。
        do {
            return try await provider.client
                .from(SupabaseTable.tasks)
                .insert(toInsert)
                .select()
                .single()
                .execute()
                .value
        } catch {
            let insertError = error
            let params = CreateTaskWithSpatialParams(
                pTitle: task.title,
                pDescription: task.description,
                pCreatorId: task.creatorId.uuidString.lowercased(),
                pTenantId: task.householdId.uuidString.lowercased(),
                pGeofence: toInsert.geofence
            )
            do {
                let created: FamilyTask = try await provider.client
                    .rpc("create_task_with_spatial", params: params)
                    .execute()
                    .value
                var merged = toInsert.replacingIdentity(
                    id: created.id,
                    createdAt: created.createdAt,
                    status: created.status
                )
                merged.updatedAt = Date()
                return try await updateTask(merged)
            } catch {
                #if DEBUG
                print("❌ [createTask] insert failed: \(insertError)")
                print("❌ [createTask] RPC/update failed: \(error)")
                #endif
                if TaskSpatialRPCSupport.isMissingCreateTaskRPC(error) {
                    throw insertError
                }
                throw error
            }
        }
        #else
        _ = task
        _ = geofence
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func createTasks(_ tasks: [FamilyTask]) async throws -> [FamilyTask] {
        #if canImport(Supabase)
        let rows = tasks.map { preparedInsertRow($0, geofence: $0.geofence) }
        guard rows.isEmpty == false else { return [] }
        let chunkSize = 200
        var created: [FamilyTask] = []
        created.reserveCapacity(rows.count)
        var offset = 0
        while offset < rows.count {
            let end = min(offset + chunkSize, rows.count)
            let chunk = Array(rows[offset..<end])
            let inserted: [FamilyTask] = try await provider.client
                .from(SupabaseTable.tasks)
                .insert(chunk)
                .select()
                .execute()
                .value
            guard inserted.isEmpty == false else {
                throw SupabaseServiceError.invalidResponse
            }
            created.append(contentsOf: inserted.map(Self.normalizeInvolvedMemberIdsForRowSemantics))
            offset = end
        }
        return created
        #else
        _ = tasks
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    /// 写入前对齐列约束：空参与人数组改为 NULL，时长至少 1 分钟。
    private func preparedInsertRow(_ task: FamilyTask, geofence override: TaskGeofence?) -> FamilyTask {
        let spatialGeofence = override ?? task.geofence ?? task.locationData?.toTaskGeofence()
        var toInsert = task.sanitizedForPersistence()
        if let spatialGeofence {
            toInsert.geofence = spatialGeofence
        }
        if toInsert.involvedMemberIds?.isEmpty == true {
            toInsert.involvedMemberIds = nil
        }
        if toInsert.durationMinutes < 1 {
            toInsert.durationMinutes = FamilyTask.defaultDurationMinutes
        }
        return toInsert
    }

    func updateTask(_ task: FamilyTask) async throws -> FamilyTask {
        #if canImport(Supabase)
        /// 与 `FamilyTask.involvesWholeHousehold` 一致：库中 `[]` 在部分 RLS 下不等价于 `NULL`，成员会看不到行。
        if task.involvesWholeHousehold {
            _ = try await provider.client
                .from(SupabaseTable.tasks)
                .update(TasksInvolvedMemberIdsNullPatch())
                .eq("id", value: task.id.uuidString)
                .execute()
        }

        var normalized = task.sanitizedForPersistence()
        if normalized.involvedMemberIds?.isEmpty == true {
            normalized.involvedMemberIds = nil
        }

        let response: FamilyTask = try await provider.client
            .from(SupabaseTable.tasks)
            .update(normalized)
            .eq("id", value: task.id.uuidString)
            .select()
            .single()
            .execute()
            .value
        return Self.normalizeInvolvedMemberIdsForRowSemantics(response)
        #else
        _ = task
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func patchTaskStatus(
        taskId: UUID,
        to status: TaskStatus,
        completionLocation: TaskCompletionLocation?,
        actingMembershipId: UUID?
    ) async throws -> FamilyTask {
        #if canImport(Supabase)
        if status == .completed, let actingMembershipId {
            let params = CompleteTaskWithSpatialParams(
                pTaskId: taskId.uuidString.lowercased(),
                pUserId: actingMembershipId.uuidString.lowercased(),
                pCompletionLocation: completionLocation
            )
            do {
                let response: FamilyTask = try await provider.client
                    .rpc("complete_task_with_spatial", params: params)
                    .execute()
                    .value
                return Self.normalizeInvolvedMemberIdsForRowSemantics(response)
            } catch where TaskSpatialRPCSupport.isMissingCompleteTaskRPC(error) {
                // RPC 未部署时回退为仅 PATCH status（不写入 completion_location）
            }
        }

        struct StatusPatch: Encodable {
            let status: String
        }

        let response: FamilyTask = try await provider.client
            .from(SupabaseTable.tasks)
            .update(StatusPatch(status: status.rawValue))
            .eq("id", value: taskId.uuidString)
            .select()
            .single()
            .execute()
            .value
        return Self.normalizeInvolvedMemberIdsForRowSemantics(response)
        #else
        _ = taskId
        _ = status
        _ = completionLocation
        _ = actingMembershipId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func deleteTask(taskId: UUID) async throws {
        #if canImport(Supabase)
        TaskDeleteLogger.step(.serviceStarted, taskId: taskId, detail: "supabase_delete")
        // 必须 `.select` 校验：RLS 拒绝时 PostgREST 仍可能返回 200 且 0 行。
        let deleted: [TaskDeletedRow]
        do {
            deleted = try await provider.client
                .from(SupabaseTable.tasks)
                .delete()
                .eq("id", value: taskId.uuidString.lowercased())
                .select("id")
                .execute()
                .value
        } catch {
            TaskDeleteLogger.failure(
                step: .failed,
                error: error,
                taskId: taskId,
                detail: "supabase_delete_throw"
            )
            throw error
        }
        TaskDeleteLogger.step(
            .remoteReturned,
            taskId: taskId,
            detail: "deleted_count=\(deleted.count)"
        )
        guard deleted.isEmpty == false else {
            TaskDeleteLogger.step(.remoteEmpty, taskId: taskId, detail: "rls_or_missing")
            throw SupabaseServiceError.deleteNotPermittedOrMissing
        }
        #else
        _ = taskId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    private struct TaskDeletedRow: Decodable {
        let id: UUID
    }

    private static func normalizeInvolvedMemberIdsForRowSemantics(_ task: FamilyTask) -> FamilyTask {
        guard task.involvedMemberIds?.isEmpty == true else { return task }
        var copy = task
        copy.involvedMemberIds = nil
        return copy
    }

}

// MARK: - Feedback Service

struct SupabaseFeedbackDataService: FeedbackDataService {
    private let provider: SupabaseClientProviding

    init(provider: SupabaseClientProviding) {
        self.provider = provider
    }

    func fetchFeedbacks(in householdId: UUID, for taskId: UUID?) async throws -> [Feedback] {
        #if canImport(Supabase)
        if let taskId {
            let response: [Feedback] = try await provider.client
                .from(SupabaseTable.feedbacks)
                .select()
                .eq("household_id", value: householdId.uuidString)
                .eq("task_id", value: taskId.uuidString)
                .order("created_at", ascending: false)
                .execute()
                .value
            return response
        } else {
            let response: [Feedback] = try await provider.client
                .from(SupabaseTable.feedbacks)
                .select()
                .eq("household_id", value: householdId.uuidString)
                .order("created_at", ascending: false)
                .execute()
                .value
            return response
        }
        #else
        _ = householdId
        _ = taskId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func createFeedback(_ feedback: Feedback) async throws -> Feedback {
        #if canImport(Supabase)
        let response: Feedback = try await provider.client
            .from(SupabaseTable.feedbacks)
            .insert(feedback)
            .select()
            .single()
            .execute()
            .value
        return response
        #else
        _ = feedback
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    /// 已读语义：把 `readerId` 加入 `read_by` 数组。
    /// PostgREST 不支持原子的数组 append，先读后写完成。
    func markFeedbackAsRead(id: UUID, readerId: UUID) async throws {
        #if canImport(Supabase)
        struct ReadByRow: Decodable {
            let readBy: [UUID]?
        }
        struct ReadByPatch: Encodable {
            let readBy: [UUID]
        }

        let rows: [ReadByRow] = try await provider.client
            .from(SupabaseTable.feedbacks)
            .select("read_by")
            .eq("id", value: id.uuidString)
            .limit(1)
            .execute()
            .value

        var current = rows.first?.readBy ?? []
        guard current.contains(readerId) == false else { return }
        current.append(readerId)

        _ = try await provider.client
            .from(SupabaseTable.feedbacks)
            .update(ReadByPatch(readBy: current))
            .eq("id", value: id.uuidString)
            .execute()
        #else
        _ = id
        _ = readerId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func createSystemFeedback(householdId: UUID, content: String, taskId: UUID?) async throws -> Feedback {
        #if canImport(Supabase)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedContent.isEmpty == false else {
            throw SupabaseServiceError.invalidResponse
        }

        let payload = SystemFeedbackInsertPayload(
            id: UUID(),
            householdId: householdId,
            taskId: taskId,
            content: trimmedContent,
            createdAt: Date()
        )

        let response: Feedback = try await provider.client
            .from(SupabaseTable.feedbacks)
            .insert(payload)
            .select()
            .single()
            .execute()
            .value
        return response
        #else
        _ = householdId
        _ = content
        _ = taskId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }
}

private struct SystemFeedbackInsertPayload: Encodable {
    let id: UUID
    let householdId: UUID
    let taskId: UUID?
    let content: String
    let senderId: UUID? = nil
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case taskId = "task_id"
        case content
        case senderId = "sender_id"
        case createdAt = "created_at"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id.uuidString.lowercased(), forKey: .id)
        try container.encode(householdId.uuidString.lowercased(), forKey: .householdId)
        try container.encodeIfPresent(taskId?.uuidString.lowercased(), forKey: .taskId)
        try container.encode(content, forKey: .content)
        try container.encode(senderId, forKey: .senderId)
        try container.encode(
            SupabaseFeedbackDataService.formatDateForInsert(createdAt),
            forKey: .createdAt
        )
    }
}

extension SupabaseFeedbackDataService {
    fileprivate static func formatDateForInsert(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

// MARK: - Family Profiles Service

struct SupabaseFamilyProfileDataService: FamilyProfileDataService {
    private let provider: SupabaseClientProviding

    /// PostgREST Left Join：`family_profiles` 为主表；嵌套须含 `role`、`status` 供身份 Badge 与虚拟档案判定。
    private static let selectProfilesWithMemberships = SupabaseProfileSelect.profilesWithMemberships

    init(provider: SupabaseClientProviding) {
        self.provider = provider
    }

    func fetchProfiles(in householdId: UUID) async throws -> [FamilyProfile] {
        #if canImport(Supabase)
        let roster = try await SupabaseHouseholdRosterLoader.fetch(
            in: householdId,
            client: provider.client
        )
        return roster.profiles
        #else
        _ = householdId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func fetchProfile(id: UUID) async throws -> FamilyProfile? {
        #if canImport(Supabase)
        #if DEBUG
        print("🔎 [FamilyDebug] fetchProfile start — profile_id=\(id.uuidString)")
        #endif
        let rawResponse = try await provider.client
            .from(SupabaseTable.familyProfiles)
            .select(Self.selectProfilesWithMemberships)
            .eq("id", value: id.uuidString)
            .limit(1)
            .execute()
        let rows = try SupabaseCodec.makeDecoder().decode([FamilyProfile].self, from: rawResponse.data)
        return rows.first
        #else
        _ = id
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func createLocalProfile(householdId: UUID, draft: LocalProfileDraft) async throws {
        #if canImport(Supabase)
        struct ProfileWriteRow: Encodable {
            let householdId: UUID
            let userId: UUID?
            let name: String
            let avatarUrl: String?
            let gender: String?
            let birthDate: String?
            let idCardNum: String?
            let passportNum: String?
            let permitNum: String?
            let height: Double?
            let weight: Double?
            let school: String?
            let grade: String?
            let email: String?
            let mainphone: String?
            let secondphone: String?

            enum CodingKeys: String, CodingKey {
                case householdId = "household_id"
                case userId = "user_id"
                case name
                case avatarUrl = "avatar_url"
                case gender
                case birthDate = "birth_date"
                case idCardNum = "id_card_num"
                case passportNum = "passport_num"
                case permitNum = "permit_num"
                case height
                case weight
                case school
                case grade
                case email
                case mainphone
                case secondphone
            }
        }

        let dateFormatter = DateFormatter()
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        dateFormatter.dateFormat = "yyyy-MM-dd"

        let payload = ProfileWriteRow(
            householdId: householdId,
            userId: nil,
            name: draft.name,
            avatarUrl: draft.avatarURL,
            gender: draft.gender,
            birthDate: draft.birthDate.map { dateFormatter.string(from: $0) },
            idCardNum: draft.idCardNum,
            passportNum: draft.passportNum,
            permitNum: draft.permitNum,
            height: draft.height,
            weight: draft.weight,
            school: draft.school,
            grade: draft.grade,
            email: draft.email,
            mainphone: draft.mainPhone,
            secondphone: draft.secondPhone
        )
        // 无账号成员仅写 `family_profiles`，绝不插入 `household_memberships`。
        _ = try await provider.client
            .from(SupabaseTable.familyProfiles)
            .insert(payload)
            .execute()
        #else
        _ = householdId
        _ = draft
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func updateProfile(profileId: UUID, draft: LocalProfileDraft) async throws {
        #if canImport(Supabase)
        struct NameRow: Decodable {
            let name: String?
        }
        let existingRows: [NameRow] = try await provider.client
            .from(SupabaseTable.familyProfiles)
            .select("name")
            .eq("id", value: profileId.uuidString.lowercased())
            .limit(1)
            .execute()
            .value
        let existingName = existingRows.first?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if GuestMemberDisplayName.isPersistedGuestNumericIdentifier(existingName) {
            let incoming = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard incoming == existingName else {
                throw SupabaseServiceError.invalidResponse
            }
        }

        var updatePayload = FamilyProfileUpdatePayload.build(from: draft)
        if GuestMemberDisplayName.isPersistedGuestNumericIdentifier(existingName) {
            updatePayload["name"] = .string(existingName)
        }

        _ = try await provider.client
            .from(SupabaseTable.familyProfiles)
            .update(updatePayload)
            .eq("id", value: profileId.uuidString)
            .execute()
        #else
        _ = profileId
        _ = draft
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func deleteProfile(profileId: UUID) async throws {
        #if canImport(Supabase)
        try await provider.client
            .from(SupabaseTable.familyProfiles)
            .delete()
            .eq("id", value: profileId.uuidString.lowercased())
            .execute()
        #else
        _ = profileId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }
}

// MARK: - Household Membership Service

struct SupabaseHouseholdMembershipDataService: HouseholdMembershipDataService {
    private let provider: SupabaseClientProviding

    init(provider: SupabaseClientProviding) {
        self.provider = provider
    }

    func fetchMemberRoster(in householdId: UUID, activeOnly: Bool = true) async throws -> HouseholdMemberRoster {
        #if canImport(Supabase)
        do {
            return try await SupabaseHouseholdRosterLoader.fetch(
                in: householdId,
                client: provider.client,
                activeOnly: activeOnly
            )
        } catch {
            print("❌ [FetchMembers] fetchMemberRoster 失败 household_id=\(householdId.uuidString): \(error)")
            if let decodingError = error as? DecodingError {
                print("🔍 详细解析错误: \(decodingError)")
            }
            throw error
        }
        #else
        _ = householdId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func fetchMemberships(in householdId: UUID) async throws -> [HouseholdMembership] {
        #if canImport(Supabase)
        let rawResponse = try await provider.client
            .from(SupabaseTable.memberships)
            .select()
            .eq("household_id", value: householdId.uuidString)
            .order("created_at", ascending: true)
            .execute()
        do {
            return try SupabaseCodec.makeDecoder().decode([HouseholdMembership].self, from: rawResponse.data)
        } catch let DecodingError.valueNotFound(value, context) {
            #if DEBUG
            let rawJSONString = String(data: rawResponse.data, encoding: .utf8) ?? "<non-utf8>"
            print("❌ [FamilyDebug] household_memberships valueNotFound - type=\(value), codingPath=\(context.codingPath.map(\.stringValue).joined(separator: "."))")
            print("📦 [FamilyDebug] household_memberships raw payload: \(rawJSONString)")
            #endif
            throw DecodingError.valueNotFound(value, context)
        } catch let DecodingError.keyNotFound(key, context) {
            #if DEBUG
            let rawJSONString = String(data: rawResponse.data, encoding: .utf8) ?? "<non-utf8>"
            print("❌ [FamilyDebug] household_memberships keyNotFound - key=\(key.stringValue), codingPath=\(context.codingPath.map(\.stringValue).joined(separator: "."))")
            print("📦 [FamilyDebug] household_memberships raw payload: \(rawJSONString)")
            #endif
            throw DecodingError.keyNotFound(key, context)
        } catch {
            #if DEBUG
            let rawJSONString = String(data: rawResponse.data, encoding: .utf8) ?? "<non-utf8>"
            print("❌ [FamilyDebug] household_memberships decode failed - householdId=\(householdId.uuidString)")
            print("📦 [FamilyDebug] household_memberships raw payload: \(rawJSONString)")
            print("🧨 [FamilyDebug] decode error: \(error.localizedDescription)")
            #endif
            throw error
        }
        #else
        _ = householdId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func createMembership(_ membership: HouseholdMembership) async throws -> HouseholdMembership {
        #if canImport(Supabase)
        TrackedDevicePairingLogger.event(
            "create_membership_insert",
            detail: "id=\(membership.id.uuidString) household=\(membership.householdId.uuidString) profile=\(membership.profileId?.uuidString ?? "nil") nickname=\(membership.nickname ?? "nil") role=\(membership.role ?? "nil") tracked=\(membership.isTrackedDevice)"
        )
        do {
            let response: HouseholdMembership = try await provider.client
                .from(SupabaseTable.memberships)
                .insert(membership)
                .select()
                .single()
                .execute()
                .value
            TrackedDevicePairingLogger.event("create_membership_ok", detail: response.id.uuidString)
            return response
        } catch {
            TrackedDevicePairingLogger.failure(error, stage: "create_membership")
            throw error
        }
        #else
        _ = membership
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func updateMembership(_ membership: HouseholdMembership) async throws -> HouseholdMembership {
        #if canImport(Supabase)
        struct NicknameRow: Decodable {
            let nickname: String?
        }
        let existingRows: [NicknameRow] = try await provider.client
            .from(SupabaseTable.memberships)
            .select("nickname")
            .eq("id", value: membership.id.uuidString.lowercased())
            .limit(1)
            .execute()
            .value
        let existingNickname = existingRows.first?.nickname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var membershipToWrite = membership
        if GuestMemberDisplayName.isPersistedGuestNumericIdentifier(existingNickname) {
            let incoming = membership.nickname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if incoming.isEmpty == false, incoming != existingNickname {
                throw SupabaseServiceError.invalidResponse
            }
            membershipToWrite.nickname = existingNickname
        }
        let response: HouseholdMembership = try await provider.client
            .from(SupabaseTable.memberships)
            .update(membershipToWrite)
            .eq("id", value: membership.id.uuidString)
            .select()
            .single()
            .execute()
            .value
        return response
        #else
        _ = membership
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func updateNickname(householdId: UUID, profileId: UUID, nickname: String) async throws {
        #if canImport(Supabase)
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else {
            throw SupabaseServiceError.invalidResponse
        }
        struct NicknameRow: Decodable {
            let nickname: String?
        }
        let rows: [NicknameRow] = try await provider.client
            .from(SupabaseTable.memberships)
            .select("nickname")
            .eq("household_id", value: householdId.uuidString.lowercased())
            .eq("profile_id", value: profileId.uuidString.lowercased())
            .limit(1)
            .execute()
            .value
        let existing = rows.first?.nickname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if GuestMemberDisplayName.isPersistedGuestNumericIdentifier(existing), trimmed != existing {
            throw SupabaseServiceError.invalidResponse
        }
        struct NicknamePatch: Encodable {
            let nickname: String
        }
        _ = try await provider.client
            .from(SupabaseTable.memberships)
            .update(NicknamePatch(nickname: trimmed))
            .eq("household_id", value: householdId.uuidString)
            .eq("profile_id", value: profileId.uuidString)
            .execute()
        #else
        _ = householdId
        _ = profileId
        _ = nickname
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }

    func removeMember(householdId: UUID, userId: UUID) async throws {
        #if canImport(Supabase)
        try await provider.client
            .from(SupabaseTable.memberships)
            .delete()
            .eq("household_id", value: householdId.uuidString.lowercased())
            .eq("user_id", value: userId.uuidString.lowercased())
            .execute()
        #else
        _ = householdId
        _ = userId
        throw SupabaseServiceError.sdkUnavailable
        #endif
    }
}
