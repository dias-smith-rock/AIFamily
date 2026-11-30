import SwiftUI

/// 灵活待办 Tab：`task_type == flexible`，按截止日分组，点击编辑分配时间。
struct TodoListView: View {
    @Environment(\.locale) private var locale
    @EnvironmentObject private var appRouter: AppRouter
    @EnvironmentObject private var appSettings: AppSettingsManager
    @EnvironmentObject private var groupSwitcher: GroupSwitcherCoordinator
    @StateObject private var viewModel = AppViewModels.makeTodoListViewModel()
    @StateObject private var scheduleViewModel = AppViewModels.makeScheduleViewModel()
    @StateObject private var listViewModel = AppViewModels.makeListViewModel()

    @State private var taskForEditSheet: FamilyTask?
    @State private var showOverdueSheet = false
    @State private var showCompletedSheet = false
    @State private var isShowingCreateFlexibleSheet = false
    @State private var isShowingSearch = false
    @State private var isShowingBackgroundSettings = false
    @State private var createTaskFormInstanceID = UUID()
    @State private var completionCheckedTaskIDs: Set<UUID> = []
    @State private var completionFlyingTaskIDs: Set<UUID> = []
    @State private var completionInFlightTaskIDs: Set<UUID> = []
    /// 删除退出动画中的待办（列表行 / 便签纸）。
    @State private var deletionFadingTaskIDs: Set<UUID> = []
    @State private var deletionInFlightTaskIDs: Set<UUID> = []
    @State private var stickyShowsFitAllNotes = false
    @State private var stickyFitAllNotesRequestID = 0
    @State private var stickyShowsFlipBoard = false
    @State private var stickyFlipBoardRequestID = 0
    @State private var stickyShowingFarSide = false
    @State private var selectedHouseholdList: HouseholdList?
    @State private var taskPendingDelete: FamilyTask?
    /// 与 `taskPendingDelete` 分离，避免 alert 关闭先清空 pending 导致确认按钮空跑。
    @State private var isShowingTodoDeleteAlert = false
    private let todoDeletionFadeDuration: TimeInterval = 0.5
    /// To-Dos 展示样式（list / sticky），跨启动持久化。
    @AppStorage("todo_display_mode") private var displayModeRaw: String = TodoDisplayMode.sticky.rawValue
    /// To-Dos Tab 主分区：待办 / 清单。
    @AppStorage("todo_content_section") private var contentSectionRaw: String = TodoContentSection.todos.rawValue

    private var displayMode: TodoDisplayMode {
        TodoDisplayMode(rawValue: displayModeRaw) ?? .sticky
    }

    private var contentSection: TodoContentSection {
        TodoContentSection(rawValue: contentSectionRaw) ?? .todos
    }

    private var showsTodosWorkspace: Bool {
        contentSection == .todos
    }

    var body: some View {
        NavigationStack {
            todoStackContent
                .navigationDestination(item: $selectedHouseholdList) { list in
                    ListDetailView(viewModel: listViewModel, list: list)
                }
        }
        .appLocaleEnvironment(using: appSettings)
    }

    @ViewBuilder
    private var todoMainContent: some View {
        if contentSection == .lists {
            ListsHomeView(viewModel: listViewModel, selectedList: $selectedHouseholdList)
        } else if viewModel.isLoading {
            pullToRefreshScrollContainer {
                ProgressView(L10n.Schedule.loadingTasks.localized)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let message = viewModel.errorMessage {
            pullToRefreshScrollContainer {
                ContentUnavailableView {
                    Label(L10n.Common.loading.localized, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button(L10n.Common.reload) {
                        Task {
                            await LocalFirstSyncCoordinator.syncNow(reason: "reloadTodosButton")
                            await viewModel.loadTasks(force: true)
                        }
                    }
                }
            }
        } else if viewModel.hasOpenFlexibleTasks == false {
            if viewModel.completedTasks.isEmpty {
                pullToRefreshScrollContainer {
                    ContentUnavailableView {
                        Label(L10n.Common.noToDosYet.localized, systemImage: "checklist")
                    } description: {
                        Text(L10n.Schedule.addTasksWithoutASetStartTimeCompleteThem.localized)
                    } actions: {
                        Button(L10n.Common.newToDo) {
                            AnalyticsManager.logEmptyStateCTATapped(
                                surface: AnalyticsManager.EmptyStateSurface.todo,
                                cta: AnalyticsManager.EmptyStateCTA.create
                            )
                            presentCreateFlexible()
                        }
                    }
                }
            } else {
                completedOnlyScrollView
            }
        } else if displayMode == .sticky {
            todoStickyBoardScrollView
        } else {
            todoListScrollView
        }
    }

    private var todoStackContent: some View {
        VStack(spacing: 0) {
            todoContentSectionPicker
                .frame(maxWidth: 280)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .zIndex(2)

            todoMainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .zIndex(0)
        }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { todoToolbar }
            // 便签模式：隐藏导航栏底，全屏网格透到顶栏后方；垃圾桶仍在内容安全区内。
            .toolbarBackground(
                showsTodosWorkspace && displayMode == .sticky ? .hidden : .automatic,
                for: .navigationBar
            )
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsTodosWorkspace {
                    todoBottomAccessoryBar
                }
            }
            .background {
                if showsTodosWorkspace, displayMode == .sticky {
                    TodoStickyFullscreenChrome()
                        .environmentObject(appSettings)
                } else {
                    SchedulePageBackgroundFill()
                        .ignoresSafeArea()
                }
            }
            .onChange(of: displayModeRaw) { _, _ in
                if displayMode != .sticky {
                    stickyShowsFitAllNotes = false
                    stickyShowsFlipBoard = false
                    stickyShowingFarSide = false
                }
            }
            .onChange(of: contentSectionRaw) { _, _ in
                if contentSection == .lists {
                    stickyShowsFitAllNotes = false
                    selectedHouseholdList = nil
                    Task { await listViewModel.loadLists(force: true) }
                }
            }
            .sheet(isPresented: $isShowingBackgroundSettings) {
                ScheduleBackgroundSettingsSheet()
                    .environmentObject(appSettings)
            }
            .sheet(isPresented: $showCompletedSheet) { completedTasksSheet }
            .sheet(isPresented: $showOverdueSheet) { overdueTasksSheet }
            .sheet(item: $taskForEditSheet) { task in editFlexibleSheet(task: task) }
            .sheet(isPresented: $isShowingCreateFlexibleSheet) { createFlexibleSheet }
            .sheet(isPresented: $isShowingSearch) {
                ScheduleSearchView(
                    onOpenTask: { _ in },
                    onOpenLedger: { _ in },
                    onOpenMember: { _, householdId in
                        if let option = appRouter.selectableHouseholds.first(where: { $0.id == householdId }) {
                            appRouter.chooseHousehold(option)
                        }
                    }
                )
                .environmentObject(appRouter)
                .environmentObject(appSettings)
                .environment(\.locale, appSettings.appLocale)
            }
            .task(id: todoLoadTrigger) {
                bindHouseholdContext()
                guard appRouter.hasCompletedAuthBootstrap else { return }
                // 清单缓存已在 bind 时铺上；与待办并行拉网，避免 Planner 等待办请求结束才出现。
                async let todos: Void = viewModel.loadTasksIfNeeded()
                async let lists: Void = listViewModel.loadLists(force: false)
                await lists
                await todos
                openPendingFlexibleTaskIfNeeded()
            }
            .onChange(of: appRouter.selectedHouseholdId) { _, newValue in
                let membershipId = appRouter.selectableHouseholds
                    .first(where: { $0.id == newValue })?
                    .membershipId ?? appRouter.selectedMembershipId
                listViewModel.setMembershipIdsByHousehold(Self.membershipIdsByHousehold(from: appRouter))
                listViewModel.setHouseholdContext(
                    householdId: newValue,
                    membershipId: membershipId
                )
                listViewModel.setViewHouseholdIds(appRouter.selectedHouseholdIds)
                selectedHouseholdList = nil
                Task {
                    guard contentSection == .lists else { return }
                    await listViewModel.loadLists(force: true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .scheduleTasksDidChange)) { _ in
                Task {
                    await scheduleViewModel.loadTasks(silent: true)
                    await viewModel.loadTasks(silent: true, force: true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .plannerListsDidChange)) { _ in
                Task {
                    await listViewModel.loadLists(force: true)
                    if let selectedHouseholdList {
                        await listViewModel.loadItems(for: selectedHouseholdList.id)
                    }
                }
            }
            .onChange(of: appRouter.pendingTaskReminderTap) { _, _ in
                openPendingFlexibleTaskIfNeeded()
            }
            .onChange(of: viewModel.flexibleTasks) { _, _ in
                openPendingFlexibleTaskIfNeeded()
            }
            .alert(
                L10n.Common.notice,
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if $0 == false { viewModel.clearErrorMessage() } }
                )
            ) {
                Button(L10n.Common.ok, role: .cancel) {
                    viewModel.clearErrorMessage()
                }
            } message: {
                if let message = viewModel.errorMessage {
                    Text(message)
                }
            }
            .alert(
                L10n.Schedule.deleteTask,
                isPresented: $isShowingTodoDeleteAlert
            ) {
                Button(L10n.Schedule.deleteThisTaskOnly, role: .destructive) {
                    guard let task = taskPendingDelete else { return }
                    taskPendingDelete = nil
                    Task { await beginDeleteFlexibleTask(task) }
                }
                Button(L10n.Common.cancel, role: .cancel) {
                    taskPendingDelete = nil
                }
            } message: {
                Text(L10n.Common.thisActionCannotBeUndone2.localized)
            }
    }

    @ToolbarContentBuilder
    private var todoToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            GroupSwitcherToolbarButton()
        }
        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 12) {
                FamilyPrintToolbarButton { delivery in
                    Task { await printCurrentWorkspace(delivery: delivery) }
                }
                if showsTodosWorkspace {
                    Button {
                        isShowingSearch = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .accessibilityLabel(L10n.Schedule.search)
                }
                todoOptionsMenu
            }
        }
    }

    private func printCurrentWorkspace(delivery: FamilyPrintDelivery) async {
        if showsTodosWorkspace {
            printTodos(delivery: delivery)
            return
        }
        if let list = selectedHouseholdList {
            let items = await listViewModel.itemsForPrinting(listId: list.id)
            printPlannerList(list, items: items, delivery: delivery)
            return
        }
        await printAllPlannerLists(delivery: delivery)
    }

    private func printTodos(delivery: FamilyPrintDelivery) {
        let jobName = "\(GroupSwitcherData.currentName(for: appRouter)) · \(L10n.Todo.toDos.string(locale: locale))"
        let calendar = appSettings.effectiveCalendar
        if displayMode == .sticky {
            let partitions = viewModel.stickyBoardPartitions(calendar: calendar)
            let source: [FamilyTask]
            if partitions.near.isEmpty == false, partitions.far.isEmpty == false {
                source = stickyShowingFarSide ? partitions.far : partitions.near
            } else {
                source = partitions.near + partitions.far
            }
            TodoPrintComposer.printSticky(
                jobName: jobName,
                householdName: GroupSwitcherData.currentName(for: appRouter),
                notes: source.map { todoPrintTask(for: $0) },
                locale: locale,
                delivery: delivery
            )
            return
        }

        let sections = viewModel.mainSectionedTasks(calendar: calendar).map { section, tasks in
            TodoPrintSection(
                title: todoPrintHeading(section),
                tasks: tasks.map { todoPrintTask(for: $0) }
            )
        }
        TodoPrintComposer.printList(
            jobName: jobName,
            householdName: GroupSwitcherData.currentName(for: appRouter),
            sections: sections,
            locale: locale,
            delivery: delivery
        )
    }

    private func todoPrintTask(for task: FamilyTask) -> TodoPrintTask {
        TodoPrintTask(
            id: task.id,
            task: task,
            title: viewModel.displayTitle(for: task),
            deadline: deadlineLabel(for: task),
            details: stickyDetailLines(for: task),
            avatars: viewModel.forWhomAvatarSources(for: task),
            hasAttachments: viewModel.taskHasAttachments(task),
            backgroundHex: task.backgroundColor,
            theme: task.cardThemeAccentColor
        )
    }

    private func todoPrintHeading(_ section: TodoListViewModel.TodoSection) -> String {
        switch section {
        case .overdue: L10n.Common.overdue.string(locale: locale)
        case .today: L10n.Common.dueToday.string(locale: locale)
        case .thisWeek: L10n.Common.dueThisWeek.string(locale: locale)
        case .later: L10n.Common.later.string(locale: locale)
        }
    }

    private func printPlannerList(
        _ list: HouseholdList,
        items: [ListItem],
        delivery: FamilyPrintDelivery
    ) {
        let sorted = items.sorted { $0.sortOrder < $1.sortOrder }
        TodoPrintComposer.printPlannerItems(
            jobName: "\(GroupSwitcherData.currentName(for: appRouter)) · \(list.title)",
            title: list.title,
            open: sorted.filter { $0.isChecked == false }.map(\.title),
            checked: sorted.filter(\.isChecked).map(\.title),
            checkedHeading: L10n.Todo.listCheckedSection.string(locale: locale),
            locale: locale,
            delivery: delivery
        )
    }

    private func printAllPlannerLists(delivery: FamilyPrintDelivery) async {
        let groups = listViewModel.groupedLists(primaryHouseholdId: appRouter.selectedHouseholdId)
        let rows = groups.flatMap { group in
            group.lists.map { list in
                PlannerPrintRow(
                    title: list.title,
                    subtitle: "\(plannerSpaceName(group.id)) · \(plannerKindTitle(list.kind))",
                    systemImage: list.kind.systemImage,
                    tint: HouseholdColorStore.color(for: list.householdId)
                )
            }
        }
        TodoPrintComposer.printPlannerHome(
            jobName: "\(GroupSwitcherData.currentName(for: appRouter)) · \(L10n.Todo.lists.string(locale: locale))",
            householdName: GroupSwitcherData.currentName(for: appRouter),
            rows: rows,
            locale: locale,
            delivery: delivery
        )
    }

    private func plannerSpaceName(_ householdId: UUID) -> String {
        if householdId == appRouter.selectedHouseholdId {
            return GroupSwitcherData.currentName(for: appRouter)
        }
        let raw = appRouter.selectableHouseholds
            .first(where: { $0.id == householdId })?
            .name
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty {
            return L10n.Family.unnamedGroup.string(locale: locale)
        }
        return StoredDisplayNameResolver.householdName(raw)
    }

    private func plannerKindTitle(_ kind: ListKind) -> String {
        switch kind {
        case .shopping: L10n.Todo.listKindShopping.string(locale: locale)
        case .trip: L10n.Todo.listKindTrip.string(locale: locale)
        case .custom: L10n.Todo.listKindCustom.string(locale: locale)
        }
    }

    private var todoContentSectionPicker: some View {
        Picker("", selection: $contentSectionRaw) {
            Text(L10n.Todo.toDos).tag(TodoContentSection.todos.rawValue)
            Text(L10n.Todo.lists).tag(TodoContentSection.lists.rawValue)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel(L10n.Todo.toDos)
        .contentShape(Rectangle())
    }

    private var todoOptionsMenu: some View {
        Menu {
            if showsTodosWorkspace {
                Section {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            displayModeRaw = TodoDisplayMode.list.rawValue
                        }
                    } label: {
                        HStack {
                            Text(L10n.Todo.showAsList)
                            Spacer(minLength: 8)
                            if displayMode == .list {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            displayModeRaw = TodoDisplayMode.sticky.rawValue
                        }
                    } label: {
                        HStack {
                            Text(L10n.Todo.showAsStickyNotes)
                            Spacer(minLength: 8)
                            if displayMode == .sticky {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            Section {
                Button {
                    Task { @MainActor in
                        // Menu 收起后再呈 Sheet，避免同帧冲突导致不弹出。
                        try? await Task.sleep(for: .milliseconds(80))
                        isShowingBackgroundSettings = true
                    }
                } label: {
                    Label {
                        Text(L10n.Schedule.background)
                    } icon: {
                        Image(systemName: "photo.on.rectangle")
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }

    /// 与 Schedule `bottomAccessoryBar` 对齐：safeAreaInset + 相同上下边距。
    /// 列表模式：逾期 / 已完成入口与「+」同一行。
    /// 便签模式：转面与「+」同一行（右对齐）。
    private var todoBottomAccessoryBar: some View {
        HStack(alignment: .center, spacing: 10) {
            if displayMode == .sticky, stickyShowsFitAllNotes {
                todoFitAllNotesFAB
            }

            if displayMode != .sticky, showsTodoSummaryFooter {
                todoSummaryFooterRow
            } else {
                Spacer(minLength: 8)
                    .allowsHitTesting(false)
            }

            if displayMode == .sticky, stickyShowsFlipBoard {
                todoFlipBoardFAB
            }

            createTodoFAB
        }
        .padding(.horizontal, displayMode != .sticky && showsTodoSummaryFooter ? 16 : 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var todoFlipBoardFAB: some View {
        Button {
            stickyFlipBoardRequestID &+= 1
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 56, height: 56)
                .background {
                    Circle()
                        .fill(AppTheme.ColorToken.surfaceMuted)
                        .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
                }
                .overlay {
                    Circle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            stickyShowingFarSide ? L10n.Todo.showNearTermTasks : L10n.Todo.showLaterTasks
        )
        .transition(.opacity.combined(with: .scale(scale: 0.85)))
    }

    private var todoFitAllNotesFAB: some View {
        Button {
            stickyFitAllNotesRequestID &+= 1
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(AppTheme.ColorToken.accent, in: Circle())
                .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Todo.fitAllNotes)
        .transition(.opacity.combined(with: .scale(scale: 0.85)))
    }

    private var createTodoFAB: some View {
        Button {
            presentCreateFlexible()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(AppTheme.ColorToken.accent, in: Circle())
                .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Common.newToDo)
    }

    private var completedTasksSheet: some View {
        CompletedTasksListView(
            tasks: viewModel.completedTasks,
            displayTitle: { viewModel.displayTitle(for: $0) },
            forWhomAvatars: { viewModel.forWhomAvatarSources(for: $0) },
            taskHasAttachments: { viewModel.taskHasAttachments($0) },
            completedLabel: { completedLabel(for: $0) },
            onSelectTask: { task in
                showCompletedSheet = false
                taskForEditSheet = task
            },
            onDeleteTask: { task in
                showCompletedSheet = false
                presentTodoDeleteConfirm(task)
            }
        )
        .environment(\.locale, appSettings.appLocale)
        .environment(\.layoutDirection, appSettings.layoutDirection)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var overdueTasksSheet: some View {
        OverdueTasksListView(
            tasks: viewModel.trashBinTasks,
            displayTitle: { viewModel.displayTitle(for: $0) },
            forWhomAvatars: { viewModel.forWhomAvatarSources(for: $0) },
            taskHasAttachments: { viewModel.taskHasAttachments($0) },
            deadlineLabel: { deadlineLabel(for: $0) },
            onSelectTask: { task in
                showOverdueSheet = false
                taskForEditSheet = task
            },
            onDeleteTask: { task in
                showOverdueSheet = false
                presentTodoDeleteConfirm(task)
            },
            onClearTrash: {
                Task { @MainActor in
                    do {
                        try await viewModel.clearTrashBin()
                        showOverdueSheet = false
                    } catch {
                        await viewModel.loadTasks(silent: true, force: true)
                    }
                }
            }
        )
        .environment(\.locale, appSettings.appLocale)
        .environment(\.layoutDirection, appSettings.layoutDirection)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var createFlexibleSheet: some View {
        EditTaskView(
            formMode: .flexible,
            onSaveSuccess: { _ in
                Task {
                    await viewModel.loadTasks(silent: true, force: true)
                    await scheduleViewModel.loadTasks(silent: true)
                }
            },
            onAlarmSync: { task in
                scheduleViewModel.syncAlarms(for: task)
            }
        )
        .id(createTaskFormInstanceID)
        .environmentObject(appRouter)
        .presentationDetents([.large])
        .duoReadableContentWidth()
    }

    private func editFlexibleSheet(task: FamilyTask) -> some View {
        let role = TaskEditAccess.role(
            of: appRouter.selectedMembershipId,
            in: viewModel.householdMembers
        )
        let allowsEditing = TaskEditAccess.canEdit(
            task,
            membershipId: appRouter.selectedMembershipId,
            role: role
        )
        return EditTaskView(
            task: task,
            familyProfiles: viewModel.familyProfiles,
            allowsEditing: allowsEditing,
            onUpdateSuccess: { _ in
                Task {
                    await viewModel.loadTasks(silent: true, force: true)
                    await scheduleViewModel.loadTasks(silent: true)
                }
            },
            onAlarmSync: { updated in
                scheduleViewModel.syncAlarms(for: updated)
            }
        )
        .environmentObject(appRouter)
        .environment(\.locale, appSettings.appLocale)
        .environment(\.layoutDirection, appSettings.layoutDirection)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .duoReadableContentWidth()
    }

    // MARK: - Notification deep link

    @MainActor
    private func openPendingFlexibleTaskIfNeeded() {
        guard let pending = appRouter.pendingTaskReminderTap else { return }
        guard pending.isFlexibleTodo else { return }
        guard appRouter.selectedHouseholdId == pending.householdId else { return }
        guard let task = viewModel.flexibleTasks.first(where: { $0.id == pending.taskId }) else {
            // 组织已匹配且任务列表已更新，但目标任务不存在：留在组织主页，清空深链状态。
            appRouter.consumePendingTaskReminderTap()
            return
        }

        taskForEditSheet = task
        appRouter.consumePendingTaskReminderTap()
    }

    private func beginCompleteFlexibleTask(_ task: FamilyTask, playsListExitAnimation: Bool = true) {
        guard completionInFlightTaskIDs.contains(task.id) == false else { return }

        completionInFlightTaskIDs.insert(task.id)

        if playsListExitAnimation == false {
            Task { @MainActor in
                do {
                    try await viewModel.completeFlexibleTask(
                        task,
                        actingMembershipId: appRouter.selectedMembershipId
                    )
                    await scheduleViewModel.loadTasks(silent: true)
                } catch {
                    await viewModel.loadTasks(silent: true, force: true)
                }
                completionInFlightTaskIDs.remove(task.id)
            }
            return
        }

        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
            completionCheckedTaskIDs.insert(task.id)
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 260_000_000)

            withAnimation(.easeIn(duration: 0.52)) {
                completionFlyingTaskIDs.insert(task.id)
            }

            try? await Task.sleep(nanoseconds: 520_000_000)

            do {
                try await viewModel.completeFlexibleTask(
                    task,
                    actingMembershipId: appRouter.selectedMembershipId
                )
                completionFlyingTaskIDs.remove(task.id)
                completionCheckedTaskIDs.remove(task.id)
                await scheduleViewModel.loadTasks(silent: true)
            } catch {
                completionFlyingTaskIDs.remove(task.id)
                completionCheckedTaskIDs.remove(task.id)
                await viewModel.loadTasks(silent: true, force: true)
            }

            completionInFlightTaskIDs.remove(task.id)
        }
    }

    private var showsTodoSummaryFooter: Bool {
        viewModel.overdueTasks.isEmpty == false || viewModel.completedTasks.isEmpty == false
    }

    private var todoListScrollView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if viewModel.mainSectionedTasks().isEmpty {
                    overdueOnlyPlaceholderContent
                } else {
                    ForEach(viewModel.mainSectionedTasks(), id: \.0.id) { section, tasks in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.titleKey)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)

                            ForEach(tasks) { task in
                                let isFlying = completionFlyingTaskIDs.contains(task.id)
                                let isDeleteFading = deletionFadingTaskIDs.contains(task.id)
                                TodoFlexibleRow(
                                    task: task,
                                    displayTitle: viewModel.displayTitle(for: task),
                                    forWhomAvatars: viewModel.forWhomAvatarSources(for: task),
                                    deadlineLabel: deadlineLabel(for: task),
                                    style: .active,
                                    hasAttachments: viewModel.taskHasAttachments(task),
                                    isCompletionChecked: completionCheckedTaskIDs.contains(task.id),
                                    onToggleComplete: {
                                        beginCompleteFlexibleTask(task)
                                    },
                                    onOpen: {
                                        taskForEditSheet = task
                                    },
                                    onDelete: {
                                        presentTodoDeleteConfirm(task)
                                    }
                                )
                                .scaleEffect(
                                    isDeleteFading ? 0.86 : (isFlying ? 0.22 : 1),
                                    anchor: .center
                                )
                                .offset(x: isFlying ? 72 : 0, y: isFlying ? 220 : 0)
                                .opacity((isFlying || isDeleteFading) ? 0 : 1)
                                .zIndex(isFlying || isDeleteFading ? 2 : 0)
                                .allowsHitTesting(
                                    isFlying == false
                                        && isDeleteFading == false
                                        && completionInFlightTaskIDs.contains(task.id) == false
                                        && deletionInFlightTaskIDs.contains(task.id) == false
                                )
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.always)
        .refreshable {
            await refreshTodos()
        }
    }

    private var todoStickyBoardScrollView: some View {
        let partitions = viewModel.stickyBoardPartitions()
        return TodoStickyBoardView(
            nearTasks: partitions.near,
            farTasks: partitions.far,
            overdueCount: viewModel.trashBinCount,
            completedCount: viewModel.completedTasks.count,
            displayTitle: { viewModel.displayTitle(for: $0) },
            forWhomAvatars: { viewModel.forWhomAvatarSources(for: $0) },
            detailLines: { stickyDetailLines(for: $0) },
            hasAttachments: { viewModel.taskHasAttachments($0) },
            isCompletionChecked: { completionCheckedTaskIDs.contains($0) },
            isFlying: { completionFlyingTaskIDs.contains($0) },
            isDeleteFading: { deletionFadingTaskIDs.contains($0) },
            isInteractionLocked: {
                completionInFlightTaskIDs.contains($0) || deletionInFlightTaskIDs.contains($0)
            },
            onToggleComplete: { beginCompleteFlexibleTask($0) },
            onOpen: { taskForEditSheet = $0 },
            onOpenOverdueBin: { showOverdueSheet = true },
            onOpenCompletedArchive: { showCompletedSheet = true },
            onDropComplete: { beginCompleteFlexibleTask($0, playsListExitAnimation: false) },
            onDropDelete: { task in
                Task { await beginDeleteFlexibleTask(task, playsExitAnimation: false) }
            },
            onAnimatedDelete: { task in
                Task { await beginDeleteFlexibleTask(task, playsExitAnimation: true) }
            },
            showsFitAllNotesButton: $stickyShowsFitAllNotes,
            fitAllNotesRequestID: $stickyFitAllNotesRequestID,
            showsFlipBoardButton: $stickyShowsFlipBoard,
            flipBoardRequestID: $stickyFlipBoardRequestID,
            showingFarSideForChrome: $stickyShowingFarSide
        )
        .refreshable {
            await refreshTodos()
        }
    }

    private func presentTodoDeleteConfirm(_ task: FamilyTask) {
        taskPendingDelete = task
        isShowingTodoDeleteAlert = true
    }

    @MainActor
    private func beginDeleteFlexibleTask(
        _ task: FamilyTask,
        playsExitAnimation: Bool = true
    ) async {
        guard deletionInFlightTaskIDs.contains(task.id) == false else { return }
        deletionInFlightTaskIDs.insert(task.id)

        if playsExitAnimation {
            withAnimation(.easeOut(duration: todoDeletionFadeDuration)) {
                deletionFadingTaskIDs.insert(task.id)
            }
            try? await Task.sleep(
                nanoseconds: UInt64(todoDeletionFadeDuration * 1_000_000_000)
            )
        }

        do {
            try await viewModel.deleteFlexibleTask(
                task,
                actingMembershipId: appRouter.selectedMembershipId
            )
            deletionFadingTaskIDs.remove(task.id)
            await scheduleViewModel.loadTasks(silent: true)
        } catch {
            withAnimation(.easeOut(duration: 0.2)) {
                deletionFadingTaskIDs.remove(task.id)
            }
            await viewModel.loadTasks(silent: true, force: true)
        }

        deletionInFlightTaskIDs.remove(task.id)
    }

    private var todoSummaryFooterRow: some View {
        HStack(spacing: 10) {
            if viewModel.overdueTasks.isEmpty == false {
                compactOverdueSummaryCard
                    .frame(maxWidth: .infinity)
            }
            if viewModel.completedTasks.isEmpty == false {
                compactCompletedSummaryCard
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var completedOnlyScrollView: some View {
        ScrollView {
            VStack(spacing: 20) {
                ContentUnavailableView {
                    Label(L10n.Common.noToDosYet.localized, systemImage: "checklist")
                } description: {
                    Text(L10n.Common.allActiveToDosAreDoneViewYourHistoryBel.localized)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.always)
        .refreshable {
            await refreshTodos()
        }
    }

    private func pullToRefreshScrollContainer<Content: View>(
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        GeometryReader { proxy in
            ScrollView {
                content()
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.always)
            .refreshable {
                await refreshTodos()
            }
        }
    }

    private func refreshTodos() async {
        await LocalFirstSyncCoordinator.syncNow(reason: "pullToRefreshTodos")
        await viewModel.loadTasks(silent: true, force: true)
        await scheduleViewModel.loadTasks(silent: true)
    }

    private var compactCompletedSummaryCard: some View {
        Button {
            showCompletedSheet = true
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.body)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                Text(
                    String(
                        format: AppLocalized.string(L10n.Common.lldToDoSCompleted, locale: locale),
                        Int64(viewModel.completedTasks.count)
                    )
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.numericText())
                .animation(.spring(response: 0.38, dampingFraction: 0.82), value: viewModel.completedTasks.count)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.green.opacity(0.45), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Common.viewCompletedToDos)
    }

    private var overdueOnlyPlaceholderContent: some View {
        ContentUnavailableView {
            Label(L10n.Common.nothingDueSoon.localized, systemImage: "checklist")
        } description: {
            Text(L10n.Common.tapToReviewAndAdjustDeadlines.localized)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 32)
        .padding(.bottom, 24)
    }

    private var compactOverdueSummaryCard: some View {
        Button {
            showOverdueSheet = true
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                        .font(.body)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                Text(L10n.Common.lldOverdue.formatted(locale: locale, viewModel.overdueTasks.count))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.gray.opacity(0.25), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Schedule.viewOverdueTasks)
    }

    private func presentCreateFlexible() {
        // 与 Schedule 一致：直接打开创建页；多群组时在表单顶栏切换写入组织。
        createTaskFormInstanceID = UUID()
        isShowingCreateFlexibleSheet = true
    }

    /// household 或 auth bootstrap 完成后触发待办加载，避免 JWT 刷新前过早请求。
    private var todoLoadTrigger: String {
        "\(appRouter.viewHouseholdIdsToken)-\(appRouter.hasCompletedAuthBootstrap)"
    }

    private func bindHouseholdContext() {
        viewModel.setHouseholdContext(appRouter.selectedHouseholdId)
        viewModel.setViewHouseholdIds(appRouter.selectedHouseholdIds)
        scheduleViewModel.setHouseholdContext(appRouter.selectedHouseholdId)
        scheduleViewModel.setViewHouseholdIds(appRouter.selectedHouseholdIds)
        scheduleViewModel.setViewerProfileId(appRouter.selectedProfileId)
        listViewModel.setMembershipIdsByHousehold(Self.membershipIdsByHousehold(from: appRouter))
        listViewModel.setHouseholdContext(
            householdId: appRouter.selectedHouseholdId,
            membershipId: appRouter.selectedMembershipId,
            profileId: appRouter.selectedProfileId
        )
        listViewModel.setViewHouseholdIds(appRouter.selectedHouseholdIds)
    }

    private static func membershipIdsByHousehold(from appRouter: AppRouter) -> [UUID: UUID] {
        Dictionary(uniqueKeysWithValues: appRouter.selectableHouseholds.map { ($0.id, $0.membershipId) })
    }

    private func completedLabel(for task: FamilyTask) -> String {
        let fmt = task.updatedAt.formatted(
            .dateTime
                .year()
                .month(.defaultDigits)
                .day(.defaultDigits)
                .hour(.defaultDigits(amPM: .omitted))
                .minute(.defaultDigits)
                .locale(locale)
        )
        return String(
            format: AppLocalized.string(L10n.Common.completedOn, locale: locale),
            fmt
        )
    }

    private func deadlineLabel(for task: FamilyTask) -> String? {
        guard let day = task.flexibleDeadlineDay else {
            return nil
        }
        let fmt = day.formatted(
            .dateTime
                .month(.defaultDigits)
                .day(.defaultDigits)
                .weekday(.abbreviated)
                .locale(locale)
        )
        return String(
            format: AppLocalized.string(L10n.Common.dueBy2, locale: locale),
            fmt
        )
    }

    /// 便签次要信息：截止日 → 地点 → 备注，至多 2 条（与标题合计 ≤ 3）。
    private func stickyDetailLines(for task: FamilyTask) -> [String] {
        var lines: [String] = []
        if let deadline = deadlineLabel(for: task) {
            lines.append(deadline)
        }
        if let location = stickyLocationLine(for: task) {
            lines.append(location)
        }
        if let note = stickyNoteLine(for: task) {
            lines.append(note)
        }
        return Array(lines.prefix(2))
    }

    private func stickyLocationLine(for task: FamilyTask) -> String? {
        let name = task.locationData?.name?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, name.isEmpty == false {
            return name
        }
        let address = task.locationData?.address?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let address, address.isEmpty == false {
            return address
        }
        return nil
    }

    private func stickyNoteLine(for task: FamilyTask) -> String? {
        let raw = task.description?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, raw.isEmpty == false else { return nil }
        if let firstLine = raw.split(whereSeparator: \.isNewline).first {
            let line = String(firstLine).trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? nil : line
        }
        return raw
    }
}

// MARK: - Completed sheet

private struct CompletedTasksListView: View {
    @Environment(\.dismiss) private var dismiss

    let tasks: [FamilyTask]
    let displayTitle: (FamilyTask) -> String
    let forWhomAvatars: (FamilyTask) -> [TaskCardAvatarSource]
    var taskHasAttachments: (FamilyTask) -> Bool = { $0.hasAttachmentURLs }
    let completedLabel: (FamilyTask) -> String
    let onSelectTask: (FamilyTask) -> Void
    var onDeleteTask: ((FamilyTask) -> Void)? = nil

    var body: some View {
        NavigationStack {
            Group {
                if tasks.isEmpty {
                    ContentUnavailableView {
                        Label(L10n.Common.noCompletedToDos.localized, systemImage: "checkmark.circle")
                    } description: {
                        Text(L10n.Common.completedToDosWillAppearHere.localized)
                    }
                } else {
                    List {
                        ForEach(tasks) { task in
                            Button {
                                onSelectTask(task)
                            } label: {
                                TodoFlexibleRow(
                                    task: task,
                                    displayTitle: displayTitle(task),
                                    forWhomAvatars: forWhomAvatars(task),
                                    deadlineLabel: completedLabel(task),
                                    style: .completed,
                                    hasAttachments: taskHasAttachments(task),
                                    onOpen: { onSelectTask(task) },
                                    onDelete: { onDeleteTask?(task) }
                                )
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(AppTheme.ColorToken.background.ignoresSafeArea())
            .navigationTitle(L10n.Common.completed.localized)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.Common.close) {
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Overdue sheet

private struct OverdueTasksListView: View {
    @Environment(\.dismiss) private var dismiss

    let tasks: [FamilyTask]
    let displayTitle: (FamilyTask) -> String
    let forWhomAvatars: (FamilyTask) -> [TaskCardAvatarSource]
    var taskHasAttachments: (FamilyTask) -> Bool = { $0.hasAttachmentURLs }
    let deadlineLabel: (FamilyTask) -> String?
    let onSelectTask: (FamilyTask) -> Void
    var onDeleteTask: ((FamilyTask) -> Void)? = nil
    var onClearTrash: (() -> Void)? = nil

    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(tasks) { task in
                    Button {
                        onSelectTask(task)
                    } label: {
                        TodoFlexibleRow(
                            task: task,
                            displayTitle: displayTitle(task),
                            forWhomAvatars: forWhomAvatars(task),
                            deadlineLabel: deadlineLabel(task),
                            style: .overdue,
                            hasAttachments: taskHasAttachments(task),
                            onOpen: { onSelectTask(task) },
                            onDelete: { onDeleteTask?(task) }
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppTheme.ColorToken.background.ignoresSafeArea())
            .navigationTitle(L10n.Common.overdue.localized)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.Todo.clear) {
                        showClearConfirm = true
                    }
                    .disabled(tasks.isEmpty || onClearTrash == nil)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.Common.close) {
                        dismiss()
                    }
                }
            }
            .alert(
                L10n.Todo.clearTrashConfirmTitle,
                isPresented: $showClearConfirm
            ) {
                Button(L10n.Todo.clear, role: .destructive) {
                    onClearTrash?()
                }
                Button(L10n.Common.cancel, role: .cancel) {}
            } message: {
                Text(L10n.Todo.clearTrashConfirmMessage.localized)
            }
        }
    }
}

// MARK: - Display mode

private enum TodoDisplayMode: String {
    case list
    case sticky
}

private enum TodoContentSection: String {
    case todos
    case lists
}

// MARK: - Row

struct TodoFlexibleRow: View {
    enum Style {
        case active
        case overdue
        case completed
    }

    @Environment(\.colorScheme) private var colorScheme

    let task: FamilyTask
    let displayTitle: String
    let forWhomAvatars: [TaskCardAvatarSource]
    let deadlineLabel: String?
    let style: Style
    var hasAttachments: Bool = false
    var isCompletionChecked: Bool = false
    var onToggleComplete: (() -> Void)? = nil
    var onOpen: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            leadingControl

            VStack(alignment: .leading, spacing: 4) {
                Text(displayTitle)
                    .font(.headline)
                    .foregroundStyle(titleColor)
                    .strikethrough(style == .completed)
                    .lineLimit(2)

                if let deadlineLabel {
                    Text(deadlineLabel)
                        .font(.footnote)
                        .foregroundStyle(subtitleColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                onOpen?()
            }

            if forWhomAvatars.isEmpty == false {
                TaskCardForWhomTrailing(
                    sources: forWhomAvatars,
                    style: .compact,
                    showsEmptyPlaceholder: false,
                    accentColor: task.cardThemeAccentColor
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .padding(.bottom, hasAttachments ? 12 : 0)
        .background(rowBackground)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(task.cardHeaderAccentColor)
                .frame(width: 4)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(cardBorderColor, lineWidth: 1)
        }
        .overlay(alignment: .bottomTrailing) {
            if hasAttachments {
                Image(systemName: "paperclip")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.taskCardSecondary(for: colorScheme))
                    .padding(.trailing, 10)
                    .padding(.bottom, 6)
                    .accessibilityLabel(L10n.Common.attachments.localized)
            }
        }
        .taskLongPressContextMenu(
            showsComplete: style == .active && onToggleComplete != nil && isCompletionChecked == false,
            onEdit: { onOpen?() },
            onComplete: { onToggleComplete?() },
            onDelete: { onDelete?() }
        )
    }

    private var rowBackground: Color {
        let surface = Color.taskCardSurface(for: colorScheme)
        return style == .completed ? surface.opacity(0.72) : surface
    }

    @ViewBuilder
    private var leadingControl: some View {
        if style == .active, let onToggleComplete {
            Button(action: onToggleComplete) {
                Image(systemName: isCompletionChecked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isCompletionChecked ? .green : task.cardThemeAccentColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.Common.markAsComplete)
            .disabled(isCompletionChecked)
        } else {
            Image(systemName: leadingSymbolName)
                .font(.subheadline)
                .foregroundStyle(leadingSymbolColor)
                .frame(width: 24)
        }
    }

    private var cardBorderColor: Color {
        switch style {
        case .completed:
            return Color.green.opacity(0.55)
        case .active, .overdue:
            return Color.taskCardStroke(for: colorScheme)
        }
    }

    private var leadingSymbolName: String {
        switch style {
        case .completed:
            return "checkmark.circle.fill"
        case .active, .overdue:
            return "flag.fill"
        }
    }

    private var leadingSymbolColor: Color {
        switch style {
        case .overdue:
            return .red
        case .completed:
            return .green
        case .active:
            return task.cardThemeAccentColor
        }
    }

    private var titleColor: Color {
        Color.taskCardTitle(for: colorScheme)
    }

    private var subtitleColor: Color {
        switch style {
        case .overdue:
            return .red.opacity(0.9)
        case .completed, .active:
            return Color.taskCardSecondary(for: colorScheme)
        }
    }
}

#if DEBUG
#Preview {
    TodoListView()
        .environmentObject(AppRouter())
        .environmentObject(AppSettingsManager.shared)
        .environmentObject(GroupSwitcherCoordinator())
}
#endif
