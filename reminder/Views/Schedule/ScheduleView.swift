import SwiftUI
import Kingfisher

/// Day 模式：周历条 + 全天条 + 锚点时间轴（由 `TaskListView` 嵌入）。
struct TaskModeDayView: View {
    @Environment(\.locale) private var locale
    @EnvironmentObject private var appSettings: AppSettingsManager

    private let taskFlowCompactGapHeight: CGFloat = ScheduleTimelineMetrics.taskFlowGapHeight
    private let taskFlowLongIdleThreshold: TimeInterval = 3600
    /// 未收到 ScrollView 宽度前占位，避免首张卡片过窄（约等于常见屏宽减去左右边距与时间列）。
    private let allDayCardFallbackWidth: CGFloat = 300

    private var displayCalendar: Calendar { appSettings.effectiveCalendar }

    private var resolvedAllDayCardWidth: CGFloat {
        allDayCardSlotWidth > 8 ? allDayCardSlotWidth : allDayCardFallbackWidth
    }

    /// 固定锚点：用于把三页窗口映射成真实自然周（与 `weekOffset` 搭配使用）。
    @State private var weekEpochStart: Date = TaskModeDayView.startOfWeek(for: Date())
    /// 相对 `weekEpochStart` 的周偏移。
    @State private var weekOffset: Int = 0
    /// 三页窗口：0 上一周 / 1 当前周 / 2 下一周。
    @State private var pagerSlot: Int = ScheduleWeekCalendar.pagerCenterSlot

    @ObservedObject var viewModel: ScheduleViewModel
    @Binding var selectedDate: Date

    /// 横向全天列表可视区域宽度，用于单卡宽度与下方 `TaskCardView` 一致。
    @State private var allDayCardSlotWidth: CGFloat = 0
    @State private var daySlideInsertionEdge: Edge = .trailing
    @State private var interactiveDayDragOffset: CGFloat = 0
    /// 横向切日滑动进行中时抑制按钮点击，避免“滑完误触”。
    @State private var isDaySwipeGestureActive = false
    /// 同一次拖动手势锁定单一轴向，避免斜向同时切日与纵向滚动。
    @State private var daySwipeLockedAxis: Axis? = nil

    private let daySwipeSpring = Animation.spring(response: 0.34, dampingFraction: 0.88)
    private let dayDragMaxOffset: CGFloat = 96
    private let daySwipeSuppressTapClearDelayNanoseconds: UInt64 = 80_000_000
    /// 超过该位移后判定手势轴向（pt）。
    private let daySwipeAxisLockThreshold: CGFloat = 10

    let onTaskSelect: (FamilyTask) -> Void
    var onTaskComplete: ((FamilyTask) -> Void)? = nil
    var onTaskDelete: ((FamilyTask) -> Void)? = nil
    let onRefresh: (() async -> Void)?

    init(
        selectedDate: Binding<Date>,
        viewModel: ScheduleViewModel,
        onTaskSelect: @escaping (FamilyTask) -> Void,
        onTaskComplete: ((FamilyTask) -> Void)? = nil,
        onTaskDelete: ((FamilyTask) -> Void)? = nil,
        onRefresh: (() async -> Void)? = nil
    ) {
        self._selectedDate = selectedDate
        self.viewModel = viewModel
        self.onTaskSelect = onTaskSelect
        self.onTaskComplete = onTaskComplete
        self.onTaskDelete = onTaskDelete
        self.onRefresh = onRefresh
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 独立子视图 + Equatable：切日拖动只更新 offset 时跳过周条重建。
            TaskModeDayWeekStripPager(
                weekEpochStart: $weekEpochStart,
                weekOffset: $weekOffset,
                pagerSlot: $pagerSlot,
                selectedDay: selectedDay,
                scheduledTasks: viewModel.scheduledTasks,
                displayCalendar: displayCalendar,
                locale: locale,
                onSelectDay: { day in
                    let forward = day > selectedDay
                    applySelectedDate(day, insertionEdge: forward ? .trailing : .leading)
                }
            )
            .equatable()

            if viewModel.tasks.isEmpty, let errorMessage = viewModel.errorMessage {
                ContentUnavailableView {
                    Label(AppLocalized.string(L10n.Common.loading, locale: locale), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(AppLocalized.string(L10n.Common.reload, locale: locale)) {
                        Task {
                            await refreshTasks()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                dayContentHost
            }
        }
        .onAppear {
            weekOffset = weekOffsetForDate(selectedDate)
            pagerSlot = ScheduleWeekCalendar.pagerCenterSlot
        }
        .onChange(of: selectedDate) { oldValue, newValue in
            updateDaySlideDirection(from: oldValue, to: newValue)
            let normalized = dayID(for: newValue)
            let targetWeekPage = weekOffsetForDate(normalized)
            if weekOffset != targetWeekPage {
                withAnimation(.easeInOut(duration: 0.25)) {
                    weekOffset = targetWeekPage
                    pagerSlot = ScheduleWeekCalendar.pagerCenterSlot
                }
            }
        }
        .onChange(of: pagerSlot) { oldSlot, newSlot in
            handleWeekPagerSlotChange(from: oldSlot, to: newSlot)
        }
    }

    private var dayContentHost: some View {
        ZStack(alignment: .top) {
            TaskModeDaySchedulePane(
                selectedDay: selectedDay,
                selectedDate: $selectedDate,
                dayTasks: selectedDateTasks,
                isLoading: viewModel.isLoading,
                errorMessage: viewModel.errorMessage,
                allDayCardSlotWidth: $allDayCardSlotWidth,
                resolvedAllDayCardWidth: resolvedAllDayCardWidth,
                locale: locale,
                displayCalendar: displayCalendar,
                taskFlowCompactGapHeight: taskFlowCompactGapHeight,
                taskFlowLongIdleThreshold: taskFlowLongIdleThreshold,
                verticalScrollDisabled: daySwipeLockedAxis == .horizontal,
                horizontalStripScrollDisabled: daySwipeLockedAxis == .vertical,
                viewModel: viewModel,
                onTaskSelect: onTaskSelect,
                onTaskComplete: onTaskComplete,
                onTaskDelete: onTaskDelete,
                onRefresh: onRefresh
            )
            .id(selectedDay)
            .transition(dayContentTransition)
        }
        .animation(daySwipeSpring, value: selectedDay)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .offset(x: interactiveDayDragOffset)
        .clipped()
        .simultaneousGesture(dayChangeDragGesture)
    }

    private var dayContentTransition: AnyTransition {
        let removalEdge: Edge = daySlideInsertionEdge == .trailing ? .leading : .trailing
        // 仅位移、不加 opacity，避免切日时整页时间轴做半透明合成。
        return .asymmetric(
            insertion: .move(edge: daySlideInsertionEdge),
            removal: .move(edge: removalEdge)
        )
    }

    /// `date` 所在自然周相对 `weekEpochStart` 是第几周。
    private func weekOffsetForDate(_ date: Date) -> Int {
        ScheduleWeekCalendar.weekOffset(
            for: dayID(for: date),
            epochStart: weekEpochStart,
            calendar: displayCalendar
        )
    }

    private func handleWeekPagerSlotChange(from oldSlot: Int, to newSlot: Int) {
        guard oldSlot != newSlot else { return }
        switch newSlot {
        case 0:
            weekOffset -= 1
            normalizeWeekEpochIfNeeded()
            recenterWeekPagerSlot()
        case 2:
            weekOffset += 1
            normalizeWeekEpochIfNeeded()
            recenterWeekPagerSlot()
        default:
            break
        }
    }

    private func recenterWeekPagerSlot() {
        guard pagerSlot != ScheduleWeekCalendar.pagerCenterSlot else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pagerSlot = ScheduleWeekCalendar.pagerCenterSlot
        }
    }

    private func normalizeWeekEpochIfNeeded() {
        guard abs(weekOffset) > 52 else { return }
        weekEpochStart = ScheduleWeekCalendar.weekStart(
            forOffset: weekOffset,
            epochStart: weekEpochStart,
            calendar: displayCalendar
        )
        weekOffset = 0
    }

    private static func startOfWeek(for date: Date, calendar cal: Calendar = AppDisplayTimeZone.calendar()) -> Date {
        ScheduleWeekCalendar.startOfWeek(for: date, calendar: cal)
    }

    private var dayChangeDragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { value in
                let horizontalTranslation = value.translation.width
                let verticalTranslation = value.translation.height
                if daySwipeLockedAxis == nil {
                    let distance = hypot(horizontalTranslation, verticalTranslation)
                    guard distance >= daySwipeAxisLockThreshold else { return }
                    daySwipeLockedAxis = abs(horizontalTranslation) > abs(verticalTranslation)
                        ? .horizontal
                        : .vertical
                }
                guard daySwipeLockedAxis == .horizontal else { return }
                if isDaySwipeGestureActive == false {
                    isDaySwipeGestureActive = true
                }
                let damped = horizontalTranslation * 0.55
                interactiveDayDragOffset = max(-dayDragMaxOffset, min(dayDragMaxOffset, damped))
            }
            .onEnded { value in
                let lockedAxis = daySwipeLockedAxis
                daySwipeLockedAxis = nil
                defer { scheduleClearDaySwipeTapSuppression() }
                guard lockedAxis == .horizontal else {
                    resetInteractiveDayDrag()
                    return
                }
                let horizontalTranslation = value.translation.width
                let predicted = value.predictedEndTranslation.width
                let effective = abs(predicted) > abs(horizontalTranslation) ? predicted : horizontalTranslation
                if effective > 50 {
                    goToPreviousDay()
                } else if effective < -50 {
                    goToNextDay()
                } else {
                    resetInteractiveDayDrag()
                }
            }
    }

    private func scheduleClearDaySwipeTapSuppression() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: daySwipeSuppressTapClearDelayNanoseconds)
            isDaySwipeGestureActive = false
        }
    }

    private func resetInteractiveDayDrag() {
        withAnimation(daySwipeSpring) {
            interactiveDayDragOffset = 0
        }
    }

    private func goToPreviousDay() {
        let calendar = displayCalendar
        guard let newDate = calendar.date(byAdding: .day, value: -1, to: selectedDay) else { return }
        applySelectedDate(calendar.startOfDay(for: newDate), insertionEdge: .leading)
    }

    private func goToNextDay() {
        let calendar = displayCalendar
        guard let newDate = calendar.date(byAdding: .day, value: 1, to: selectedDay) else { return }
        applySelectedDate(calendar.startOfDay(for: newDate), insertionEdge: .trailing)
    }

    private func applySelectedDate(_ day: Date, insertionEdge: Edge) {
        let normalized = dayID(for: day)
        guard normalized != selectedDay else {
            resetInteractiveDayDrag()
            return
        }
        daySlideInsertionEdge = insertionEdge
        withAnimation(daySwipeSpring) {
            interactiveDayDragOffset = 0
            selectedDate = normalized
        }
    }

    private func updateDaySlideDirection(from oldValue: Date, to newValue: Date) {
        let oldDay = dayID(for: oldValue)
        let newDay = dayID(for: newValue)
        guard oldDay != newDay else { return }
        daySlideInsertionEdge = newDay > oldDay ? .trailing : .leading
    }

    private func refreshTasks() async {
        if let onRefresh {
            await onRefresh()
        } else {
            await LocalFirstSyncCoordinator.syncNow(reason: "pullToRefreshScheduleDay")
            await viewModel.loadTasks(silent: true)
        }
    }

    private var selectedDateTasks: [FamilyTask] {
        let day = selectedDay
        let cal = displayCalendar
        return viewModel.scheduledTasks
            .filter { task in
                task.scheduleDisplayDay(displayCalendar: cal) == day
            }
            .sorted { lhs, rhs in
                ScheduleTimelineMetrics.timelineSortsBefore(
                    lhs,
                    rhs,
                    anchor: { $0.dueDate ?? $0.originalDueDate ?? $0.createdAt }
                )
            }
    }

    private func dayID(for date: Date) -> Date {
        displayCalendar.startOfDay(for: date)
    }

    private var selectedDay: Date {
        dayID(for: selectedDate)
    }
}

// MARK: - Day schedule pane

/// 日内容（全天条 + 时间轴）。与拖动 offset 解耦，避免跟手滑动时反复重建周条。
private struct TaskModeDaySchedulePane: View {
    let selectedDay: Date
    @Binding var selectedDate: Date
    let dayTasks: [FamilyTask]
    let isLoading: Bool
    let errorMessage: String?
    @Binding var allDayCardSlotWidth: CGFloat
    let resolvedAllDayCardWidth: CGFloat
    let locale: Locale
    let displayCalendar: Calendar
    let taskFlowCompactGapHeight: CGFloat
    let taskFlowLongIdleThreshold: TimeInterval
    var verticalScrollDisabled: Bool = false
    var horizontalStripScrollDisabled: Bool = false
    @ObservedObject var viewModel: ScheduleViewModel
    let onTaskSelect: (FamilyTask) -> Void
    var onTaskComplete: ((FamilyTask) -> Void)? = nil
    var onTaskDelete: ((FamilyTask) -> Void)? = nil
    let onRefresh: (() async -> Void)?

    var body: some View {
        let pinnedAllDay = dayTasks.filter(\.isAllDay)
        let timed = dayTasks.filter { $0.isAllDay == false }

        VStack(alignment: .leading, spacing: 10) {
            if pinnedAllDay.isEmpty == false {
                allDayTasksPinnedStrip(tasks: pinnedAllDay)
            }
            timelineSection(timedTasks: timed, dayTasksIsEmpty: dayTasks.isEmpty)
        }
    }

    @ViewBuilder
    private func timelineSection(timedTasks: [FamilyTask], dayTasksIsEmpty: Bool) -> some View {
        Group {
            if isLoading {
                pullToRefreshScrollContainer(minHeight: 360) {
                    ProgressView(AppLocalized.string(L10n.Schedule.loadingTasks, locale: locale))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
                }
            } else if let errorMessage {
                pullToRefreshScrollContainer(minHeight: 360) {
                    ContentUnavailableView {
                        Label(AppLocalized.string(L10n.Common.loading, locale: locale), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button(AppLocalized.string(L10n.Common.reload, locale: locale)) {
                            Task { await refreshTasks() }
                        }
                    }
                }
            } else {
                ZStack {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 0) {
                                if timedTasks.isEmpty == false {
                                    ScheduleTaskAnchorFlow(
                                        timedTasks: timedTasks,
                                        selectedCalendarDay: selectedDay,
                                        compactGapHeight: taskFlowCompactGapHeight,
                                        longIdleThreshold: taskFlowLongIdleThreshold,
                                        taskAnchor: taskDisplayDate,
                                        taskEnd: { $0.timelineEndDate },
                                        forWhomAvatars: { viewModel.forWhomAvatarSources(for: $0) },
                                        assigneeLabel: { viewModel.assigneeLabel(for: $0, locale: locale) },
                                        displayTitle: { viewModel.displayTitle(for: $0) },
                                        taskHasAttachments: { viewModel.taskHasAttachments($0) },
                                        onTaskTap: onTaskSelect,
                                        onTaskComplete: onTaskComplete,
                                        onTaskDelete: onTaskDelete
                                    )
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .top)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                        }
                        .scrollDisabled(verticalScrollDisabled)
                        .background {
                            #if canImport(UIKit)
                            VerticalScrollEnableBridge(isEnabled: verticalScrollDisabled == false)
                                .allowsHitTesting(false)
                            #endif
                        }
                        .refreshable { await refreshTasks() }
                        .onAppear {
                            scrollTaskAnchorFlowToInitial(proxy: proxy, timedTasks: timedTasks, animated: false)
                        }
                        .onChange(of: selectedDate) { _, _ in
                            scrollTaskAnchorFlowToInitial(proxy: proxy, timedTasks: timedTasks)
                        }
                    }

                    if dayTasksIsEmpty {
                        emptyStateView()
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func allDayTasksPinnedStrip(tasks: [FamilyTask]) -> some View {
        HStack(alignment: .top, spacing: ScheduleTimelineMetrics.rowSpacing) {
            Text(L10n.Common.allDay.localized)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: ScheduleTimelineMetrics.timeColumnWidth, alignment: .trailing)
                .padding(.top, 2)

            Color.clear
                .frame(width: ScheduleTimelineMetrics.axisColumnWidth)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tasks) { task in
                        AllDayTaskRowView(
                            task: task,
                            displayTitle: viewModel.displayTitle(for: task),
                            forWhomAvatars: viewModel.forWhomAvatarSources(for: task),
                            hasAttachments: viewModel.taskHasAttachments(task),
                            onEdit: { onTaskSelect(task) },
                            onComplete: onTaskComplete.map { handler in { handler(task) } },
                            onDelete: onTaskDelete.map { handler in { handler(task) } }
                        )
                        .frame(width: resolvedAllDayCardWidth)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(Rectangle())
                        .onTapGesture { onTaskSelect(task) }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollDisabled(horizontalStripScrollDisabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                if abs(width - allDayCardSlotWidth) > 0.5 {
                    allDayCardSlotWidth = width
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func pullToRefreshScrollContainer<Content: View>(
        minHeight: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, minHeight: minHeight)
        }
        .scrollDisabled(verticalScrollDisabled)
        .refreshable { await refreshTasks() }
    }

    private func refreshTasks() async {
        if let onRefresh {
            await onRefresh()
        } else {
            await LocalFirstSyncCoordinator.syncNow(reason: "pullToRefreshScheduleList")
            await viewModel.loadTasks(silent: true)
        }
    }

    private func scrollTaskAnchorFlowToInitial(
        proxy: ScrollViewProxy,
        timedTasks: [FamilyTask],
        animated: Bool = true
    ) {
        guard timedTasks.isEmpty == false else { return }
        let viewingToday = displayCalendar.isDateInToday(selectedDay)
        let sorted = ScheduleTimelineMetrics.sortedForTimeline(timedTasks, anchor: taskDisplayDate)
        guard let first = sorted.first else { return }
        let firstID = "task-\(first.id.uuidString)"

        let action = {
            if viewingToday {
                proxy.scrollTo(ScheduleAnchorFlowScrollIDs.nowMarker, anchor: .top)
            } else {
                proxy.scrollTo(firstID, anchor: .top)
            }
        }

        if animated {
            withAnimation(.easeInOut(duration: 0.25)) { action() }
        } else {
            action()
        }
    }

    @ViewBuilder
    private func emptyStateView() -> some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.orange.opacity(0.13))
                    .frame(width: 88, height: 88)
                Image(systemName: "calendar.badge.plus")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(.orange)
                    .symbolRenderingMode(.hierarchical)
            }
            .padding(.top, 8)

            Text(L10n.Schedule.emptyFamilyReadySubtitle.localized)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func taskDisplayDate(_ task: FamilyTask) -> Date {
        task.dueDate ?? task.originalDueDate ?? task.createdAt
    }
}

// MARK: - Day week strip (3-page window)

/// 日视图顶部周条：仅挂载上一周 / 当前周 / 下一周，侧滑后重定中心页。
private struct TaskModeDayWeekStripPager: View, Equatable {
    @Binding var weekEpochStart: Date
    @Binding var weekOffset: Int
    @Binding var pagerSlot: Int

    let selectedDay: Date
    let scheduledTasks: [FamilyTask]
    let displayCalendar: Calendar
    let locale: Locale
    let onSelectDay: (Date) -> Void

    static func == (lhs: TaskModeDayWeekStripPager, rhs: TaskModeDayWeekStripPager) -> Bool {
        lhs.weekEpochStart == rhs.weekEpochStart
            && lhs.weekOffset == rhs.weekOffset
            && lhs.pagerSlot == rhs.pagerSlot
            && lhs.selectedDay == rhs.selectedDay
            && lhs.scheduledTasks.map(\.id) == rhs.scheduledTasks.map(\.id)
            && lhs.locale.identifier == rhs.locale.identifier
    }

    var body: some View {
        let taskCounts = taskCountsByDay()
        ScheduleWeekDayStripChrome {
            TabView(selection: $pagerSlot) {
                weekStrip(for: weekOffset - 1, taskCounts: taskCounts)
                    .tag(0)
                weekStrip(for: weekOffset, taskCounts: taskCounts)
                    .tag(ScheduleWeekCalendar.pagerCenterSlot)
                weekStrip(for: weekOffset + 1, taskCounts: taskCounts)
                    .tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    private func weekStrip(for offset: Int, taskCounts: [Date: Int]) -> some View {
        let days = ScheduleWeekCalendar.daysInWeek(
            weekOffset: offset,
            epochStart: weekEpochStart,
            calendar: displayCalendar
        )
        return HStack(spacing: 0) {
            ForEach(days, id: \.self) { loopDate in
                let loopDay = displayCalendar.startOfDay(for: loopDate)
                ScheduleWeekDayStripCell(
                    date: loopDate,
                    isSelected: loopDay == selectedDay,
                    taskCount: taskCounts[loopDay, default: 0],
                    locale: locale,
                    calendar: displayCalendar
                ) {
                    onSelectDay(loopDay)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// 仅扫描可见三周范围内的任务，单次遍历生成日计数。
    private func taskCountsByDay() -> [Date: Int] {
        let offsets = [weekOffset - 1, weekOffset, weekOffset + 1]
        var minDay: Date?
        var maxDay: Date?
        for offset in offsets {
            let days = ScheduleWeekCalendar.daysInWeek(
                weekOffset: offset,
                epochStart: weekEpochStart,
                calendar: displayCalendar
            )
            guard let first = days.first, let last = days.last else { continue }
            let start = displayCalendar.startOfDay(for: first)
            let end = displayCalendar.startOfDay(for: last)
            if let currentMin = minDay {
                if start < currentMin { minDay = start }
            } else {
                minDay = start
            }
            if let currentMax = maxDay {
                if end > currentMax { maxDay = end }
            } else {
                maxDay = end
            }
        }
        guard let minDay, let maxDay else { return [:] }

        var result: [Date: Int] = [:]
        for task in scheduledTasks {
            let day = task.scheduleDisplayDay(displayCalendar: displayCalendar)
            guard day >= minDay, day <= maxDay else { continue }
            result[day, default: 0] += 1
        }
        return result
    }
}

private enum TaskEmergencyDialURLs {
    static func sanitizedPhone(_ raw: String) -> String {
        raw.filter { character in
            character.isWhitespace == false && character.isNewline == false
        }
    }

    static func telURL(phone raw: String) -> URL? {
        let s = sanitizedPhone(raw)
        guard s.isEmpty == false else { return nil }
        if let url = URL(string: "tel://\(s)") {
            return url
        }
        let encoded = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
        return URL(string: "tel://\(encoded)")
    }

    static func faceTimeURL(phone raw: String) -> URL? {
        let s = sanitizedPhone(raw)
        guard s.isEmpty == false else { return nil }
        if let url = URL(string: "facetime://\(s)") {
            return url
        }
        let encoded = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
        return URL(string: "facetime://\(encoded)")
    }
}


#Preview("Day mode") {
    TaskModeDayView(
        selectedDate: .constant(Date()),
        viewModel: AppViewModels.makeScheduleViewModel(),
        onTaskSelect: { _ in }
    )
}

/// 日程 Tab 首次拉取任务完成前的全屏占位，避免周条/空态引导与真实数据来回闪烁。
struct ScheduleInitialLoadingView: View {
    let locale: Locale

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView(AppLocalized.string(L10n.Schedule.loadingTasks, locale: locale))
                .progressViewStyle(.circular)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .schedulePageBackground()
    }
}
