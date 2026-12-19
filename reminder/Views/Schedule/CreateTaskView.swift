import SwiftUI
import PhotosUI
import UIKit

#if canImport(Supabase)
import Supabase
#endif

// MARK: - 表单卡片样式（供隔离子视图复用）

private struct CreateTaskFormCardStyle: ViewModifier {
    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            // 相对页面 `systemGroupedBackground` 抬升一层，深色模式下也能和底部分开。
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            }
            .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 3)
    }
}

private extension View {
    func createTaskFormCardStyled() -> some View {
        modifier(CreateTaskFormCardStyle())
    }
}

private enum CreateTaskFocusField: Hashable {
    case title
    case note
    case financeDetailNote
    case cost
    case emergency
    case locationSearch
}

private enum CreateTaskTimeFormLayout {
    /// 左侧标签列宽：容纳英文 "Execution time" 单行显示。
    static let labelColumnWidth: CGFloat = 116
}

/// chip / 可选字段编辑 Sheet 打开时的可回滚快照（未点保存关闭时恢复）。
private struct OptionalFieldEditBaseline {
    let selectedRecurrence: TaskRecurrenceRule
    let recurrenceInterval: Int
    let recurrenceEndDate: Date
    let showEndDate: Bool
    let locationName: String
    let note: String
    let selectedAssigneeIds: Set<UUID>
    let selectedTargetProfileIds: Set<UUID>
    let formPriority: TaskPriority
    let costInput: String
    let emergencyPhone: String
    let selectedItems: [PhotosPickerItem]
    let selectedImages: [UIImage]
    let selectedAttachmentJPEGData: [Data]
    let existingAttachments: [TaskAttachment]
    let attachmentsToDelete: [TaskAttachment]
}

/// 「时间设置 + 重复设置」与标题输入解耦：仅在令牌字段变化时重绘，减轻 TextEditor 输入时的卡顿。
private struct CreateTaskTimeRecurrenceBlock: View, Equatable {
    @Environment(\.locale) private var locale

    let dueDateToken: Date
    let isAllDayToken: Bool
    let durationPickerToken: Date
    let selectedRecurrenceToken: TaskRecurrenceRule
    let recurrenceIntervalToken: Int
    let recurrenceEndDateToken: Date
    let showEndDateToken: Bool

    @Binding var dueDate: Date
    @Binding var isAllDay: Bool
    @Binding var durationPickerDate: Date
    @Binding var selectedRecurrence: TaskRecurrenceRule
    @Binding var recurrenceInterval: Int
    @Binding var recurrenceEndDate: Date
    @Binding var showEndDate: Bool

    let onRecurrenceChanged: (TaskRecurrenceRule) -> Void

    static func == (lhs: CreateTaskTimeRecurrenceBlock, rhs: CreateTaskTimeRecurrenceBlock) -> Bool {
        lhs.dueDateToken == rhs.dueDateToken
            && lhs.isAllDayToken == rhs.isAllDayToken
            && lhs.durationPickerToken == rhs.durationPickerToken
            && lhs.selectedRecurrenceToken == rhs.selectedRecurrenceToken
            && lhs.recurrenceIntervalToken == rhs.recurrenceIntervalToken
            && lhs.recurrenceEndDateToken == rhs.recurrenceEndDateToken
            && lhs.showEndDateToken == rhs.showEndDateToken
    }

    var body: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.Common.timeSetting.localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Toggle(L10n.Common.allDay.localized, isOn: $isAllDay)

                if isAllDay {
                    executionDateRow
                    taskDurationRow
                } else {
                    executionTimeRow
                    taskDurationRow
                }
            }
            .createTaskFormCardStyled()

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 12) {
                    Text(L10n.Common.repeatLabel.localized)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(TaskRecurrenceRule.allCases) { rule in
                            Button {
                                selectedRecurrence = rule
                            } label: {
                                Text(rule.titleKey)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(selectedRecurrence.titleKey)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .accessibilityLabel(L10n.Common.repeat2)
                }

                if selectedRecurrence == .custom {
                    Stepper(value: $recurrenceInterval, in: 2 ... 365) {
                        Text(L10n.Common.everyLldDays.formatted(locale: locale, recurrenceInterval))
                    }
                }

                if selectedRecurrence != .none {
                    Toggle(L10n.Common.specifyEndDate.localized, isOn: $showEndDate)
                    if showEndDate {
                        DatePicker(L10n.Common.end.localized, selection: $recurrenceEndDate, displayedComponents: .date)
                            .datePickerStyle(.compact)
                    }
                }
            }
            .createTaskFormCardStyled()
            .onChange(of: selectedRecurrence) { _, newValue in
                onRecurrenceChanged(newValue)
            }
        }
    }

    private func timeSettingLabel(
        _ title: LocalizedStringResource,
        systemImage: String
    ) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
            .frame(width: CreateTaskTimeFormLayout.labelColumnWidth, alignment: .leading)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .layoutPriority(1)
    }

    private var executionDateRow: some View {
        HStack(alignment: .center, spacing: 12) {
            timeSettingLabel(L10n.Common.date.localized, systemImage: "calendar")

            Spacer(minLength: 8)

            DatePicker(
                "",
                selection: $dueDate,
                displayedComponents: [.date]
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            .accessibilityLabel(L10n.Common.date)
        }
    }

    private var executionTimeRow: some View {
        HStack(alignment: .center, spacing: 12) {
            timeSettingLabel(L10n.Common.executionTime.localized, systemImage: "calendar")

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                DatePicker(
                    "",
                    selection: datePickerDueDateBinding,
                    displayedComponents: [.date]
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .accessibilityLabel(L10n.Common.date)

                DatePicker(
                    "",
                    selection: $dueDate,
                    displayedComponents: [.hourAndMinute]
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .environment(\.locale, ScheduleTimeFormatting.twentyFourHourLocale(basedOn: locale))
                .accessibilityLabel(L10n.Common.executionTime)
            }
            .layoutPriority(0)
        }
    }

    /// 仅改日期时：把执行时间重置为当天 08:00；仅改时刻时不触发。
    private var datePickerDueDateBinding: Binding<Date> {
        Binding(
            get: { dueDate },
            set: { newValue in
                let calendar = Calendar.current
                guard calendar.isDate(newValue, inSameDayAs: dueDate) == false else {
                    dueDate = newValue
                    return
                }
                var parts = calendar.dateComponents([.year, .month, .day], from: newValue)
                parts.hour = 8
                parts.minute = 0
                parts.second = 0
                dueDate = calendar.date(from: parts) ?? newValue
            }
        )
    }

    private var taskDurationRow: some View {
        HStack(alignment: .center, spacing: 12) {
            timeSettingLabel(L10n.Schedule.duration.localized, systemImage: "hourglass")

            Spacer(minLength: 8)

            CreateTaskFormDateTimePicker(
                selection: $durationPickerDate,
                mode: .duration,
                locale: locale,
                accent: .accentColor
            )
            .accessibilityLabel(L10n.Schedule.duration)
            .layoutPriority(0)
        }
    }
}

extension Notification.Name {
    static let scheduleTasksDidChange = Notification.Name("scheduleTasksDidChange")
    /// `object`：`UUID`（`households.id`）。群组页保存成员/档案后发出，日程列表应刷新 roster 缓存。
    static let scheduleHouseholdRosterDidChange = Notification.Name("scheduleHouseholdRosterDidChange")
    static let householdDidDisband = Notification.Name("householdDidDisband")
    /// 任务附件增删：`userInfo["taskIdStrings"]` 为 `[String]`，`userInfo["removed"]` 为 `Bool`（默认 false=新增）。
    static let taskAttachmentsDidChange = Notification.Name("taskAttachmentsDidChange")
}

enum TaskAttachmentChangeNotifier {
    static func postAdded(taskIds: [UUID]) {
        post(taskIds: taskIds, removed: false)
    }

    static func postRemoved(taskIds: [UUID]) {
        post(taskIds: taskIds, removed: true)
    }

    private static func post(taskIds: [UUID], removed: Bool) {
        let unique = Array(Set(taskIds))
        guard unique.isEmpty == false else { return }
        NotificationCenter.default.post(
            name: .taskAttachmentsDidChange,
            object: nil,
            userInfo: [
                "taskIdStrings": unique.map(\.uuidString),
                "removed": removed,
            ]
        )
    }
}

private enum RecurringTaskScope {
    case singleOnly
    case thisAndFuture
}

/// 单次编辑后脱离重复链：清空 `parent_task_id` / `group_id`。
private struct TaskClearSeriesLinksPatch: Encodable {
    enum CodingKeys: String, CodingKey {
        case parentTaskId = "parent_task_id"
        case groupId = "group_id"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeNil(forKey: .parentTaskId)
        try c.encodeNil(forKey: .groupId)
    }
}

/// 创建/编辑表单呈现方式：独立 sheet 或嵌在详情页内。
enum CreateTaskEmbedMode {
    case standalone
    case embeddedInParent
}

/// 附件上传快照：仅保留已编码 JPEG，与表单 `@State` 解耦，防止清空选区后后台 Task 读空。
private struct PendingAttachmentUploadSnapshot: Sendable {
    let jpegData: [Data]

    var isEmpty: Bool { jpegData.isEmpty }
}

struct CreateTaskView: View {
    @State private var showingVoiceTaskDraft = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @EnvironmentObject private var appRouter: AppRouter
    @EnvironmentObject private var appBootstrap: AppBootstrap

    @FocusState private var focusedField: CreateTaskFocusField?

    @State private var title = ""
    @State private var dueDate = CreateTaskView.getDefaultTaskTime()
    @State private var durationPickerDate = CreateTaskView.makeDurationPickerDate(minutes: FamilyTask.defaultDurationMinutes)
    @State private var isAllDay = false
    @State private var flexibleDeadlineDate = EditTaskViewModel.defaultFlexibleDeadlineDate()
    @State private var hasFlexibleDeadline = true
    @State private var selectedRecurrence: TaskRecurrenceRule = .none
    /// 「每隔几天」步进值（仅 `custom` 使用，范围 2…365）。
    @State private var recurrenceInterval: Int = 2
    @State private var recurrenceEndDate: Date = Date()
    @State private var showEndDate: Bool = false
    @State private var reminderOption: TaskReminderOption = .minutesBefore15

    @State private var selectedAssigneeIds: Set<UUID> = []
    /// `family_profiles.id`：「为了谁」；空表示未限定具体档案（全家）。
    @State private var selectedTargetProfileIds: Set<UUID> = []
    @State private var assignees: [AssigneeOption] = []
    @State private var forWhomProfileOptions: [AssigneeOption] = []
    @State private var note = ""
    @State private var financeDetailNote = ""
    @State private var costInput = ""
    @State private var selectedBackgroundHex: String?
    @State private var emergencyPhone = ""
    @State private var isShowingMoreOptions = false
    @State private var saveAsMemo = false
    @State private var insertedSections: Set<CreateTaskOptionalSection> = []
    /// 底部 chip / 摘要行打开的字段编辑 Sheet。
    @State private var chipEditorSection: CreateTaskOptionalSection?
    /// 打开可选字段 Sheet 时的基线；未点保存关闭时回滚。
    @State private var optionalFieldEditBaseline: OptionalFieldEditBaseline?
    @State private var didConfirmOptionalFieldSheet = false
    @State private var isShowingWriteTargetPicker = false
    @State private var isShowingAssigneePicker = false
    @State private var isShowingColorPicker = false
    @State private var formPriority: TaskPriority = .normal
    @State private var locationName = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var pendingRecurringUpdateTask: FamilyTask?
    @State private var isShowingRecurringUpdateScopeDialog = false
    @State private var pendingConflictTask: FamilyTask?
    @State private var isShowingRemoteConflictAlert = false
    /// 编辑页底部「接受 / 完成」用的本地状态（避免依赖不可变的 `editingTask`）。
    @State private var actionTaskStatus: TaskStatus
    @State private var isUpdatingActionStatus = false
    @State private var isDeletingTask = false
    @State private var isShowingDeleteAlert = false

    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var selectedImages: [UIImage] = []
    @State private var selectedAttachmentJPEGData: [Data] = []
    @State private var existingAttachments: [TaskAttachment] = []
    @State private var attachmentsToDelete: [TaskAttachment] = []
    @State private var isPresentingPhotoLibrary = false
    @State private var isPresentingCamera = false
    @State private var attachmentPreviewPresentation: AttachmentPreviewPresentation?

    private let editingTask: FamilyTask?
    private let formMode: EditTaskViewModel.TaskMode
    private let familyProfiles: [FamilyProfile]
    /// 编辑态无权限时为 `false`：表单只读、隐藏保存。
    private let allowsEditing: Bool
    private let embedMode: CreateTaskEmbedMode
    private let initialTitle: String?
    private let initialNote: String?
    private let initialLocationName: String?
    private let initialDueDate: Date?
    private let initialEndDatetime: Date?
    private let initialIsAllDay: Bool?
    private let initialDurationMinutes: Int?
    private let initialCostDisplay: String?
    private let initialAssigneeMembershipIds: Set<UUID>?
    private let initialTargetProfileIds: Set<UUID>?
    private let initialPriorityUrgent: Bool?
    private let initialAttachmentImages: [UIImage]
    private let initialAttachmentJPEGData: [Data]
    private let defaultDueDate: Date?
    private let defaultAllDayForNewTask: Bool
    private let onSaveSuccess: ((Date) -> Void)?
    private let onUpdateSuccess: ((FamilyTask) -> Void)?
    /// 保存成功后同步本地通知（由外层注入 `ScheduleViewModel.syncAlarms`）。须为同步闭包，避免再经 `async` 传递 `FamilyTask`。
    private let onAlarmSync: ((FamilyTask) -> Void)?
    /// 嵌在详情页编辑时点取消回调（不 dismiss 外层详情 sheet）。
    private let onCancelEdit: (() -> Void)?
    /// 由详情页导航栏勾选触发保存；仅 `embeddedInParent` 使用。
    @Binding private var embeddedSaveTrigger: Int

    private var isEmbeddedInParent: Bool {
        embedMode == .embeddedInParent
    }

    private var isFlexibleMode: Bool {
        if editingTask != nil {
            return formMode == .flexible
        }
        if formMode == .flexible {
            return true
        }
        return saveAsMemo
    }

    private var showsMemoToggle: Bool {
        editingTask == nil && formMode == .scheduled
    }

    private var titleFieldPlaceholder: String {
        AppLocalized.string(
            isFlexibleMode ? L10n.Common.newToDo : L10n.Schedule.newEvent,
            locale: locale
        )
    }

    init(
        editingTask: FamilyTask? = nil,
        formMode: EditTaskViewModel.TaskMode = .scheduled,
        familyProfiles: [FamilyProfile] = [],
        allowsEditing: Bool = true,
        embedMode: CreateTaskEmbedMode = .standalone,
        initialTitle: String? = nil,
        initialNote: String? = nil,
        initialLocationName: String? = nil,
        initialDueDate: Date? = nil,
        initialEndDatetime: Date? = nil,
        initialIsAllDay: Bool? = nil,
        initialDurationMinutes: Int? = nil,
        initialCostDisplay: String? = nil,
        initialAssigneeMembershipIds: Set<UUID>? = nil,
        initialTargetProfileIds: Set<UUID>? = nil,
        initialPriorityUrgent: Bool? = nil,
        initialAttachmentImages: [UIImage] = [],
        initialAttachmentJPEGData: [Data] = [],
        defaultDueDate: Date? = nil,
        defaultAllDayForNewTask: Bool = false,
        onSaveSuccess: ((Date) -> Void)? = nil,
        onUpdateSuccess: ((FamilyTask) -> Void)? = nil,
        onAlarmSync: ((FamilyTask) -> Void)? = nil,
        onCancelEdit: (() -> Void)? = nil,
        embeddedSaveTrigger: Binding<Int> = .constant(0)
    ) {
        self.editingTask = editingTask
        self.formMode = editingTask.map { EditTaskViewModel.mode(forEditing: $0) } ?? formMode
        self.familyProfiles = familyProfiles
        self.allowsEditing = allowsEditing
        self.embedMode = embedMode
        self.initialTitle = initialTitle
        self.initialNote = initialNote
        self.initialLocationName = initialLocationName
        self.initialDueDate = initialDueDate
        self.initialEndDatetime = initialEndDatetime
        self.initialIsAllDay = initialIsAllDay
        self.initialDurationMinutes = initialDurationMinutes
        self.initialCostDisplay = initialCostDisplay
        self.initialAssigneeMembershipIds = initialAssigneeMembershipIds
        self.initialTargetProfileIds = initialTargetProfileIds
        self.initialPriorityUrgent = initialPriorityUrgent
        self.initialAttachmentImages = initialAttachmentImages
        self.initialAttachmentJPEGData = initialAttachmentJPEGData
        self.defaultDueDate = defaultDueDate
        self.defaultAllDayForNewTask = defaultAllDayForNewTask
        self.onSaveSuccess = onSaveSuccess
        self.onUpdateSuccess = onUpdateSuccess
        self.onAlarmSync = onAlarmSync
        self.onCancelEdit = onCancelEdit
        self._embeddedSaveTrigger = embeddedSaveTrigger
        self._actionTaskStatus = State(initialValue: editingTask?.status ?? .new)

        if let task = editingTask {
            let resolvedTitle: String
            if task.hasTargetProfileReference,
               BirthdayTaskDisplay.isBirthdaySyncTask(task) || task.title.contains("%@") {
                resolvedTitle = TaskDisplayResolver.resolvedTitle(
                    for: task,
                    profiles: familyProfiles,
                    locale: AppSettingsManager.shared.appLocale
                )
            } else {
                resolvedTitle = task.title
            }
            _title = State(initialValue: resolvedTitle)
            let initialDue = task.dueDate ?? task.originalDueDate ?? Date()
            _dueDate = State(initialValue: initialDue)
            _durationPickerDate = State(
                initialValue: Self.makeDurationPickerDate(minutes: max(1, task.durationMinutes))
            )
            _isAllDay = State(initialValue: task.isAllDay)
            _flexibleDeadlineDate = State(
                initialValue: task.endDatetime
                    ?? EditTaskViewModel.defaultFlexibleDeadlineDate()
            )
            _hasFlexibleDeadline = State(initialValue: task.endDatetime != nil)
            let inferred = TaskRecurrenceRule.inferred(from: task.recurrenceRule, recurrenceInterval: task.recurrenceInterval)
            _selectedRecurrence = State(initialValue: inferred)
            let customFromTask = max(2, min(365, task.recurrenceInterval ?? 2))
            _recurrenceInterval = State(initialValue: inferred == .custom ? customFromTask : 2)
            let defaultEndIfNeeded = Calendar.current.date(byAdding: .month, value: 6, to: initialDue) ?? initialDue
            _recurrenceEndDate = State(initialValue: task.recurrenceEndDate ?? defaultEndIfNeeded)
            _showEndDate = State(initialValue: task.recurrenceEndDate != nil)
            _reminderOption = State(initialValue: TaskReminderOption(offsets: task.reminderOffsets))
            if task.involvesWholeHousehold {
                _selectedAssigneeIds = State(initialValue: [])
            } else {
                _selectedAssigneeIds = State(initialValue: Set(task.involvedMemberIds ?? []))
            }
            if let profileIds = task.targetProfileIds, profileIds.isEmpty == false {
                _selectedTargetProfileIds = State(initialValue: Set(profileIds))
            } else {
                _selectedTargetProfileIds = State(initialValue: [])
            }
            _note = State(initialValue: task.description ?? "")
            _financeDetailNote = State(initialValue: "")
            _costInput = State(initialValue: Self.displayCost(fromMinorUnits: task.estimatedCost))
            _selectedBackgroundHex = State(initialValue: Self.normalizedStoredHex(task.backgroundColor))
            _emergencyPhone = State(initialValue: task.emergencyPhone ?? "")
            _formPriority = State(initialValue: Self.priorityForForm(task.priority))
            _locationName = State(initialValue: task.locationData?.name ?? "")
        } else {
            _title = State(initialValue: initialTitle ?? "")
            let resolvedDue: Date
            if let initialDueDate {
                resolvedDue = initialDueDate
            } else {
                resolvedDue = Self.initialDueDateForNewTask(
                    calendarDay: defaultDueDate,
                    allDay: defaultAllDayForNewTask
                )
            }
            _dueDate = State(initialValue: resolvedDue)
            let resolvedDurationMinutes = Self.resolvedInitialDurationMinutes(
                dueDate: initialDueDate,
                endDatetime: initialEndDatetime,
                durationMinutes: initialDurationMinutes
            )
            _durationPickerDate = State(
                initialValue: Self.makeDurationPickerDate(minutes: resolvedDurationMinutes)
            )
            _isAllDay = State(initialValue: initialIsAllDay ?? defaultAllDayForNewTask)
            _flexibleDeadlineDate = State(
                initialValue: initialEndDatetime ?? EditTaskViewModel.defaultFlexibleDeadlineDate()
            )
            _hasFlexibleDeadline = State(initialValue: initialTitle == nil || initialEndDatetime != nil)
            _selectedRecurrence = State(initialValue: .none)
            _recurrenceInterval = State(initialValue: 2)
            _recurrenceEndDate = State(initialValue: Calendar.current.date(byAdding: .month, value: 6, to: resolvedDue) ?? resolvedDue)
            _showEndDate = State(initialValue: false)
            _reminderOption = State(initialValue: .minutesBefore15)
            _selectedAssigneeIds = State(initialValue: initialAssigneeMembershipIds ?? [])
            _selectedTargetProfileIds = State(initialValue: initialTargetProfileIds ?? [])
            _note = State(initialValue: initialNote ?? "")
            _financeDetailNote = State(initialValue: "")
            _costInput = State(initialValue: initialCostDisplay ?? "")
            _selectedBackgroundHex = State(initialValue: nil)
            _emergencyPhone = State(initialValue: "")
            _formPriority = State(initialValue: initialPriorityUrgent == true ? .urgent : .normal)
            _locationName = State(initialValue: initialLocationName ?? "")
            _selectedImages = State(initialValue: initialAttachmentImages)
            _selectedAttachmentJPEGData = State(initialValue: initialAttachmentJPEGData)
        }
    }

    private var activeRecurrenceRuleString: String? {
        selectedRecurrence.recurrenceRuleString(customDayInterval: recurrenceInterval)
    }

    private func applyDefaultRecurrenceEndDate(for rule: TaskRecurrenceRule) {
        let cal = Calendar.current
        let anchor = isFlexibleMode ? flexibleDeadlineDate : dueDate
        if rule == .none {
            showEndDate = false
            return
        }
        showEndDate = true
        if rule == .yearly {
            recurrenceEndDate = cal.date(byAdding: .year, value: 6, to: anchor) ?? anchor
        } else {
            recurrenceEndDate = cal.date(byAdding: .month, value: 6, to: anchor) ?? anchor
        }
    }

    private var taskTimeSettingsSection: some View {
        Group {
            if isFlexibleMode {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.Common.completeBefore.localized)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    flexibleDueByDateRow
                }
                .createTaskFormCardStyled()
            } else {
                EquatableView(
                    content: CreateTaskTimeRecurrenceBlock(
                        dueDateToken: dueDate,
                        isAllDayToken: isAllDay,
                        durationPickerToken: durationPickerDate,
                        selectedRecurrenceToken: selectedRecurrence,
                        recurrenceIntervalToken: recurrenceInterval,
                        recurrenceEndDateToken: recurrenceEndDate,
                        showEndDateToken: showEndDate,
                        dueDate: $dueDate,
                        isAllDay: $isAllDay,
                        durationPickerDate: $durationPickerDate,
                        selectedRecurrence: $selectedRecurrence,
                        recurrenceInterval: $recurrenceInterval,
                        recurrenceEndDate: $recurrenceEndDate,
                        showEndDate: $showEndDate,
                        onRecurrenceChanged: { rule in
                            applyDefaultRecurrenceEndDate(for: rule)
                        }
                    )
                )
            }
        }
    }

    private var flexibleDueByDateRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Label(L10n.Common.dueBy.localized, systemImage: "flag")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
                .frame(width: CreateTaskTimeFormLayout.labelColumnWidth, alignment: .leading)

            Spacer(minLength: 8)

            flexibleDeadlineTrailingControls
        }
    }

    private var formHouseholdId: UUID? {
        editingTask?.householdId ?? appRouter.selectedHouseholdId
    }

    private var formHouseholdNavigationTitle: String {
        if let id = formHouseholdId,
           let name = appRouter.selectableHouseholds.first(where: { $0.id == id })?.name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty == false {
                return trimmed
            }
        }
        return AppLocalized.string(L10n.Family.unnamedGroup, locale: locale)
    }

    private var formAccentTint: Color {
        AppTheme.ColorToken.accent
    }

    /// 创建/编辑弹窗导航与 chip 子弹窗 chrome（X / 保存）统一主题色。
    private var formChromeTint: Color {
        isEmbeddedInParent ? formIconAccent : formAccentTint
    }

    @ViewBuilder
    private var formErrorBanner: some View {
        if let errorMessage {
            Text(errorMessage)
                .font(AppTheme.FontToken.caption)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
        }
    }

    @ViewBuilder
    private var createTaskChipTrayInset: some View {
        if availableChipSections.isEmpty {
            EmptyView()
        } else {
            LedgerTagCapsuleFlow(spacing: 8) {
                Image(systemName: "plus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(formIconAccent)
                    .frame(width: 28, height: 28)

                ForEach(availableChipSections) { section in
                    Button {
                        presentOptionalFieldEditor(section)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: section.systemImage)
                                .font(.caption2.weight(.semibold))
                            Text(section.title(locale: locale))
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            }
        }
    }

    private var availableChipSections: [CreateTaskOptionalSection] {
        CreateTaskOptionalSection.chipCases.filter { insertedSections.contains($0) == false }
    }

    private var formIconAccent: Color {
        formHouseholdId.map { HouseholdColorStore.color(for: $0) } ?? formAccentTint
    }

    @ViewBuilder
    private var formScrollContent: some View {
        VStack(spacing: 14) {
            formErrorBanner
            titleInputCard
            primarySettingsGroup
            if isFlexibleMode {
                flexibleDeadlineGroup
            }
            if allowsEditing {
                createTaskChipTrayInset
            }
            if let editingTask {
                lastEditedFooter(for: editingTask)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .padding(.bottom, showsEditFormLifecycleActions ? 12 : 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.footnote)
    }

    private var showsEditFormLifecycleActions: Bool {
        guard let editingTask, editingTask.source.isReadOnly == false else { return false }
        // 接受/完成：UPDATE RLS 允许执行人；删除：仅 creator/admin（与 `allowsEditing` / DELETE RLS 对齐）。
        return editFormPrimaryStatusAction(for: editingTask) != nil || allowsEditing
    }

    @ViewBuilder
    private var editFormLifecycleActionsInset: some View {
        if showsEditFormLifecycleActions, let editingTask {
            editFormLifecycleActions(for: editingTask)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func editFormLifecycleActions(for task: FamilyTask) -> some View {
        HStack(spacing: 10) {
            if let primary = editFormPrimaryStatusAction(for: task) {
                Button {
                    Task { await performEditFormStatusUpdate(to: primary.targetStatus) }
                } label: {
                    Text(primary.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(primary.tint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isSaving || isUpdatingActionStatus || isDeletingTask)
            }

            if allowsEditing {
                Button(role: .destructive) {
                    TaskDeleteLogger.step(
                        .tapDelete,
                        source: .editForm,
                        taskId: task.id,
                        householdId: task.householdId,
                        membershipId: appRouter.selectedMembershipId,
                        isCreator: appRouter.selectedMembershipId == task.creatorId,
                        allowsEditing: allowsEditing,
                        detail: "status=\(task.status.rawValue) type=\(task.taskType ?? "nil")"
                    )
                    isShowingDeleteAlert = true
                    TaskDeleteLogger.step(
                        .confirmPresented,
                        source: .editForm,
                        taskId: task.id,
                        householdId: task.householdId,
                        detail: "series=\(task.seriesGrouping != nil)"
                    )
                } label: {
                    Text(L10n.Schedule.deleteTask.localized)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isSaving || isUpdatingActionStatus || isDeletingTask)
            }
        }
    }

    private struct EditFormPrimaryStatusAction {
        let title: LocalizedStringResource
        let tint: Color
        let targetStatus: TaskStatus
        let leavesFormAfterSuccess: Bool
    }

    private func editFormPrimaryStatusAction(for _: FamilyTask) -> EditFormPrimaryStatusAction? {
        // 日程与待办编辑页同一套：新建→接受；已接受/进行中→完成。
        switch actionTaskStatus {
        case .new:
            return EditFormPrimaryStatusAction(
                title: L10n.Schedule.acceptTask.localized,
                tint: .orange,
                targetStatus: .accepted,
                leavesFormAfterSuccess: false
            )
        case .accepted:
            return EditFormPrimaryStatusAction(
                title: L10n.Schedule.completeTheTask.localized,
                tint: .green,
                targetStatus: .completed,
                leavesFormAfterSuccess: true
            )
        case .inProgress:
            return EditFormPrimaryStatusAction(
                title: L10n.Common.markAsComplete.localized,
                tint: .green,
                targetStatus: .completed,
                leavesFormAfterSuccess: true
            )
        case .completed, .issue, .failed, .expired, .cancelled:
            return nil
        }
    }

    private func lastEditedFooter(for task: FamilyTask) -> some View {
        let editorId = task.updatedBy ?? task.creatorId
        let editorName = assignees.first(where: { $0.id == editorId })?.name
            ?? AppLocalized.string(L10n.Family.unknownMember, locale: locale)
        let editedAt = task.updatedAt.formatted(
            .dateTime
                .year()
                .month(.abbreviated)
                .day()
                .hour()
                .minute()
                .locale(locale)
        )
        return Text(
            L10n.Schedule.lastEditedByNameAtTime.formatted(
                locale: locale,
                editorName,
                editedAt
            )
        )
        .font(.caption)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            L10n.Schedule.lastEditedByNameAtTime.formatted(
                locale: locale,
                editorName,
                editedAt
            )
        )
    }

    private var titleInputCard: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 52, maxHeight: 120, alignment: .topLeading)
                .focused($focusedField, equals: .title)

            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(titleFieldPlaceholder)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Button {
                if PremiumLimits.canUseAIPhotoTaskCreation(hasPremium: appRouter.hasPremiumAccess) {
                    showingVoiceTaskDraft = true
                } else {
                    appRouter.presentPremiumUpgrade()
                }
            } label: {
                Image(systemName: "mic.fill").padding(10)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.Assistant.voiceInput.localized)
        }
        // 与详情 `titleCard` 同一套修饰顺序，避免切换时高度跳动。
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
    }

    private var primarySettingsGroup: some View {
        VStack(spacing: 0) {
            if editingTask != nil {
                orgFlatRow
                flatDivider
            }
            attachmentsSection

            if showsMemoToggle {
                flatDivider
                CreateTaskFlatRow(
                    systemImage: "pin.fill",
                    title: AppLocalized.string(L10n.Schedule.saveAsMemo, locale: locale),
                    iconColor: formIconAccent
                ) {
                    Toggle("", isOn: $saveAsMemo)
                        .labelsHidden()
                        .createTaskFormCompactControl()
                }
            }

            if isFlexibleMode == false {
                flatDivider
                CreateTaskFlatRow(
                    systemImage: "clock",
                    title: AppLocalized.string(L10n.Common.allDay, locale: locale),
                    iconColor: formIconAccent
                ) {
                    Toggle("", isOn: $isAllDay)
                        .labelsHidden()
                        .createTaskFormCompactControl()
                }
                flatDivider
                startEndFlatRows
            }

            flatDivider
            colorFlatRow
            flatDivider
            reminderFlatRow

            ForEach(CreateTaskOptionalSection.summaryCases) { section in
                if insertedSections.contains(section) {
                    flatDivider
                    optionalSectionSummaryRow(section)
                }
            }
        }
        .padding(.vertical, 6)
        .environment(\.controlSize, .mini)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
    }

    private var attachmentsSection: some View {
        VStack(spacing: 0) {
            attachmentsFlatRow
            if totalAttachmentCount > 0 {
                attachmentThumbnailStrip
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
    }

    private var attachmentsFlatRowLabel: some View {
        CreateTaskFlatRow(
            systemImage: "paperclip",
            title: AppLocalized.string(L10n.Common.attachments, locale: locale),
            iconColor: formIconAccent,
            showsChevron: true
        ) {
            Text(attachmentsSummaryText)
                .foregroundStyle(totalAttachmentCount == 0 ? .secondary : formIconAccent)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var attachmentsFlatRow: some View {
        if canAddMoreAttachments {
            Menu {
                attachmentPickerMenuContent
            } label: {
                attachmentsFlatRowLabel
            }
        } else {
            Button {
                dismissKeyboard()
                presentAttachmentLimitFeedback()
            } label: {
                attachmentsFlatRowLabel
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var attachmentPickerMenuContent: some View {
        Button {
            isPresentingPhotoLibrary = true
        } label: {
            Label(L10n.Common.photoLibrary.localized, systemImage: "photo.on.rectangle")
        }
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            Button {
                isPresentingCamera = true
            } label: {
                Label(L10n.Common.takePhoto.localized, systemImage: "camera")
            }
        }
    }

    private func presentAttachmentLimitFeedback() {
        if appRouter.hasPremiumAccess {
            errorMessage = L10n.Common.attachmentLimitReached.string(locale: locale)
        } else {
            appRouter.presentPremiumUpgrade()
        }
    }

    private var attachmentsSummaryText: String {
        if totalAttachmentCount == 0 {
            return AppLocalized.string(L10n.Common.addAttachment, locale: locale)
        }
        return "\(totalAttachmentCount)"
    }

    private var flexibleDeadlineGroup: some View {
        VStack(spacing: 0) {
            CreateTaskFlatRow(
                systemImage: "flag",
                title: AppLocalized.string(L10n.Common.dueBy, locale: locale),
                iconColor: formIconAccent
            ) {
                flexibleDeadlineTrailingControls
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var flexibleDeadlineTrailingControls: some View {
        HStack(spacing: 8) {
            if hasFlexibleDeadline {
                CreateTaskFormDateTimePicker(
                    selection: $flexibleDeadlineDate,
                    mode: .date,
                    locale: locale,
                    accent: formIconAccent
                )
                Button {
                    hasFlexibleDeadline = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.Common.noDueDate)
            } else {
                Button {
                    hasFlexibleDeadline = true
                    flexibleDeadlineDate = EditTaskViewModel.defaultFlexibleDeadlineDate()
                } label: {
                    Text(L10n.Common.noDueDate.localized)
                        .font(.footnote)
                        .foregroundStyle(formIconAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Color(.tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var flatDivider: some View {
        CreateTaskFlatDivider()
    }

    private var orgFlatRow: some View {
        Button {
            if editingTask == nil, appRouter.selectableHouseholds.count > 1 {
                isShowingWriteTargetPicker = true
            }
        } label: {
            CreateTaskFlatRow(
                systemImage: "calendar",
                title: formHouseholdNavigationTitle,
                iconColor: formIconAccent,
                showsChevron: editingTask == nil && appRouter.selectableHouseholds.count > 1
            ) {
                if let id = formHouseholdId {
                    HouseholdColorDot(householdId: id, size: 14)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(editingTask != nil || appRouter.selectableHouseholds.count <= 1)
    }

    @ViewBuilder
    private var startEndFlatRows: some View {
        CreateTaskFlatRow(
            systemImage: "calendar",
            title: AppLocalized.string(L10n.Schedule.starts, locale: locale),
            iconColor: formIconAccent
        ) {
            CreateTaskFormDateTimePicker(
                selection: isAllDay ? flatDatePickerDueDateBinding : $dueDate,
                mode: isAllDay ? .date : .dateAndTime,
                locale: locale,
                accent: formIconAccent
            )
        }
        flatDivider
        CreateTaskFlatRow(
            systemImage: "calendar",
            title: AppLocalized.string(L10n.Schedule.ends, locale: locale),
            iconColor: formIconAccent
        ) {
            if isAllDay {
                Text(L10n.Common.allDay.localized)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                CreateTaskFormDateTimePicker(
                    selection: endDateBinding,
                    mode: .dateAndTime,
                    locale: locale,
                    accent: formIconAccent
                )
            }
        }
        flatDivider
        CreateTaskFlatRow(
            systemImage: "hourglass",
            title: AppLocalized.string(L10n.Schedule.duration, locale: locale),
            iconColor: formIconAccent
        ) {
            CreateTaskFormDateTimePicker(
                selection: $durationPickerDate,
                mode: .duration,
                locale: locale,
                accent: formIconAccent
            )
            .disabled(isAllDay)
            .opacity(isAllDay ? 0.45 : 1)
        }
    }

    /// 结束时间 = 开始 + 时长；改结束时反推时长。
    private var endDateBinding: Binding<Date> {
        Binding(
            get: {
                let minutes = CreateTaskView.durationMinutes(from: durationPickerDate)
                return dueDate.addingTimeInterval(TimeInterval(minutes * 60))
            },
            set: { newEnd in
                let delta = max(1, Int(newEnd.timeIntervalSince(dueDate) / 60))
                durationPickerDate = CreateTaskView.makeDurationPickerDate(minutes: min(delta, 24 * 60))
            }
        )
    }

    private var flatDatePickerDueDateBinding: Binding<Date> {
        Binding(
            get: { dueDate },
            set: { newValue in
                let calendar = AppDisplayTimeZone.calendar()
                guard calendar.isDate(newValue, inSameDayAs: dueDate) == false else {
                    dueDate = newValue
                    return
                }
                var parts = calendar.dateComponents([.year, .month, .day], from: newValue)
                parts.hour = isAllDay ? 0 : 8
                parts.minute = 0
                parts.second = 0
                dueDate = calendar.date(from: parts) ?? newValue
            }
        )
    }

    private var colorFlatRow: some View {
        Button {
            dismissKeyboard()
            isShowingColorPicker = true
        } label: {
            CreateTaskFlatRow(
                systemImage: "tag.fill",
                title: AppLocalized.string(L10n.Schedule.taskColor, locale: locale),
                iconColor: formIconAccent,
                showsChevron: true
            ) {
                Circle()
                    .fill(Color.taskCardLeadingAccent(fromHex: selectedBackgroundHex))
                    .frame(width: 16, height: 16)
            }
        }
        .buttonStyle(.plain)
    }

    private var colorPickerSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 4),
                    spacing: 16
                ) {
                    colorSwatchButton(
                        color: Color(.tertiarySystemFill),
                        isSelected: selectedBackgroundHex == nil,
                        usesDarkCheckmark: true,
                        accessibilityTitle: AppLocalized.string(L10n.Common.none, locale: locale),
                        action: {
                            selectedBackgroundHex = nil
                            isShowingColorPicker = false
                        }
                    )

                    ForEach(CreateTaskColorPreset.allCases) { preset in
                        colorSwatchButton(
                            color: preset.color,
                            isSelected: selectedBackgroundHex == preset.rawValue,
                            usesDarkCheckmark: false,
                            accessibilityTitle: preset.accessibilityTitle,
                            action: {
                                selectedBackgroundHex = preset.rawValue
                                isShowingColorPicker = false
                            }
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(AppLocalized.string(L10n.Schedule.taskColor, locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        isShowingColorPicker = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
        }
        .environment(\.locale, locale)
        .tint(formAccentTint)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func colorSwatchButton(
        color: Color,
        isSelected: Bool,
        usesDarkCheckmark: Bool,
        accessibilityTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(color)
                    .frame(width: 44, height: 44)
                    .overlay {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.bold))
                        .foregroundStyle(usesDarkCheckmark ? Color.primary : Color.white)
                        .shadow(color: .black.opacity(usesDarkCheckmark ? 0 : 0.35), radius: 1, y: 0.5)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(accessibilityTitle))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var assigneePickerList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(assignees.filter(\.hasRegisteredAccount).enumerated()), id: \.element.id) { index, person in
                if index > 0 {
                    Divider()
                        .padding(.leading, 14)
                }
                Button {
                    toggleAssignee(person.id)
                } label: {
                    HStack {
                        Text(person.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedAssigneeIds.contains(person.id) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(formIconAccent)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if assignees.contains(where: \.hasRegisteredAccount) == false {
                Text(L10n.Common.everyone.localized)
                    .foregroundStyle(.secondary)
                    .padding(14)
            } else {
                Text(L10n.Common.everyone.localized)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private var assigneeSummaryAvatars: some View {
        let people = assignees.filter { selectedAssigneeIds.contains($0.id) }
        if people.isEmpty {
            Text(L10n.Common.everyone.localized)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: -5) {
                ForEach(Array(people.prefix(3))) { person in
                    Text(String(person.name.prefix(1)))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(formIconAccent, in: Circle())
                }
            }
        }
    }

    private var reminderFlatRow: some View {
        CreateTaskFlatRow(
            systemImage: "alarm.fill",
            title: AppLocalized.string(L10n.Schedule.remind, locale: locale),
            iconColor: formIconAccent
        ) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(TaskReminderOption.allCases) { option in
                        Button {
                            reminderOption = option
                        } label: {
                            Text(option.titleKey)
                        }
                    }
                } label: {
                    Text(reminderOption.titleKey)
                        .font(.footnote)
                        .foregroundStyle(formIconAccent)
                }

                if reminderOption != .none {
                    Button {
                        reminderOption = .none
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.Common.none)
                }
            }
        }
    }

    private func optionalSectionSummaryRow(_ section: CreateTaskOptionalSection) -> some View {
        Button {
            presentOptionalFieldEditor(section)
        } label: {
            CreateTaskFlatRow(
                systemImage: section.systemImage,
                title: AppLocalized.string(section.titleKey, locale: locale),
                iconColor: formIconAccent,
                showsChevron: true
            ) {
                if section == .assignee {
                    assigneeSummaryAvatars
                } else {
                    Text(optionalSectionSummaryText(section))
                        .foregroundStyle(optionalSectionSummaryIsPlaceholder(section) ? .secondary : formIconAccent)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func optionalSectionSummaryIsPlaceholder(_ section: CreateTaskOptionalSection) -> Bool {
        switch section {
        case .repeatRule:
            return selectedRecurrence == .none
        case .location:
            return locationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .note:
            return note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .files:
            return totalAttachmentCount == 0
        case .assignee:
            return selectedAssigneeIds.isEmpty
        case .forWhom:
            return selectedTargetProfileIds.isEmpty
        case .priority:
            return formPriority == .normal
        case .emergency:
            return emergencyPhone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .expenses:
            return costInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func optionalSectionSummaryText(_ section: CreateTaskOptionalSection) -> String {
        switch section {
        case .repeatRule:
            return String(localized: selectedRecurrence.titleKey)
        case .location:
            let trimmed = locationName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? AppLocalized.string(L10n.Location.searchOrAddALocation, locale: locale)
                : trimmed
        case .note:
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? AppLocalized.string(L10n.Common.addNote, locale: locale)
                : trimmed
        case .files:
            if totalAttachmentCount == 0 {
                return AppLocalized.string(L10n.Common.addAttachment, locale: locale)
            }
            return "\(totalAttachmentCount)"
        case .assignee:
            if selectedAssigneeIds.isEmpty {
                return AppLocalized.string(L10n.Common.everyone, locale: locale)
            }
            let names = assignees
                .filter { selectedAssigneeIds.contains($0.id) }
                .map(\.name)
            return names.isEmpty
                ? AppLocalized.string(L10n.Common.everyone, locale: locale)
                : names.joined(separator: ", ")
        case .forWhom:
            if selectedTargetProfileIds.isEmpty {
                return AppLocalized.string(L10n.Common.everyone, locale: locale)
            }
            let names = forWhomProfileOptions
                .filter { selectedTargetProfileIds.contains($0.id) }
                .map(\.name)
            return names.isEmpty
                ? AppLocalized.string(L10n.Common.everyone, locale: locale)
                : names.joined(separator: ", ")
        case .priority:
            return AppLocalized.string(
                formPriority == .urgent ? L10n.Common.urgent : L10n.Common.generally,
                locale: locale
            )
        case .emergency:
            let trimmed = emergencyPhone.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? AppLocalized.string(L10n.Common.enterNumberOrLink, locale: locale)
                : trimmed
        case .expenses:
            let trimmed = costInput.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "0" : "\(currencySymbol)\(trimmed)"
        }
    }

    @ViewBuilder
    private func optionalFieldSheetContent(_ section: CreateTaskOptionalSection) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            switch section {
            case .repeatRule:
                repeatFlatSection
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .location:
                TextField(
                    AppLocalized.string(L10n.Location.searchOrAddALocation, locale: locale),
                    text: $locationName,
                    axis: .vertical
                )
                .lineLimit(2...4)
                .focused($focusedField, equals: .locationSearch)
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .note:
                moreDetailNoteEditor
                    .padding(12)
                    .frame(minHeight: 180, alignment: .topLeading)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .files:
                taskAttachmentSection
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .assignee:
                assigneePickerList
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .forWhom:
                forWhomChipsRow
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .priority:
                Picker("", selection: $formPriority) {
                    Text(L10n.Common.urgent.localized).tag(TaskPriority.urgent)
                    Text(L10n.Common.generally.localized).tag(TaskPriority.normal)
                }
                .pickerStyle(.segmented)
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .emergency:
                TextField(
                    AppLocalized.string(L10n.Common.enterNumberOrLink, locale: locale),
                    text: $emergencyPhone
                )
                .keyboardType(.phonePad)
                .focused($focusedField, equals: .emergency)
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .expenses:
                HStack(spacing: 8) {
                    Text(currencySymbol)
                        .foregroundStyle(.secondary)
                    TextField("0", text: $costInput)
                        .keyboardType(.decimalPad)
                        .focused($focusedField, equals: .cost)
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func optionalFieldEditorSheet(for section: CreateTaskOptionalSection) -> some View {
        let chromeTint = formChromeTint
        return NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    optionalFieldSheetContent(section)
                }

                Button {
                    didConfirmOptionalFieldSheet = true
                    confirmOptionalFieldSheet(section)
                } label: {
                    Text(L10n.Common.save.localized)
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(chromeTint)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(section.title(locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 右上角 X：不保存关闭（回滚由 sheet onDismiss 处理）。
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        chipEditorSection = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(chromeTint)
                    }
                    .tint(chromeTint)
                    .accessibilityLabel(L10n.Common.close)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(AppLocalized.string(L10n.Common.finish, locale: locale)) {
                        dismissKeyboard()
                    }
                }
            }
        }
        .environment(\.locale, locale)
        .tint(chromeTint)
        .presentationDetents(optionalFieldSheetDetents(for: section))
        .presentationDragIndicator(.visible)
    }

    private func presentOptionalFieldEditor(_ section: CreateTaskOptionalSection) {
        dismissKeyboard()
        didConfirmOptionalFieldSheet = false
        optionalFieldEditBaseline = captureOptionalFieldEditBaseline()
        chipEditorSection = section
    }

    private func captureOptionalFieldEditBaseline() -> OptionalFieldEditBaseline {
        OptionalFieldEditBaseline(
            selectedRecurrence: selectedRecurrence,
            recurrenceInterval: recurrenceInterval,
            recurrenceEndDate: recurrenceEndDate,
            showEndDate: showEndDate,
            locationName: locationName,
            note: note,
            selectedAssigneeIds: selectedAssigneeIds,
            selectedTargetProfileIds: selectedTargetProfileIds,
            formPriority: formPriority,
            costInput: costInput,
            emergencyPhone: emergencyPhone,
            selectedItems: selectedItems,
            selectedImages: selectedImages,
            selectedAttachmentJPEGData: selectedAttachmentJPEGData,
            existingAttachments: existingAttachments,
            attachmentsToDelete: attachmentsToDelete
        )
    }

    private func restoreOptionalFieldEditBaselineIfNeeded() {
        guard didConfirmOptionalFieldSheet == false,
              let baseline = optionalFieldEditBaseline
        else {
            optionalFieldEditBaseline = nil
            didConfirmOptionalFieldSheet = false
            return
        }
        selectedRecurrence = baseline.selectedRecurrence
        recurrenceInterval = baseline.recurrenceInterval
        recurrenceEndDate = baseline.recurrenceEndDate
        showEndDate = baseline.showEndDate
        locationName = baseline.locationName
        note = baseline.note
        selectedAssigneeIds = baseline.selectedAssigneeIds
        selectedTargetProfileIds = baseline.selectedTargetProfileIds
        formPriority = baseline.formPriority
        costInput = baseline.costInput
        emergencyPhone = baseline.emergencyPhone
        selectedItems = baseline.selectedItems
        selectedImages = baseline.selectedImages
        selectedAttachmentJPEGData = baseline.selectedAttachmentJPEGData
        existingAttachments = baseline.existingAttachments
        attachmentsToDelete = baseline.attachmentsToDelete
        optionalFieldEditBaseline = nil
        didConfirmOptionalFieldSheet = false
    }

    private func optionalFieldSheetDetents(for section: CreateTaskOptionalSection) -> Set<PresentationDetent> {
        switch section {
        case .note, .files, .forWhom, .repeatRule, .assignee:
            return [.medium, .large]
        case .location, .priority, .emergency, .expenses:
            return [.medium]
        }
    }

    private func confirmOptionalFieldSheet(_ section: CreateTaskOptionalSection) {
        if section != .files {
            withAnimation(Animation.easeInOut(duration: 0.2)) {
                insertedSections = insertedSections.union([section])
            }
        }
        optionalFieldEditBaseline = nil
        chipEditorSection = nil
        dismissKeyboard()
    }

    private var repeatFlatSection: some View {
        VStack(spacing: 0) {
            CreateTaskFlatRow(
                systemImage: "repeat",
                title: AppLocalized.string(L10n.Common.repeatLabel, locale: locale),
                iconColor: formIconAccent
            ) {
                Menu {
                    ForEach(TaskRecurrenceRule.allCases) { rule in
                        Button {
                            selectedRecurrence = rule
                            applyDefaultRecurrenceEndDate(for: rule)
                        } label: {
                            Text(rule.titleKey)
                        }
                    }
                } label: {
                    Text(selectedRecurrence.titleKey)
                        .font(.callout)
                        .foregroundStyle(formIconAccent)
                }
            }

            if selectedRecurrence == .custom {
                flatDivider
                Stepper(value: $recurrenceInterval, in: 2 ... 365) {
                    Text(L10n.Common.everyLldDays.formatted(locale: locale, recurrenceInterval))
                        .padding(.leading, 58)
                }
                .padding(.trailing, 16)
                .padding(.vertical, 8)
            }

            if selectedRecurrence != .none {
                flatDivider
                CreateTaskFlatRow(
                    systemImage: "calendar.badge.clock",
                    title: AppLocalized.string(L10n.Common.specifyEndDate, locale: locale),
                    iconColor: formIconAccent
                ) {
                    Toggle("", isOn: $showEndDate)
                        .labelsHidden()
                }
                if showEndDate {
                    flatDivider
                    CreateTaskFlatRow(
                        systemImage: "calendar",
                        title: AppLocalized.string(L10n.Common.end, locale: locale),
                        iconColor: formIconAccent
                    ) {
                        DatePicker("", selection: $recurrenceEndDate, displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.compact)
                    }
                }
            }
        }
    }

    private var formNavigationContent: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            ScrollView(.vertical) {
                formScrollContent
                    .disabled(allowsEditing == false)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                editFormLifecycleActionsInset
            }

            if isSaving || isUpdatingActionStatus || isDeletingTask {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                ProgressView()
                    .scaleEffect(1.1)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .tint(formChromeTint)
        .taskVoiceDraftSheet(isPresented: $showingVoiceTaskDraft) { task, sourceText in
            if editingTask != nil, formMode == .scheduled, task.dueDate == nil {
                errorMessage = "未识别到明确时间，请手动补充日程时间后再保存。"
                return
            }
            if editingTask == nil { saveAsMemo = task.prefersFlexibleTask || task.dueDate == nil }
            title = task.title
            note = task.description ?? ""
            note += "\n识别原文：\n" + sourceText
            if let date = task.dueDate { dueDate = date }
            isAllDay = task.isAllDay
            durationPickerDate = Self.makeDurationPickerDate(minutes: Self.resolvedInitialDurationMinutes(
                dueDate: task.dueDate, endDatetime: task.endDatetime, durationMinutes: task.durationMinutes))
            costInput = task.costDisplayString ?? ""
            locationName = task.spatialKeywords ?? ""
            selectedAssigneeIds = []
            selectedTargetProfileIds = []
            if !task.participantHints.isEmpty {
                let match = AIParticipantHintMatcher.match(hints: task.participantHints,
                    profiles: familyProfiles, memberships: familyProfiles.compactMap(\.primaryMembership))
                selectedAssigneeIds = match.assigneeMembershipIds
                selectedTargetProfileIds = match.targetProfileIds
                // Keep original names visible even when no unique roster match is available.
                note += "\n参与人（请核对）：" + task.participantHints.joined(separator: "、")
            }
            hasFlexibleDeadline = task.endDatetime != nil
            if let deadline = task.endDatetime {
                flexibleDeadlineDate = deadline
                hasFlexibleDeadline = true
            }
            formPriority = task.isPriorityUrgent ? .urgent : .normal
        }
        .sheet(isPresented: $isShowingWriteTargetPicker) {
            WriteTargetHouseholdPicker { _ in }
                .environmentObject(appRouter)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $isShowingColorPicker) {
            colorPickerSheet
        }
        .sheet(item: $chipEditorSection, onDismiss: {
            restoreOptionalFieldEditBaselineIfNeeded()
        }) { section in
            optionalFieldEditorSheet(for: section)
                .environmentObject(appRouter)
        }
        .sheet(isPresented: $isShowingAssigneePicker) {
            NavigationStack {
                List {
                    Section {
                        ForEach(assignees.filter(\.hasRegisteredAccount)) { person in
                            Button {
                                toggleAssignee(person.id)
                            } label: {
                                HStack {
                                    Text(person.name)
                                    Spacer()
                                    if selectedAssigneeIds.contains(person.id) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(formIconAccent)
                                    }
                                }
                            }
                        }
                    } footer: {
                        Text(L10n.Common.everyone.localized)
                    }
                }
                .navigationTitle(L10n.Common.assignee.localized)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(AppLocalized.string(L10n.Common.finish, locale: locale)) {
                            isShowingAssigneePicker = false
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear {
            seedInsertedSectionsIfNeeded()
            if editingTask == nil, allowsEditing {
                focusedField = .title
            }
        }
        .task(id: editingTask?.parentTaskId) {
            await loadParentRecurrenceTemplateIfNeeded()
        }
        .task(id: editingTask?.id) {
            await loadExistingAttachmentsIfNeeded()
        }
    }

    private func seedInsertedSectionsIfNeeded() {
        guard insertedSections.isEmpty else { return }
        var seeded = Set<CreateTaskOptionalSection>()
        if selectedRecurrence != .none { seeded.insert(.repeatRule) }
        if locationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            seeded.insert(.location)
        }
        if note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            seeded.insert(.note)
        }
        if selectedTargetProfileIds.isEmpty == false { seeded.insert(.forWhom) }
        if selectedAssigneeIds.isEmpty == false { seeded.insert(.assignee) }
        if formPriority == .urgent { seeded.insert(.priority) }
        if emergencyPhone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            seeded.insert(.emergency)
        }
        if costInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            seeded.insert(.expenses)
        }
        insertedSections = seeded
    }

    private var editingTaskHasSeriesGrouping: Bool {
        editingTask?.seriesGrouping != nil
    }

    private var formStackWithDialogs: some View {
        Group {
            if isEmbeddedInParent {
                formNavigationContent
                    .toolbar {
                        // 导航栏由 TaskDetailView 固定承载，避免切换时 X/标题跳动。
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button(AppLocalized.string(L10n.Common.finish, locale: locale)) {
                                dismissKeyboard()
                            }
                        }
                    }
                    .onChange(of: embeddedSaveTrigger) { _, _ in
                        guard allowsEditing else { return }
                        Task { await saveTask() }
                    }
                    .modifier(editFormDeleteConfirmAlert)
            } else {
                NavigationStack {
                    formNavigationContent
                        .toolbar { formChromeToolbar }
                        .modifier(editFormDeleteConfirmAlert)
                }
            }
        }
        .task(id: appRouter.selectedHouseholdId ?? editingTask?.householdId) {
            await loadAssignees()
        }
        .confirmationDialog(
            L10n.Schedule.thisIsARecurringTask.localized,
            isPresented: $isShowingRecurringUpdateScopeDialog,
            titleVisibility: .visible
        ) {
            Button(L10n.Schedule.onlyModifyThisTask.localized) {
                guard let existing = pendingRecurringUpdateTask else { return }
                pendingRecurringUpdateTask = nil
                Task {
                    await performUpdate(existing: existing, scope: .singleOnly)
                }
            }
            Button(L10n.Schedule.modifyThisTaskAndBeyond.localized, role: .destructive) {
                guard let existing = pendingRecurringUpdateTask else { return }
                pendingRecurringUpdateTask = nil
                Task {
                    await performUpdate(existing: existing, scope: .thisAndFuture)
                }
            }
            Button(L10n.Common.cancel.localized, role: .cancel) {
                pendingRecurringUpdateTask = nil
            }
        } message: {
            Text(L10n.Common.pleaseSelectAModificationScope.localized)
        }
        .alert(
            L10n.Schedule.remoteTaskChangedTitle.localized,
            isPresented: $isShowingRemoteConflictAlert
        ) {
            Button(L10n.Schedule.overwriteRemoteTask.localized) {
                guard let existing = pendingConflictTask else { return }
                pendingConflictTask = nil
                Task { await continueEditingSave(existing) }
            }
            Button(L10n.Schedule.discardMyTaskChanges.localized, role: .cancel) {
                pendingConflictTask = nil
                dismiss()
            }
        } message: {
            Text(L10n.Schedule.remoteTaskChangedMessage.localized)
        }
        .forcesNonPopoverDialogPresentation()
    }

    /// 删除确认挂在导航内容上，避开外层 `presentationCompactAdaptation`。
    private var editFormDeleteConfirmAlert: EditFormDeleteConfirmAlertModifier {
        EditFormDeleteConfirmAlertModifier(
            isPresented: $isShowingDeleteAlert,
            hasSeriesGrouping: editingTaskHasSeriesGrouping,
            onDeleteSingle: {
                Task { await performEditFormDelete(scope: .singleOnly) }
            },
            onDeleteThisAndFuture: {
                Task { await performEditFormDelete(scope: .thisAndFuture) }
            }
        )
    }

    @ToolbarContentBuilder
    private var formChromeToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                cancelForm()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(formChromeTint)
            }
            .tint(formChromeTint)
            .disabled(isSaving)
        }
        if editingTask == nil {
            ToolbarItem(placement: .principal) {
                Button {
                    if appRouter.selectableHouseholds.count > 1 {
                        isShowingWriteTargetPicker = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(formHouseholdNavigationTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if appRouter.selectableHouseholds.count > 1 {
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .disabled(isSaving || appRouter.selectableHouseholds.count <= 1)
                .accessibilityLabel(formHouseholdNavigationTitle)
            }
        }
        if allowsEditing {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await saveTask() }
                } label: {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(formChromeTint)
                }
                .tint(formChromeTint)
                .disabled(isSaving || normalizedTitle.isEmpty)
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button(AppLocalized.string(L10n.Common.finish, locale: locale)) {
                dismissKeyboard()
            }
        }
    }

    private func cancelForm() {
        if isEmbeddedInParent {
            onCancelEdit?()
        } else {
            dismiss()
        }
    }

    /// 更新成功后关闭表单：嵌详情时不 dismiss 外层 sheet。
    private func finishAfterSuccessfulUpdate() {
        if isEmbeddedInParent {
            // 父级 `onUpdateSuccess` 负责把 `isEditing` 置回 false。
            return
        }
        dismiss()
    }

    @MainActor
    private func performEditFormStatusUpdate(to newStatus: TaskStatus) async {
        guard let existing = editingTask else { return }
        guard isUpdatingActionStatus == false, isDeletingTask == false, isSaving == false else { return }
        let leavesForm = editFormPrimaryStatusAction(for: existing)?.leavesFormAfterSuccess ?? (newStatus == .completed)

        isUpdatingActionStatus = true
        errorMessage = nil
        defer { isUpdatingActionStatus = false }

        do {
            let completionLocation: TaskCompletionLocation?
            if newStatus == .completed, let membershipId = appRouter.selectedMembershipId {
                completionLocation = await TaskCompletionLocationProvider.currentSnapshot(
                    completedBy: membershipId
                )
            } else {
                completionLocation = nil
            }

            let patched = try await TaskLocalWriteSupport.commitPatchStatus(
                taskId: existing.id,
                status: newStatus,
                localTask: existing,
                completionLocation: completionLocation,
                actingMembershipId: appRouter.selectedMembershipId
            )
            actionTaskStatus = patched.status
            onUpdateSuccess?(patched)
            if newStatus == .accepted {
                ReviewRedirectManager.shared.checkAndTriggerAlert(for: .taskAcceptance)
            }
            if newStatus == .completed {
                AnalyticsManager.logTaskCompleted(
                    taskId: patched.id,
                    householdId: patched.householdId,
                    taskType: AnalyticsManager.analyticsTaskType(for: patched)
                )
                ReviewRedirectManager.shared.checkAndTriggerAlert(for: .firstCompletion)
                await NotificationManager.shared.cancelAllPending(for: patched.id)
            } else {
                onAlarmSync?(patched)
            }

            if leavesForm {
                if isEmbeddedInParent {
                    onCancelEdit?()
                } else {
                    dismiss()
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func performEditFormDelete(scope: RecurringTaskScope) async {
        guard let existing = editingTask else {
            TaskDeleteLogger.step(
                .failed,
                source: .editForm,
                detail: "editingTask_nil"
            )
            return
        }
        guard isDeletingTask == false, isUpdatingActionStatus == false, isSaving == false else {
            TaskDeleteLogger.step(
                .failed,
                source: .editForm,
                taskId: existing.id,
                detail: "busy saving=\(isSaving) updating=\(isUpdatingActionStatus) deleting=\(isDeletingTask)"
            )
            return
        }

        let scopeLabel = scope == .singleOnly ? "single_only" : "this_and_future"
        TaskDeleteLogger.step(
            .confirmAccepted,
            source: .editForm,
            taskId: existing.id,
            householdId: existing.householdId,
            scope: scopeLabel,
            membershipId: appRouter.selectedMembershipId,
            isCreator: appRouter.selectedMembershipId == existing.creatorId,
            allowsEditing: allowsEditing
        )

        isDeletingTask = true
        errorMessage = nil
        defer { isDeletingTask = false }

        #if canImport(Supabase)
        do {
            switch scope {
            case .singleOnly:
                try await TaskLocalWriteSupport.commitDelete(
                    taskId: existing.id,
                    householdId: existing.householdId
                )
                await NotificationManager.shared.cancelAllPending(for: existing.id)
            case .thisAndFuture:
                guard let grouping = existing.seriesGrouping else {
                    try await TaskLocalWriteSupport.commitDelete(
                        taskId: existing.id,
                        householdId: existing.householdId
                    )
                    await NotificationManager.shared.cancelAllPending(for: existing.id)
                    break
                }
                let cutoff = existing.dueDate ?? .distantPast
                let rows = try await TaskSeriesSupabaseSupport.fetchSeriesTasks(
                    householdId: existing.householdId,
                    grouping: grouping,
                    dueOnOrAfter: cutoff
                )
                let ids = rows.map(\.id)
                TaskDeleteLogger.step(
                    .remoteReturned,
                    source: .editForm,
                    taskId: existing.id,
                    householdId: existing.householdId,
                    scope: scopeLabel,
                    detail: "series_count=\(ids.count)"
                )
                for id in ids {
                    await NotificationManager.shared.cancelAllPending(for: id)
                }
                try await TaskSeriesSupabaseSupport.deleteTasks(ids: ids)
                for id in ids {
                    HouseholdLocalCache.removeTaskFromCache(taskId: id, householdId: existing.householdId)
                }
                NotificationCenter.default.post(name: .scheduleTasksDidChange, object: nil)
            }
            TaskDeleteLogger.step(
                .uiDismiss,
                source: .editForm,
                taskId: existing.id,
                householdId: existing.householdId,
                scope: scopeLabel,
                detail: "embedded=\(isEmbeddedInParent)"
            )
            TaskDeleteLogger.succeeded(
                source: .editForm,
                taskId: existing.id,
                householdId: existing.householdId,
                scope: scopeLabel
            )
            // 与保存成功一致：嵌详情时先退出编辑，再关掉外层 sheet。
            if isEmbeddedInParent {
                onCancelEdit?()
            }
            dismiss()
        } catch {
            TaskDeleteLogger.failure(
                step: .failed,
                error: error,
                source: .editForm,
                taskId: existing.id,
                householdId: existing.householdId,
                scope: scopeLabel
            )
            errorMessage = String(
                format: L10n.Common.deleteFailed.string(locale: locale),
                error.localizedDescription
            )
        }
        #else
        _ = scope
        errorMessage = L10n.Common.supabaseSdkIsNotAvailableInThisBuild.string(locale: locale)
        #endif
    }

    var body: some View {
        formStackWithDialogs
        .photosPicker(
            isPresented: $isPresentingPhotoLibrary,
            selection: $selectedItems,
            maxSelectionCount: maxTaskAttachments,
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: selectedItems) { _, newItems in
            Task {
                await importPhotosPickerItems(newItems)
            }
        }
        .fullScreenCover(isPresented: $isPresentingCamera) {
            TaskFormCameraImagePicker(
                onImagePicked: { image in
                    guard canAddMoreAttachments else { return }
                    selectedImages.append(image)
                    isPresentingCamera = false
                },
                onCancel: {
                    isPresentingCamera = false
                }
            )
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $attachmentPreviewPresentation) { presentation in
            TaskAttachmentPreviewGallery(
                items: attachmentPreviewItems,
                startIndex: presentation.startIndex
            )
        }
    }

    private func dismissKeyboard() {
        focusedField = nil
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    private func clearAttachmentSelection() {
        selectedImages = []
        selectedAttachmentJPEGData = []
        selectedItems = []
    }

    /// 相册选图写入 `selectedImages`；AI 识图等可能只带 JPEG Data。两者任一非空即需上传。
    private var hasPendingAttachmentUploads: Bool {
        selectedImages.isEmpty == false || selectedAttachmentJPEGData.isEmpty == false
    }

    /// 在清空选区 / dismiss 前快照 JPEG，避免后台 Task 读到空数组。
    private func makePendingAttachmentUploadSnapshot() -> PendingAttachmentUploadSnapshot {
        let uploadLimit = max(0, maxTaskAttachments - existingAttachments.count)
        if selectedAttachmentJPEGData.isEmpty == false {
            let data = Array(selectedAttachmentJPEGData.prefix(uploadLimit))
            if selectedImages.isEmpty || data.count == selectedImages.count {
                return PendingAttachmentUploadSnapshot(jpegData: data)
            }
        }
        let images = Array(selectedImages.prefix(uploadLimit))
        let encoded: [Data] = images.compactMap { image in
            if appRouter.hasPremiumAccess {
                return CameraImageCompression.compressForUploadPremium(image)
            }
            return CameraImageCompression.compressForUpload(image)
        }
        return PendingAttachmentUploadSnapshot(jpegData: encoded)
    }

    @MainActor
    private func loadExistingAttachmentsIfNeeded() async {
        guard let taskId = editingTask?.id else {
            existingAttachments = []
            attachmentsToDelete = []
            return
        }
        if let cached = await TaskAttachmentLocalCache.load(taskId: taskId) {
            existingAttachments = cached
            attachmentsToDelete = []
        }
        do {
            existingAttachments = try await TaskAttachmentSupabaseSupport.fetchRecords(taskId: taskId)
            attachmentsToDelete = []
        } catch {
            #if DEBUG
            print("[CreateTaskView] loadExistingAttachmentsIfNeeded failed: \(error.localizedDescription)")
            #endif
        }
    }

    @MainActor
    private func uploadSelectedAttachments(householdId: UUID) async throws -> [TaskAttachmentSupabaseSupport.UploadedFile] {
        try await uploadAttachmentSnapshot(
            makePendingAttachmentUploadSnapshot(),
            householdId: householdId
        )
    }

    @MainActor
    private func uploadAttachmentSnapshot(
        _ snapshot: PendingAttachmentUploadSnapshot,
        householdId: UUID
    ) async throws -> [TaskAttachmentSupabaseSupport.UploadedFile] {
        guard snapshot.jpegData.isEmpty == false else { return [] }
        return try await TaskAttachmentSupabaseSupport.uploadJPEGData(
            snapshot.jpegData,
            householdId: householdId
        )
    }

    @MainActor
    private func persistAttachmentRecords(
        taskId: UUID,
        uploads: [TaskAttachmentSupabaseSupport.UploadedFile]
    ) async throws {
        try await persistAttachmentRecords(taskIds: [taskId], uploads: uploads)
    }

    @MainActor
    private func persistAttachmentRecords(
        taskIds: [UUID],
        uploads: [TaskAttachmentSupabaseSupport.UploadedFile]
    ) async throws {
        try await TaskAttachmentSupabaseSupport.insertRecords(taskIds: taskIds, uploads: uploads)
    }

    private func sheetCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content().createTaskFormCardStyled()
    }

    /// 标题独立成卡：输入时父视图仍会刷新，但下方「时间/重复」由 `EquatableView` 隔离，避免重复渲染重量级控件。
    private var titleEditorCard: some View {
        Group {
            ZStack(alignment: .bottomTrailing) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $title)
                        .font(.title3.weight(.semibold))
                        .frame(minHeight: isShowingMoreOptions ? 120 : 96)
                        .scrollContentBackground(.hidden)
                        .focused($focusedField, equals: .title)

                    if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        titlePlaceholder
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                }

                if isShowingMoreOptions {
                    Button {
                        if PremiumLimits.canUseAIPhotoTaskCreation(hasPremium: appRouter.hasPremiumAccess) {
                            showingVoiceTaskDraft = true
                        } else { appRouter.presentPremiumUpgrade() }
                    } label: {
                        Image(systemName: "mic.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .padding(8)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.Assistant.voiceInput.localized)

                }
            }
        }
        .createTaskFormCardStyled()
    }

    @ViewBuilder
    private var titlePlaceholder: some View {
        if isShowingMoreOptions {
            Text(L10n.Common.whatWouldYouLikeToDoForExampleTomorrowA.localized)
        } else {
            Text(L10n.Common.whatWouldYouLikeToDo.localized)
        }
    }

    private var forWhomCard: some View {
        sheetCard {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.Common.forWhomFor.localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                forWhomChipsRow
            }
        }
    }

    private var repeatReminderPriorityCard: some View {
        sheetCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    Text(L10n.Schedule.remind.localized)
                        .font(.body)
                        .layoutPriority(1)

                    Spacer(minLength: 8)

                    Menu {
                        ForEach(TaskReminderOption.allCases) { option in
                            Button {
                                reminderOption = option
                            } label: {
                                Text(option.titleKey)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(reminderOption.titleKey)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .fixedSize(horizontal: true, vertical: false)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .accessibilityLabel(L10n.Schedule.remind)
                    .layoutPriority(0)
                }
                .padding(.vertical, 4)

                Divider().padding(.vertical, 6)

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.Schedule.taskPriority2.localized)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $formPriority) {
                        Text(L10n.Common.urgent.localized).tag(TaskPriority.urgent)
                        Text(L10n.Common.generally.localized).tag(TaskPriority.normal)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.top, 4)
            }
        }
    }

    private var emergencyContactCard: some View {
        sheetCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.Common.emergencyContactNumberMeetingLink.localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(alignment: .center, spacing: 10) {
                    TextField(AppLocalized.string(L10n.Common.enterNumberOrLink, locale: locale), text: $emergencyPhone)
                        .font(.body)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                        .focused($focusedField, equals: .emergency)

                    Button {
                        // 通讯录：占位
                    } label: {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.tint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.Common.selectFromAddressBook)

                }
            }
        }
    }

    private var assigneeWhoDoesCard: some View {
        sheetCard {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.Common.assignee.localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    assigneeChipsRow(members: assigneesWithRegisteredAccount)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var locationCard: some View {
        sheetCard {
            HStack(spacing: 12) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField(AppLocalized.string(L10n.Location.searchOrAddALocation, locale: locale), text: $locationName)
                    .font(.body)
                    .focused($focusedField, equals: .locationSearch)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var taskAttachmentCard: some View {
        sheetCard {
            taskAttachmentSection
        }
    }

    private var moreDetailsCard: some View {
        sheetCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.Common.moreDetails.localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                moreDetailNoteEditor
            }
        }
    }

    private var financeCard: some View {
        sheetCard {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.Common.financeAndNotes.localized)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                financeAndNotesSectionContent
            }
        }
    }

    private var expandCollapseButton: some View {
        Button {
            dismissKeyboard()
            withAnimation(.easeInOut(duration: 0.22)) {
                isShowingMoreOptions.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Text(isShowingMoreOptions ? L10n.Common.collapseMoreOptions.localized : L10n.Common.showMoreOptions.localized)
                    .font(.subheadline.weight(.semibold))
                Image(systemName: isShowingMoreOptions ? "chevron.up" : "chevron.down")
                    .font(.footnote.weight(.bold))
            }
            .foregroundStyle(.tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
    }

    /// 已绑定 `auth.users` 的成员（有账号），用于「谁去办」可选列表。
    private var assigneesWithRegisteredAccount: [AssigneeOption] {
        assignees.filter(\.hasRegisteredAccount)
    }

    @ViewBuilder
    private func assigneeChipsRow(members: [AssigneeOption]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                assigneeChipAll
                ForEach(members) { person in
                    assigneeChip(for: person)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// 「为了谁」：`family_profiles` 行，与 `involved_member_ids`（身份）维度不同。
    private var forWhomChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                forWhomChipAll
                ForEach(orderedForWhomProfileOptions) { person in
                    forWhomProfileChip(for: person)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
        }
    }

    /// 已勾选档案紧挨「所有人」之后，未勾选保持原列表顺序。
    private var orderedForWhomProfileOptions: [AssigneeOption] {
        guard selectedTargetProfileIds.isEmpty == false else {
            return forWhomProfileOptions
        }
        let selectedSet = selectedTargetProfileIds
        let optionById = Dictionary(uniqueKeysWithValues: forWhomProfileOptions.map { ($0.id, $0) })

        var selectedPeople: [AssigneeOption] = []
        if let orderedIds = editingTask?.targetProfileIds, orderedIds.isEmpty == false {
            for id in orderedIds where selectedSet.contains(id) {
                if let person = optionById[id] {
                    selectedPeople.append(person)
                }
            }
        }
        for person in forWhomProfileOptions where selectedSet.contains(person.id) {
            if selectedPeople.contains(where: { $0.id == person.id }) == false {
                selectedPeople.append(person)
            }
        }

        let unselectedPeople = forWhomProfileOptions.filter { selectedSet.contains($0.id) == false }
        return selectedPeople + unselectedPeople
    }

    private var currencySymbol: String {
        Locale.current.currencySymbol ?? "¥"
    }

    private var maxTaskAttachments: Int {
        PremiumLimits.maxTaskAttachments(hasPremium: appRouter.hasPremiumAccess)
    }

    private var totalAttachmentCount: Int {
        existingAttachments.count + selectedImages.count
    }

    private var canAddMoreAttachments: Bool {
        totalAttachmentCount < maxTaskAttachments
    }

    private var attachmentPreviewItems: [TaskAttachmentPreviewItem] {
        var items: [TaskAttachmentPreviewItem] = []
        for attachment in existingAttachments {
            guard let url = attachment.displayImageURL else { continue }
            items.append(TaskAttachmentPreviewItem(id: attachment.id, source: .remote(url)))
        }
        for image in selectedImages {
            items.append(TaskAttachmentPreviewItem(id: UUID(), source: .local(image)))
        }
        return items
    }

    private var remoteAttachmentPreviewCount: Int {
        existingAttachments.filter { $0.displayImageURL != nil }.count
    }

    private func presentAttachmentPreview(startIndex: Int) {
        guard attachmentPreviewItems.isEmpty == false else { return }
        attachmentPreviewPresentation = AttachmentPreviewPresentation(startIndex: startIndex)
    }

    private func galleryIndexForExistingAttachment(at offset: Int) -> Int? {
        guard existingAttachments.indices.contains(offset) else { return nil }
        guard existingAttachments[offset].displayImageURL != nil else { return nil }
        var index = 0
        for i in 0..<offset where existingAttachments[i].displayImageURL != nil {
            index += 1
        }
        return index
    }

    private func galleryIndexForLocalAttachment(at offset: Int) -> Int {
        remoteAttachmentPreviewCount + offset
    }

    private var taskAttachmentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if canAddMoreAttachments {
                Menu {
                    attachmentPickerMenuContent
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "paperclip")
                            .font(.body.weight(.semibold))
                        Text(L10n.Common.addAttachment.localized)
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.tint)
                }
                .accessibilityLabel(L10n.Common.addAttachment)
            } else {
                Button {
                    dismissKeyboard()
                    presentAttachmentLimitFeedback()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "paperclip")
                            .font(.body.weight(.semibold))
                        Text(L10n.Common.addAttachment.localized)
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.tint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.Common.addAttachment)
            }

            if existingAttachments.isEmpty == false || selectedImages.isEmpty == false {
                attachmentThumbnailStrip
            }
        }
        .padding(.top, 4)
    }

    private var attachmentThumbnailStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(Array(existingAttachments.enumerated()), id: \.element.id) { offset, attachment in
                    existingAttachmentThumbnail(attachment, listOffset: offset)
                }
                ForEach(selectedImages.indices, id: \.self) { index in
                    attachmentThumbnail(image: selectedImages[index], index: index)
                }
                if canAddMoreAttachments {
                    addAttachmentChip
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
        }
    }

    private var addAttachmentChip: some View {
        Menu {
            attachmentPickerMenuContent
        } label: {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .frame(width: 80, height: 80)
                .overlay {
                    Image(systemName: "plus")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(formIconAccent)
                }
        }
        .accessibilityLabel(L10n.Common.addAttachment)
    }

    private func existingAttachmentThumbnail(_ attachment: TaskAttachment, listOffset: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let url = attachment.displayImageURL {
                    Button {
                        if let galleryIndex = galleryIndexForExistingAttachment(at: listOffset) {
                            presentAttachmentPreview(startIndex: galleryIndex)
                        }
                    } label: {
                        TaskAttachmentThumbnailView(url: url)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.Common.previewAttachment)
                } else {
                    existingAttachmentPlaceholder(systemName: "photo")
                }
            }

            Button {
                removeExistingAttachment(attachment)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.body)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.red)
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
            }
            .buttonStyle(.plain)
            .padding(2)
            .accessibilityLabel(L10n.Common.removeAttachment)
        }
        .frame(width: 80, height: 80)
    }

    private func existingAttachmentPlaceholder(systemName: String) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(.tertiarySystemFill))
            .frame(width: 80, height: 80)
            .overlay {
                Image(systemName: systemName)
                    .foregroundStyle(.secondary)
            }
    }

    private func removeExistingAttachment(_ attachment: TaskAttachment) {
        guard let index = existingAttachments.firstIndex(where: { $0.id == attachment.id }) else { return }
        attachmentsToDelete.append(existingAttachments.remove(at: index))
    }

    private func attachmentThumbnail(image: UIImage, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Button {
                presentAttachmentPreview(startIndex: galleryIndexForLocalAttachment(at: index))
            } label: {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.Common.previewAttachment)

            Button {
                removeAttachment(at: index)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.body)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.red)
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
            }
            .buttonStyle(.plain)
            .padding(2)
            .accessibilityLabel(L10n.Common.removeAttachment)
        }
        .frame(width: 80, height: 80)
    }

    @MainActor
    private func importPhotosPickerItems(_ items: [PhotosPickerItem]) async {
        var images: [UIImage] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            guard let image = UIImage(data: data) else { continue }
            images.append(image)
        }
        let remainingSlots = max(0, maxTaskAttachments - existingAttachments.count)
        selectedImages = Array(images.prefix(remainingSlots))
        selectedAttachmentJPEGData = []
    }

    private func removeAttachment(at index: Int) {
        guard selectedImages.indices.contains(index) else { return }
        selectedImages.remove(at: index)
        if selectedAttachmentJPEGData.indices.contains(index) {
            selectedAttachmentJPEGData.remove(at: index)
        }
        if selectedItems.indices.contains(index) {
            selectedItems.remove(at: index)
        }
    }

    @ViewBuilder
    private var moreDetailNoteEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $note)
                .font(.callout)
                .frame(minHeight: 72)
                .scrollContentBackground(.hidden)
                .focused($focusedField, equals: .note)

            if note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(L10n.Common.addNote.localized)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
                    .padding(.leading, 4)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var financeAndNotesSectionContent: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "banknote")
                .font(.body)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(L10n.Common.expenses.localized)
                .font(.body)
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Text(currencySymbol)
                    .font(.body)
                    .foregroundStyle(.secondary)
                TextField("0", text: costInputBinding)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.body.weight(.medium))
                    .monospacedDigit()
                    .focused($focusedField, equals: .cost)
                    .frame(minWidth: 96)
            }
        }

        financeDetailNoteEditor
    }

    private var financeDetailNoteEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.Common.detailedDescription.localized)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $financeDetailNote)
                    .font(AppTheme.FontToken.body)
                    .frame(minHeight: 80)
                    .scrollContentBackground(.hidden)
                    .focused($focusedField, equals: .financeDetailNote)

                if financeDetailNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L10n.Common.youCanFillInExpenseDetailsPaymentMethods.localized)
                        .font(AppTheme.FontToken.body)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 4)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var assigneeChipAll: some View {
        everyoneChip(isSelected: selectedAssigneeIds.isEmpty, accessibilityLabel: L10n.Common.assignToEveryone.localized) {
            selectedAssigneeIds = []
        }
    }

    private var forWhomChipAll: some View {
        everyoneChip(isSelected: selectedTargetProfileIds.isEmpty, accessibilityLabel: L10n.Family.forWhomAllMembers.localized) {
            selectedTargetProfileIds = []
        }
    }

    private func everyoneChip(isSelected: Bool, accessibilityLabel: LocalizedStringResource, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.accentColor.opacity(0.2) : Color(.secondarySystemFill))
                        .frame(width: 52, height: 52)
                    Image(systemName: "person.3.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .offset(x: 18, y: 18)
                    }
                }
                .frame(width: 60, height: 60)
                Text(L10n.Common.everyone.localized)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func assigneeChip(for person: AssigneeOption) -> some View {
        personChip(person: person, selected: selectedAssigneeIds.contains(person.id)) {
            toggleAssignee(person.id)
        }
    }

    private func forWhomProfileChip(for person: AssigneeOption) -> some View {
        personChip(person: person, selected: selectedTargetProfileIds.contains(person.id)) {
            toggleTargetProfile(person.id)
        }
    }

    private func personChip(person: AssigneeOption, selected: Bool, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(Color(.secondarySystemFill))
                        .frame(width: 52, height: 52)
                    Text(person.initials)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .offset(x: 18, y: 18)
                    }
                }
                .frame(width: 60, height: 60)
                .overlay {
                    Circle()
                        .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                        .frame(width: 56, height: 56)
                }
                Text(person.name)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: 72)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(person.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var costInputBinding: Binding<String> {
        Binding(
            get: { costInput },
            set: { costInput = Self.normalizedDecimalInput($0) }
        )
    }

    private var normalizedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func toggleAssignee(_ id: UUID) {
        if selectedAssigneeIds.isEmpty {
            selectedAssigneeIds = [id]
            return
        }
        if selectedAssigneeIds.contains(id) {
            selectedAssigneeIds.remove(id)
        } else {
            selectedAssigneeIds.insert(id)
        }
    }

    private func toggleTargetProfile(_ id: UUID) {
        if selectedTargetProfileIds.isEmpty {
            selectedTargetProfileIds = [id]
            return
        }
        if selectedTargetProfileIds.contains(id) {
            selectedTargetProfileIds.remove(id)
        } else {
            selectedTargetProfileIds.insert(id)
        }
    }

    private func loadAssignees() async {
        let routerHouseholdId = appRouter.selectedHouseholdId
        let taskHouseholdId = editingTask?.householdId
        let householdId = routerHouseholdId ?? taskHouseholdId
        forWhomDebugLog(
            "load.start editingTaskId=\(editingTask?.id.uuidString ?? "nil") routerHousehold=\(routerHouseholdId?.uuidString ?? "nil") taskHousehold=\(taskHouseholdId?.uuidString ?? "nil") resolved=\(householdId?.uuidString ?? "nil")"
        )
        guard let householdId else {
            assignees = []
            forWhomProfileOptions = []
            forWhomDebugLog("load.aborted reason=no_resolved_household_id")
            return
        }
        if familyProfiles.isEmpty == false {
            applyAssigneeOptionsFromFamilyProfiles()
            return
        }
        #if canImport(Supabase)
        do {
            let roster = try await SupabaseHouseholdRosterLoader.fetch(
                in: householdId,
                client: SupabaseManager.shared.client,
                activeOnly: true
            )
            let members = roster.memberships
            let profiles = roster.profiles
            forWhomDebugLog(
                "household_memberships OK count=\(members.count) ids=\(members.map(\.id.uuidString).joined(separator: ","))"
            )
            let summary = profiles.map { "\($0.displayName)(\($0.id.uuidString.prefix(8)))" }.joined(separator: "; ")
            forWhomDebugLog("family_profiles (via join) OK count=\(profiles.count) rows=[\(summary)]")

            applyAssigneeRoster(roster, householdId: householdId)
        } catch {
            forWhomDebugLog(
                "fetchMemberRoster FAILED household=\(householdId.uuidString) error=\(error.localizedDescription) detail=\(String(describing: error))"
            )
            assignees = []
            forWhomProfileOptions = []
        }
        #else
        assignees = []
        forWhomProfileOptions = []
        forWhomDebugLog("load.skip reason=no_supabase_sdk")
        #endif
    }

    private func forWhomDebugLog(_ message: String) {
        #if DEBUG
        print("🔎 [CreateTaskView.ForWhom] \(message)")
        #endif
    }

    private func continueEditingSave(_ existing: FamilyTask) async {
        if existing.needsRecurringScopeDialog {
            pendingRecurringUpdateTask = existing
            isShowingRecurringUpdateScopeDialog = true
        } else {
            await performUpdate(existing: existing, scope: .singleOnly)
        }
    }

    /// 打开编辑后，若服务端这条日程的 `updated_at` 更新，先问覆盖还是放弃。
    private func remoteCopyIsNewer(than existing: FamilyTask) async -> Bool {
        guard await NetworkMonitor.shared.isConnected else { return false }
        #if canImport(Supabase)
        do {
            let remote = try await TaskSeriesSupabaseSupport.fetchTask(
                id: existing.id,
                householdId: existing.householdId
            )
            return remote.updatedAt.timeIntervalSince(existing.updatedAt) > 1
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    private func saveTask() async {
        guard allowsEditing else { return }
        guard normalizedTitle.isEmpty == false else {
            errorMessage = L10n.Schedule.pleaseEnterATaskTitleFirst.string(locale: locale)
            return
        }
        guard let householdId = appRouter.selectedHouseholdId else {
            errorMessage = L10n.Family.noGroupIsCurrentlySelected.string(locale: locale)
            return
        }
        guard let creatorMembershipId = appRouter.selectedMembershipId else {
            errorMessage = L10n.Family.currentMembershipIsInvalidReEnterTheGroup.string(locale: locale)
            return
        }

        #if canImport(Supabase)
        if let existing = editingTask {
            if await remoteCopyIsNewer(than: existing) {
                pendingConflictTask = existing
                isShowingRemoteConflictAlert = true
                return
            }
            await continueEditingSave(existing)
            return
        }

        _ = creatorMembershipId
        await performCreate(householdId: householdId, creatorMembershipId: creatorMembershipId)
        #else
        errorMessage = L10n.Common.supabaseSdkIsNotAvailableInThisBuild.string(locale: locale)
        #endif
    }

    private func applyAssigneeRoster(_ roster: HouseholdMemberRoster, householdId: UUID) {
        let members = roster.memberships
        let profiles = roster.profiles
        forWhomDebugLog(
            "household_memberships OK count=\(members.count) ids=\(members.map(\.id.uuidString).joined(separator: ","))"
        )
        let summary = profiles.map { "\($0.displayName)(\($0.id.uuidString.prefix(8)))" }.joined(separator: "; ")
        forWhomDebugLog("family_profiles (via join) OK count=\(profiles.count) rows=[\(summary)]")

        let mergedProfiles = FamilyProfile.mergingMembershipRows(profiles, memberships: members)
        assignees = members.map { member in
            AssigneeOption(
                id: member.id,
                name: MemberDisplayName.displayName(for: member, profiles: mergedProfiles),
                hasRegisteredAccount: member.userId != nil
            )
        }
        forWhomProfileOptions = mergedProfiles.map { profile in
            AssigneeOption(
                id: profile.id,
                name: profile.displayName,
                hasRegisteredAccount: profile.userId != nil
            )
        }
        forWhomDebugLog(
            "load.done assignees.count=\(assignees.count) forWhomProfileOptions.count=\(forWhomProfileOptions.count)"
        )
        _ = householdId
    }

    private func applyAssigneeOptionsFromFamilyProfiles() {
        let mergedProfiles = familyProfiles
        assignees = mergedProfiles.compactMap { profile in
            guard let membership = profile.primaryMembership else { return nil }
            return AssigneeOption(
                id: membership.id,
                name: profile.displayName,
                hasRegisteredAccount: profile.userId != nil
            )
        }
        forWhomProfileOptions = mergedProfiles.map { profile in
            AssigneeOption(
                id: profile.id,
                name: profile.displayName,
                hasRegisteredAccount: profile.userId != nil
            )
        }
    }

    private func performUpdate(existing: FamilyTask, scope: RecurringTaskScope) async {
        #if canImport(Supabase)
        guard let householdId = appRouter.selectedHouseholdId else {
            errorMessage = L10n.Family.noGroupIsCurrentlySelected.string(locale: locale)
            return
        }
        guard existing.householdId == householdId else {
            errorMessage = L10n.Schedule.theCurrentGroupDoesNotMatchThisTaskSave.string(locale: locale)
            return
        }
        if isFlexibleMode, scope == .thisAndFuture {
            errorMessage = L10n.Schedule.flexibleToDosCanTBeBatchUpdatedAsARecu.string(locale: locale)
            return
        }
        if isFlexibleMode, resolvedRecurrenceRuleForPayload() != nil {
            errorMessage = L10n.Common.flexibleToDosDonTSupportRecurrence.string(locale: locale)
            return
        }

        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        let recurrenceSyncContext = await prepareRecurrenceSyncContext(
            existing: existing,
            scope: scope,
            householdId: householdId
        )

        do {
            let pendingAttachmentDeletes = attachmentsToDelete
            let shouldUploadAttachments = hasPendingAttachmentUploads
            let attachmentUploadSnapshot = shouldUploadAttachments
                ? makePendingAttachmentUploadSnapshot()
                : PendingAttachmentUploadSnapshot(jpegData: [])
            let updated: FamilyTask
            var seriesAttachmentTaskIds: [UUID] = []

            guard await NetworkMonitor.shared.isConnected else {
                errorMessage = L10n.Common.networkConnectionErrorPleaseCheckYourConne.string(locale: locale)
                return
            }

            switch scope {
            case .singleOnly:
                var refreshed = makeLocalUpdatedTask(from: existing, scope: .singleOnly)
                if existing.seriesGrouping != nil, shouldDetachSeriesOnSingleSave(existing) {
                    refreshed.parentTaskId = nil
                    refreshed.groupId = nil
                }
                let saved = try await TaskLocalWriteSupport.commitUpdate(refreshed)
                onAlarmSync?(saved)
                updated = saved

            case .thisAndFuture:
                guard let grouping = existing.seriesGrouping else {
                    errorMessage = L10n.Schedule.couldNotResolveTheRecurringTaskGroup.string(locale: locale)
                    return
                }
                let cutoff = existing.dueDate ?? .distantPast
                let rows = await loadSeriesTasksForLocalUpdate(
                    householdId: householdId,
                    grouping: grouping,
                    dueOnOrAfter: cutoff
                )
                guard rows.isEmpty == false else {
                    errorMessage = L10n.Schedule.noTasksWereFoundToUpdate.string(locale: locale)
                    return
                }

                let calendar = Calendar.current
                let durationSeconds = TimeInterval(Self.durationMinutes(from: durationPickerDate) * 60)

                func isMotherMetaOnly(row: FamilyTask) -> Bool {
                    guard case .byParentRoot(let root) = grouping else { return false }
                    guard row.id == root else { return false }
                    return (row.dueDate ?? .distantPast) < cutoff && existing.id != row.id
                }

                var refreshedCurrent: FamilyTask?
                seriesAttachmentTaskIds = rows.map(\.id)

                for row in rows {
                    let metaOnly = isMotherMetaOnly(row: row)
                    let newDue: Date
                    let newEnd: Date?
                    if row.id == existing.id {
                        newDue = dueDate
                        newEnd = resolvedEndDatetime(for: dueDate)
                    } else if metaOnly {
                        newDue = row.dueDate ?? dueDate
                        newEnd = row.endDatetime
                    } else {
                        newDue = RecurrenceEngine.mergeEditorTime(
                            editorDue: dueDate,
                            ontoOccurrence: row.dueDate,
                            allDay: isAllDay,
                            calendar: calendar
                        )
                        if isAllDay {
                            newEnd = nil
                        } else {
                            newEnd = newDue.addingTimeInterval(durationSeconds)
                        }
                    }

                    let recurrenceRulePayload: String?
                    let recurrenceEndPayload: Date?
                    let recurrenceIntervalPayload: Int?
                    switch grouping {
                    case .byParentRoot(let root):
                        recurrenceRulePayload = row.id == root
                            ? activeRecurrenceRuleString
                            : row.recurrenceRule
                        recurrenceEndPayload = row.id == root
                            ? resolvedRecurrenceEndDateForPayload()
                            : row.recurrenceEndDate
                        recurrenceIntervalPayload = row.id == root
                            ? resolvedRecurrenceIntervalForPayload()
                            : row.recurrenceInterval
                    case .byLegacyGroup:
                        recurrenceRulePayload = activeRecurrenceRuleString
                        recurrenceEndPayload = resolvedRecurrenceEndDateForPayload()
                        recurrenceIntervalPayload = resolvedRecurrenceIntervalForPayload()
                    }

                    var rowUpdated = row
                    rowUpdated.title = normalizedTitle
                    rowUpdated.description = mergedDescriptionForPayload
                    rowUpdated.involvedMemberIds = resolvedInvolvedMemberIds
                    rowUpdated.targetProfileIds = resolvedTargetProfileIds
                    rowUpdated.taskType = TaskTypeKind.scheduled.rawValue
                    rowUpdated.dueDate = newDue
                    rowUpdated.endDatetime = newEnd
                    rowUpdated.durationMinutes = metaOnly
                        ? row.durationMinutes
                        : Self.durationMinutes(from: durationPickerDate)
                    rowUpdated.isAllDay = isAllDay
                    rowUpdated.timezone = resolvedTimezoneForPayload()
                    rowUpdated.recurrenceRule = recurrenceRulePayload
                    rowUpdated.recurrenceEndDate = recurrenceEndPayload
                    rowUpdated.recurrenceInterval = recurrenceIntervalPayload
                    rowUpdated.reminderOffsets = reminderOption.reminderOffsetsMinutes
                    rowUpdated.estimatedCost = estimatedCostMinorUnits
                    rowUpdated.backgroundColor = resolvedBackgroundColorHex()
                    rowUpdated.emergencyPhone = resolvedEmergencyPhoneForPayload()
                    rowUpdated.priority = formPriority
                    rowUpdated.locationData = resolvedLocationData()
                    rowUpdated.geofence = resolvedLocationData()?.toTaskGeofence()
                    rowUpdated.updatedAt = Date()
                    rowUpdated.updatedBy = appRouter.selectedMembershipId
                        ?? existing.updatedBy
                        ?? existing.creatorId
                    let saved = try await TaskLocalWriteSupport.commitUpdate(rowUpdated)
                    if saved.id == existing.id {
                        refreshedCurrent = saved
                    }
                }

                guard let resolved = refreshedCurrent else {
                    errorMessage = L10n.Schedule.couldNotLocateTheCurrentTaskAfterBulkUpd.string(locale: locale)
                    return
                }
                updated = resolved
            }

            let uploadTargetIds = scope == .thisAndFuture && seriesAttachmentTaskIds.isEmpty == false
                ? seriesAttachmentTaskIds
                : [updated.id]
            let recurrenceContext = recurrenceSyncContext
            // 角标乐观更新：附件仍在后台上传时，列表返回即可显示。
            if shouldUploadAttachments {
                TaskAttachmentChangeNotifier.postAdded(taskIds: uploadTargetIds)
            }
            Task {
                do {
                    if pendingAttachmentDeletes.isEmpty == false {
                        let deletedFileURLs = pendingAttachmentDeletes.map(\.fileUrl)
                        try await TaskAttachmentSupabaseSupport.deleteRecords(
                            ids: pendingAttachmentDeletes.map(\.id),
                            invalidateTaskIds: uploadTargetIds
                        )
                        if scope == .thisAndFuture, seriesAttachmentTaskIds.isEmpty == false {
                            try await TaskAttachmentSupabaseSupport.deleteRecords(
                                matchingFileURLs: deletedFileURLs,
                                fromTaskIds: seriesAttachmentTaskIds
                            )
                        }
                    }
                    if attachmentUploadSnapshot.isEmpty == false {
                        let uploads = try await uploadAttachmentSnapshot(
                            attachmentUploadSnapshot,
                            householdId: householdId
                        )
                        if uploads.isEmpty == false {
                            try await persistAttachmentRecords(
                                taskIds: uploadTargetIds,
                                uploads: uploads
                            )
                            TaskAttachmentChangeNotifier.postAdded(taskIds: uploadTargetIds)
                            NotificationCenter.default.post(name: .scheduleTasksDidChange, object: nil)
                        }
                    }
                    try await applyRecurrenceTransitionIfNeeded(
                        context: recurrenceContext,
                        updated: updated,
                        householdId: householdId
                    )
                } catch {
                    if shouldUploadAttachments {
                        TaskAttachmentChangeNotifier.postRemoved(taskIds: uploadTargetIds)
                    }
                    #if DEBUG
                    print("[CreateTaskView] background attachment/recurrence sync failed: \(error.localizedDescription)")
                    #endif
                }
            }

            onAlarmSync?(updated)
            onUpdateSuccess?(updated)
            AnalyticsManager.logTaskEdited(
                taskId: updated.id,
                householdId: updated.householdId,
                taskType: AnalyticsManager.analyticsTaskType(for: updated)
            )
            if pendingAttachmentDeletes.isEmpty == false {
                attachmentsToDelete = []
            }
            if shouldUploadAttachments {
                clearAttachmentSelection()
            }
            NotificationCenter.default.post(name: .scheduleTasksDidChange, object: nil)
            notifyTaskAssignedIfNeeded(
                taskId: updated.id,
                householdId: householdId,
                actorMembershipId: appRouter.selectedMembershipId
            )
            finishAfterSuccessfulUpdate()
        } catch {
            #if DEBUG
            print("[CreateTaskView] performUpdate failed: \(error.localizedDescription)")
            #endif
            errorMessage = String(
                format: L10n.Schedule.taskUpdateFailed.string(locale: locale),
                error.localizedDescription
            )
        }
        #else
        errorMessage = L10n.Common.supabaseSdkIsNotAvailableInThisBuild.string(locale: locale)
        #endif
    }

    private struct RecurrenceSyncContext {
        let rootTaskId: UUID?
        let oldSnapshot: TaskSeriesSupabaseSupport.RecurrenceFieldSnapshot
    }

    private func prepareRecurrenceSyncContext(
        existing: FamilyTask,
        scope: RecurringTaskScope,
        householdId: UUID
    ) async -> RecurrenceSyncContext {
        #if canImport(Supabase)
        var rootTaskId: UUID?
        var oldSnapshot = TaskSeriesSupabaseSupport.RecurrenceFieldSnapshot.normalized(from: existing)

        if existing.isRecurringSeriesMother {
            rootTaskId = existing.id
        } else if existing.parentTaskId == nil {
            rootTaskId = existing.id
        } else if scope == .thisAndFuture, let grouping = existing.seriesGrouping {
            switch grouping {
            case .byParentRoot(let root):
                rootTaskId = root
                if existing.id != root {
                    if let mother = try? await TaskSeriesSupabaseSupport.fetchTask(
                        id: root,
                        householdId: householdId
                    ) {
                        oldSnapshot = TaskSeriesSupabaseSupport.RecurrenceFieldSnapshot.normalized(from: mother)
                    }
                }
            case .byLegacyGroup:
                break
            }
        }

        return RecurrenceSyncContext(rootTaskId: rootTaskId, oldSnapshot: oldSnapshot)
        #else
        return RecurrenceSyncContext(
            rootTaskId: nil,
            oldSnapshot: TaskSeriesSupabaseSupport.RecurrenceFieldSnapshot.normalized(from: existing)
        )
        #endif
    }

    private func applyRecurrenceTransitionIfNeeded(
        context: RecurrenceSyncContext,
        updated: FamilyTask,
        householdId: UUID
    ) async throws {
        #if canImport(Supabase)
        guard let rootTaskId = context.rootTaskId else { return }

        let shouldSync = updated.isRecurringSeriesMother
            || context.oldSnapshot.isRecurring
            || activeRecurrenceRuleString != nil
        guard shouldSync else { return }

        let newSnapshot = TaskSeriesSupabaseSupport.RecurrenceFieldSnapshot.normalized(
            rule: activeRecurrenceRuleString,
            interval: resolvedRecurrenceIntervalForPayload(),
            endDate: resolvedRecurrenceEndDateForPayload()
        )

        let motherForGenerate: FamilyTask
        if updated.id == rootTaskId {
            motherForGenerate = updated
        } else {
            motherForGenerate = try await TaskSeriesSupabaseSupport.fetchTask(
                id: rootTaskId,
                householdId: householdId
            )
        }

        try await TaskSeriesSupabaseSupport.handleRecurrenceTransition(
            rootTaskId: rootTaskId,
            householdId: householdId,
            oldSnapshot: context.oldSnapshot,
            newSnapshot: newSnapshot,
            updatedMother: motherForGenerate
        )
        #endif
    }

    private func shouldDetachSeriesOnSingleSave(_ task: FamilyTask) -> Bool {
        if task.parentTaskId != nil {
            return true
        }
        if task.groupId != nil, task.isRecurringSeriesMother == false {
            return true
        }
        return false
    }

    /// 将表单字段合并进本地 `FamilyTask`（本地优先写，再入 Outbox）。
    private func makeLocalUpdatedTask(from existing: FamilyTask, scope: RecurringTaskScope) -> FamilyTask {
        _ = scope
        var task = existing
        task.title = normalizedTitle
        task.description = mergedDescriptionForPayload
        task.involvedMemberIds = resolvedInvolvedMemberIds
        task.targetProfileIds = resolvedTargetProfileIds
        task.taskType = resolvedTaskTypeForPayload()
        task.dueDate = resolvedDueDateForPayload()
        task.endDatetime = resolvedEndDatetimeForPayload()
        task.durationMinutes = resolvedDurationMinutesForPayload()
        task.isAllDay = resolvedIsAllDayForPayload()
        task.timezone = resolvedTimezoneForPayload()
        task.recurrenceRule = resolvedRecurrenceRuleForPayload()
        task.recurrenceEndDate = resolvedRecurrenceEndDateForPayloadStrict()
        task.recurrenceInterval = resolvedRecurrenceIntervalForPayloadStrict()
        task.reminderOffsets = reminderOption.reminderOffsetsMinutes
        task.estimatedCost = estimatedCostMinorUnits
        task.backgroundColor = resolvedBackgroundColorHex()
        task.emergencyPhone = resolvedEmergencyPhoneForPayload()
        task.priority = formPriority
        task.locationData = resolvedLocationData()
        task.geofence = resolvedLocationData()?.toTaskGeofence()
        task.updatedAt = Date()
        task.updatedBy = appRouter.selectedMembershipId ?? existing.updatedBy ?? existing.creatorId
        return task
    }

    /// 系列更新优先本地缓存；在线时再尝试服务端补全。
    private func loadSeriesTasksForLocalUpdate(
        householdId: UUID,
        grouping: FamilyTask.SeriesGrouping,
        dueOnOrAfter cutoff: Date
    ) async -> [FamilyTask] {
        let cached = await HouseholdLocalCache.loadTasks(for: householdId) ?? []
        let localRows: [FamilyTask]
        switch grouping {
        case .byParentRoot(let root):
            localRows = cached.filter { task in
                if task.id == root { return true }
                guard task.parentTaskId == root else { return false }
                return (task.dueDate ?? .distantPast) >= cutoff
            }
        case .byLegacyGroup(let gid):
            localRows = cached.filter { task in
                task.groupId == gid && (task.dueDate ?? .distantPast) >= cutoff
            }
        }
        if await NetworkMonitor.shared.isConnected == false {
            return localRows.sorted {
                ($0.dueDate ?? .distantPast) < ($1.dueDate ?? .distantPast)
            }
        }
        #if canImport(Supabase)
        if let remote = try? await TaskSeriesSupabaseSupport.fetchSeriesTasks(
            householdId: householdId,
            grouping: grouping,
            dueOnOrAfter: cutoff
        ), remote.isEmpty == false {
            return TaskLocalWriteSupport.mergeFetchedTasks(remote, householdId: householdId)
        }
        #endif
        return localRows.sorted {
            ($0.dueDate ?? .distantPast) < ($1.dueDate ?? .distantPast)
        }
    }

    private func loadParentRecurrenceTemplateIfNeeded() async {
        #if canImport(Supabase)
        guard let parentId = editingTask?.parentTaskId else { return }
        do {
            let parent: FamilyTask = try await SupabaseManager.shared.client
                .from("tasks")
                .select()
                .eq("id", value: parentId.uuidString.lowercased())
                .single()
                .execute()
                .value
            let inferred = TaskRecurrenceRule.inferred(from: parent.recurrenceRule, recurrenceInterval: parent.recurrenceInterval)
            selectedRecurrence = inferred
            let customFromParent = max(2, min(365, parent.recurrenceInterval ?? 2))
            recurrenceInterval = inferred == .custom ? customFromParent : 2
            if let end = parent.recurrenceEndDate {
                recurrenceEndDate = end
                showEndDate = true
            }
        } catch {
            #if DEBUG
            print("[CreateTaskView] loadParentRecurrenceTemplateIfNeeded: \(error.localizedDescription)")
            #endif
        }
        #endif
    }

    private func performCreate(householdId: UUID, creatorMembershipId: UUID) async {
        #if canImport(Supabase)
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let now = Date()
            let creatorId = creatorMembershipId
            let shouldUploadAttachments = hasPendingAttachmentUploads
            let attachmentUploadSnapshot = shouldUploadAttachments
                ? makePendingAttachmentUploadSnapshot()
                : PendingAttachmentUploadSnapshot(jpegData: [])
            let recurrence = resolvedRecurrenceRuleForPayload()
            if isFlexibleMode, recurrence != nil {
                errorMessage = L10n.Common.flexibleToDosDonTSupportRecurrence.string(locale: locale)
                return
            }
            guard await NetworkMonitor.shared.isConnected else {
                errorMessage = L10n.Common.networkConnectionErrorPleaseCheckYourConne.string(locale: locale)
                return
            }

            var persistedTaskId: UUID?
            var seriesTaskIdsForAttachments: [UUID] = []

            if recurrence == nil {
                let newTaskId = UUID()
                let geofence = resolvedLocationData()?.toTaskGeofence()
                let draft = FamilyTask(
                    id: newTaskId,
                    householdId: householdId,
                    creatorId: creatorId,
                    involvedMemberIds: resolvedInvolvedMemberIds,
                    targetProfileIds: resolvedTargetProfileIds,
                    title: normalizedTitle,
                    description: mergedDescriptionForPayload,
                    locationData: resolvedLocationData(),
                    geofence: geofence,
                    status: .new,
                    priority: formPriority,
                    taskType: resolvedTaskTypeForPayload(),
                    dueDate: resolvedDueDateForPayload(),
                    endDatetime: resolvedEndDatetimeForPayload(),
                    durationMinutes: resolvedDurationMinutesForPayload(),
                    isAllDay: resolvedIsAllDayForPayload(),
                    timezone: resolvedTimezoneForPayload(),
                    reminderOffsets: reminderOption.reminderOffsetsMinutes,
                    estimatedCost: estimatedCostMinorUnits,
                    backgroundColor: resolvedBackgroundColorHex(),
                    emergencyPhone: resolvedEmergencyPhoneForPayload(),
                    createdAt: now,
                    updatedAt: now,
                    updatedBy: creatorId
                )
                let created = try await TaskLocalWriteSupport.commitCreate(draft)
                onAlarmSync?(created)
                persistedTaskId = created.id
            } else {
                let newTaskId = UUID()
                let motherDraft = FamilyTask(
                    id: newTaskId,
                    householdId: householdId,
                    creatorId: creatorId,
                    involvedMemberIds: resolvedInvolvedMemberIds,
                    targetProfileIds: resolvedTargetProfileIds,
                    title: normalizedTitle,
                    description: mergedDescriptionForPayload,
                    locationData: resolvedLocationData(),
                    geofence: resolvedLocationData()?.toTaskGeofence(),
                    status: .new,
                    priority: formPriority,
                    taskType: TaskTypeKind.scheduled.rawValue,
                    dueDate: dueDate,
                    endDatetime: resolvedEndDatetime(for: dueDate),
                    durationMinutes: resolvedDurationMinutes(for: dueDate),
                    isAllDay: isAllDay,
                    timezone: resolvedTimezoneForPayload(),
                    recurrenceRule: recurrence,
                    recurrenceEndDate: resolvedRecurrenceEndDateForPayload(),
                    recurrenceInterval: resolvedRecurrenceIntervalForPayload(),
                    reminderOffsets: reminderOption.reminderOffsetsMinutes,
                    estimatedCost: estimatedCostMinorUnits,
                    backgroundColor: resolvedBackgroundColorHex(),
                    emergencyPhone: resolvedEmergencyPhoneForPayload(),
                    createdAt: now,
                    updatedAt: now,
                    updatedBy: creatorId
                )
                let children = await Task.detached(priority: .userInitiated) {
                    RecurrenceEngine.generateInstances(from: motherDraft)
                }.value
                var series = [motherDraft]
                series.reserveCapacity(children.count + 1)
                for child in children {
                    var instance = child
                    instance.involvedMemberIds = resolvedInvolvedMemberIds
                    instance.targetProfileIds = resolvedTargetProfileIds
                    instance.title = normalizedTitle
                    instance.description = mergedDescriptionForPayload
                    instance.priority = formPriority
                    instance.isAllDay = isAllDay
                    instance.timezone = resolvedTimezoneForPayload()
                    instance.reminderOffsets = reminderOption.reminderOffsetsMinutes
                    instance.estimatedCost = estimatedCostMinorUnits
                    instance.backgroundColor = resolvedBackgroundColorHex()
                    instance.emergencyPhone = resolvedEmergencyPhoneForPayload()
                    instance.locationData = resolvedLocationData()
                    instance.geofence = resolvedLocationData()?.toTaskGeofence()
                    instance.updatedBy = creatorId
                    series.append(instance)
                }
                let createdSeries = try await TaskLocalWriteSupport.commitCreateMany(series)
                for created in createdSeries {
                    onAlarmSync?(created)
                }
                persistedTaskId = createdSeries.first(where: { $0.id == motherDraft.id })?.id ?? motherDraft.id
                seriesTaskIdsForAttachments = createdSeries.map(\.id)
            }

            let attachmentTaskIds: [UUID]
            if seriesTaskIdsForAttachments.isEmpty == false {
                attachmentTaskIds = seriesTaskIdsForAttachments
            } else if let persistedTaskId {
                attachmentTaskIds = [persistedTaskId]
            } else {
                attachmentTaskIds = []
            }
            if attachmentUploadSnapshot.isEmpty == false, attachmentTaskIds.isEmpty == false {
                TaskAttachmentChangeNotifier.postAdded(taskIds: attachmentTaskIds)
                Task {
                    do {
                        let uploads = try await uploadAttachmentSnapshot(
                            attachmentUploadSnapshot,
                            householdId: householdId
                        )
                        if uploads.isEmpty == false {
                            try await persistAttachmentRecords(
                                taskIds: attachmentTaskIds,
                                uploads: uploads
                            )
                            TaskAttachmentChangeNotifier.postAdded(taskIds: attachmentTaskIds)
                            NotificationCenter.default.post(name: .scheduleTasksDidChange, object: nil)
                        }
                    } catch {
                        TaskAttachmentChangeNotifier.postRemoved(taskIds: attachmentTaskIds)
                        #if DEBUG
                        print("[CreateTaskView] background attachment upload failed: \(error.localizedDescription)")
                        #endif
                    }
                }
            }

            AnalyticsManager.logTaskCreated(
                hasAttachment: shouldUploadAttachments,
                householdId: householdId,
                taskType: AnalyticsManager.analyticsTaskType(isFlexible: isFlexibleMode)
            )
            ReviewRedirectManager.shared.checkAndTriggerAlert(for: .firstTask)

            if appRouter.isAnonymousUser {
                AnonymousBindPromptStore.schedule()
            }

            clearAttachmentSelection()
            onSaveSuccess?(isFlexibleMode ? flexibleDeadlineDate : dueDate)
            NotificationCenter.default.post(name: .scheduleTasksDidChange, object: nil)
            if let persistedTaskId {
                notifyTaskAssignedIfNeeded(
                    taskId: persistedTaskId,
                    householdId: householdId,
                    actorMembershipId: creatorMembershipId
                )
            }
            dismiss()
        } catch {
            errorMessage = String(
                format: L10n.Schedule.taskSaveFailed.string(locale: locale),
                error.localizedDescription
            )
        }
        #else
        _ = householdId
        _ = creatorMembershipId
        errorMessage = L10n.Common.supabaseSdkIsNotAvailableInThisBuild.string(locale: locale)
        #endif
    }

    /// Explicit assignees only; failures are swallowed so save UX is unchanged.
    private func notifyTaskAssignedIfNeeded(
        taskId: UUID,
        householdId: UUID,
        actorMembershipId: UUID?
    ) {
        guard let actorMembershipId else { return }
        guard let assignees = resolvedInvolvedMemberIds, assignees.isEmpty == false else { return }
        let titleSnapshot = normalizedTitle
        Task {
            await NotifyTaskAssignedSupport.notify(
                taskId: taskId,
                householdId: householdId,
                assigneeMembershipIds: assignees,
                title: titleSnapshot,
                actorMembershipId: actorMembershipId
            )
        }
    }

    private static func normalizedStoredHex(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), trimmed.isEmpty == false else {
            return nil
        }
        return trimmed.uppercased()
    }

    private static func displayCost(fromMinorUnits minor: Int?) -> String {
        guard let minor else { return "" }
        if minor == 0 { return "" }
        let value = Double(minor) / 100.0
        if value.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.2f", value)
    }

    private static func priorityForForm(_ priority: TaskPriority) -> TaskPriority {
        switch priority {
        case .urgent, .high:
            return .urgent
        case .normal, .low:
            return .normal
        @unknown default:
            return .normal
        }
    }
}

// MARK: - Reminder

private enum TaskReminderOption: String, CaseIterable, Identifiable {
    case none
    case atTimeOfEvent
    case minutesBefore5
    case minutesBefore15
    case minutesBefore30
    case hourBefore1
    case daysBefore1
    case daysBefore3
    case daysBefore7

    var id: String { rawValue }

    var titleKey: LocalizedStringResource {
        switch self {
        case .none: L10n.Common.none.localized
        case .atTimeOfEvent: L10n.Common.onTime.localized
        case .minutesBefore5: L10n.Common.n5MinutesBefore.localized
        case .minutesBefore15: L10n.Common.n15MinutesBefore.localized
        case .minutesBefore30: L10n.Common.n30MinutesBefore.localized
        case .hourBefore1: L10n.Common.n1HourBefore.localized
        case .daysBefore1: L10n.Common.n1DayBefore.localized
        case .daysBefore3: L10n.Common.n3DaysBefore.localized
        case .daysBefore7: L10n.Common.n7DaysBefore.localized
        }
    }

    var reminderOffsetsMinutes: [Int]? {
        switch self {
        case .none: return nil
        case .atTimeOfEvent: return [0]
        case .minutesBefore5: return [5]
        case .minutesBefore15: return [15]
        case .minutesBefore30: return [30]
        case .hourBefore1: return [60]
        case .daysBefore1: return [1_440]
        case .daysBefore3: return [4_320]
        case .daysBefore7: return [10_080]
        }
    }

    init(offsets: [Int]?) {
        guard let offsets, offsets.isEmpty == false else {
            self = .none
            return
        }
        if offsets.contains(0), offsets.allSatisfy({ $0 == 0 }) {
            self = .atTimeOfEvent
            return
        }
        // 先匹配更长周期，避免误命中。
        if offsets.contains(10_080) {
            self = .daysBefore7
            return
        }
        if offsets.contains(4_320) {
            self = .daysBefore3
            return
        }
        if offsets.contains(1_440) {
            self = .daysBefore1
            return
        }
        if offsets.contains(5) {
            self = .minutesBefore5
            return
        }
        if offsets.contains(15) {
            self = .minutesBefore15
            return
        }
        if offsets.contains(30) {
            self = .minutesBefore30
            return
        }
        if offsets.contains(60) {
            self = .hourBefore1
            return
        }
        /// 旧版「提前 10 分钟」数据映射为当前最接近项。
        if offsets.contains(10) {
            self = .minutesBefore15
            return
        }
        self = .minutesBefore15
    }
}

private struct AttachmentPreviewPresentation: Identifiable {
    let id = UUID()
    let startIndex: Int
}

private struct AssigneeOption: Identifiable, Equatable {
    let id: UUID
    let name: String
    /// 与 `household_memberships.user_id` 一致：非空表示已注册账号，可出现在「谁去办」人选中。
    let hasRegisteredAccount: Bool

    var initials: String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = t.first else { return "?" }
        return String(c).uppercased()
    }
}

private struct TaskInsertPayload: Encodable {
    let id: UUID
    let householdId: UUID
    let creatorId: String
    let parentTaskId: UUID?
    let groupId: UUID?
    let involvedMemberIds: [UUID]?
    let targetProfileIds: [UUID]?
    let title: String
    let description: String?
    let status: String
    let priority: String
    let taskType: String
    let dueDate: Date?
    let endDatetime: Date?
    let durationMinutes: Int
    let isAllDay: Bool
    let timezone: String?
    let recurrenceRule: String?
    let recurrenceEndDate: Date?
    let recurrenceInterval: Int?
    let reminderOffsets: [Int]?
    let estimatedCost: Int?
    let backgroundColor: String?
    let emergencyPhone: String?
    let locationData: FamilyTask.LocationData?
    let geofence: TaskGeofence?
    let createdAt: Date
    let updatedAt: Date
    let updatedBy: String

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case creatorId = "creator_id"
        case parentTaskId = "parent_task_id"
        case groupId = "group_id"
        case involvedMemberIds = "involved_member_ids"
        case targetProfileIds = "target_profile_ids"
        case title
        case description
        case status
        case priority
        case taskType = "task_type"
        case dueDate = "due_date"
        case endDatetime = "end_datetime"
        case durationMinutes = "duration_minutes"
        case isAllDay = "is_all_day"
        case timezone
        case recurrenceRule = "recurrence_rule"
        case recurrenceEndDate = "recurrence_end_date"
        case recurrenceInterval = "recurrence_interval"
        case reminderOffsets = "reminder_offsets"
        case estimatedCost = "estimated_cost"
        case backgroundColor = "background_color"
        case emergencyPhone = "emergency_phone"
        case locationData = "location_data"
        case geofence
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case updatedBy = "updated_by"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(householdId, forKey: .householdId)
        try container.encode(creatorId, forKey: .creatorId)
        if let parentTaskId {
            try container.encode(parentTaskId, forKey: .parentTaskId)
        } else {
            try container.encodeNil(forKey: .parentTaskId)
        }
        try container.encodeIfPresent(groupId, forKey: .groupId)
        if let involvedMemberIds {
            try container.encode(involvedMemberIds, forKey: .involvedMemberIds)
        } else {
            try container.encodeNil(forKey: .involvedMemberIds)
        }
        if let targetProfileIds {
            try container.encode(targetProfileIds, forKey: .targetProfileIds)
        } else {
            try container.encodeNil(forKey: .targetProfileIds)
        }
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encode(status, forKey: .status)
        try container.encode(priority, forKey: .priority)
        try container.encode(taskType, forKey: .taskType)
        if let dueDate {
            try container.encode(dueDate, forKey: .dueDate)
        } else {
            try container.encodeNil(forKey: .dueDate)
        }
        if let endDatetime {
            try container.encode(endDatetime, forKey: .endDatetime)
        } else {
            try container.encodeNil(forKey: .endDatetime)
        }
        try container.encode(durationMinutes, forKey: .durationMinutes)
        try container.encode(isAllDay, forKey: .isAllDay)
        if let timezone {
            try container.encode(timezone, forKey: .timezone)
        } else {
            try container.encodeNil(forKey: .timezone)
        }
        if let recurrenceRule {
            try container.encode(recurrenceRule, forKey: .recurrenceRule)
        } else {
            try container.encodeNil(forKey: .recurrenceRule)
        }
        if let recurrenceEndDate {
            try container.encode(recurrenceEndDate, forKey: .recurrenceEndDate)
        } else {
            try container.encodeNil(forKey: .recurrenceEndDate)
        }
        if let recurrenceInterval {
            try container.encode(recurrenceInterval, forKey: .recurrenceInterval)
        } else {
            try container.encodeNil(forKey: .recurrenceInterval)
        }
        try container.encodeIfPresent(reminderOffsets, forKey: .reminderOffsets)
        try container.encodeIfPresent(estimatedCost, forKey: .estimatedCost)
        if let backgroundColor {
            try container.encode(backgroundColor, forKey: .backgroundColor)
        } else {
            try container.encodeNil(forKey: .backgroundColor)
        }
        if let emergencyPhone {
            try container.encode(emergencyPhone, forKey: .emergencyPhone)
        } else {
            try container.encodeNil(forKey: .emergencyPhone)
        }
        if let locationData {
            try container.encode(locationData, forKey: .locationData)
        } else {
            try container.encodeNil(forKey: .locationData)
        }
        if let geofence {
            try container.encode(geofence, forKey: .geofence)
        } else {
            try container.encodeNil(forKey: .geofence)
        }
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(updatedBy, forKey: .updatedBy)
    }
}

private struct TaskUpdatePayload: Encodable {
    let title: String
    let description: String?
    let involvedMemberIds: [UUID]?
    let targetProfileIds: [UUID]?
    let taskType: String
    let dueDate: Date?
    let endDatetime: Date?
    let durationMinutes: Int
    let isAllDay: Bool
    let timezone: String?
    let recurrenceRule: String?
    let recurrenceEndDate: Date?
    let recurrenceInterval: Int?
    let reminderOffsets: [Int]?
    let estimatedCost: Int?
    let backgroundColor: String?
    let emergencyPhone: String?
    let priority: String
    let locationData: FamilyTask.LocationData?
    let updatedAt: Date
    let updatedBy: String

    enum CodingKeys: String, CodingKey {
        case title
        case description
        case involvedMemberIds = "involved_member_ids"
        case targetProfileIds = "target_profile_ids"
        case taskType = "task_type"
        case dueDate = "due_date"
        case endDatetime = "end_datetime"
        case durationMinutes = "duration_minutes"
        case isAllDay = "is_all_day"
        case timezone
        case recurrenceRule = "recurrence_rule"
        case recurrenceEndDate = "recurrence_end_date"
        case recurrenceInterval = "recurrence_interval"
        case reminderOffsets = "reminder_offsets"
        case estimatedCost = "estimated_cost"
        case backgroundColor = "background_color"
        case emergencyPhone = "emergency_phone"
        case priority
        case locationData = "location_data"
        case updatedAt = "updated_at"
        case updatedBy = "updated_by"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(description, forKey: .description)
        if let involvedMemberIds {
            try container.encode(involvedMemberIds, forKey: .involvedMemberIds)
        } else {
            try container.encodeNil(forKey: .involvedMemberIds)
        }
        if let targetProfileIds {
            try container.encode(targetProfileIds, forKey: .targetProfileIds)
        } else {
            try container.encodeNil(forKey: .targetProfileIds)
        }
        try container.encode(taskType, forKey: .taskType)
        if let dueDate {
            try container.encode(dueDate, forKey: .dueDate)
        } else {
            try container.encodeNil(forKey: .dueDate)
        }
        if let endDatetime {
            try container.encode(endDatetime, forKey: .endDatetime)
        } else {
            try container.encodeNil(forKey: .endDatetime)
        }
        try container.encode(durationMinutes, forKey: .durationMinutes)
        try container.encode(isAllDay, forKey: .isAllDay)
        if let timezone {
            try container.encode(timezone, forKey: .timezone)
        } else {
            try container.encodeNil(forKey: .timezone)
        }
        if let recurrenceRule {
            try container.encode(recurrenceRule, forKey: .recurrenceRule)
        } else {
            try container.encodeNil(forKey: .recurrenceRule)
        }
        if let recurrenceEndDate {
            try container.encode(recurrenceEndDate, forKey: .recurrenceEndDate)
        } else {
            try container.encodeNil(forKey: .recurrenceEndDate)
        }
        if let recurrenceInterval {
            try container.encode(recurrenceInterval, forKey: .recurrenceInterval)
        } else {
            try container.encodeNil(forKey: .recurrenceInterval)
        }
        try container.encodeIfPresent(reminderOffsets, forKey: .reminderOffsets)
        try container.encodeIfPresent(estimatedCost, forKey: .estimatedCost)
        if let backgroundColor {
            try container.encode(backgroundColor, forKey: .backgroundColor)
        } else {
            try container.encodeNil(forKey: .backgroundColor)
        }
        if let emergencyPhone {
            try container.encode(emergencyPhone, forKey: .emergencyPhone)
        } else {
            try container.encodeNil(forKey: .emergencyPhone)
        }
        try container.encode(priority, forKey: .priority)
        if let locationData {
            try container.encode(locationData, forKey: .locationData)
        } else {
            try container.encodeNil(forKey: .locationData)
        }
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(updatedBy, forKey: .updatedBy)
    }
}

private extension CreateTaskView {
    /// 无重复规则时强制为 `nil`；未勾选「指定重复结束日期」时为 `nil`。
    func resolvedRecurrenceEndDateForPayload() -> Date? {
        guard selectedRecurrence != .none else { return nil }
        guard showEndDate else { return nil }
        return Calendar.current.startOfDay(for: recurrenceEndDate)
    }

    /// 无重复规则时强制为 `nil`；`custom` 写入间隔天数字，其余重复写 `1`。
    func resolvedRecurrenceIntervalForPayload() -> Int? {
        guard selectedRecurrence != .none else { return nil }
        if selectedRecurrence == .custom {
            return recurrenceInterval
        }
        return 1
    }

    /// 由开始时间与任务时长推算 `end_datetime`；全天任务不写结束时间。
    func resolvedEndDatetime(for occurrenceDue: Date) -> Date? {
        guard isAllDay == false else { return nil }
        let minutes = Self.durationMinutes(from: durationPickerDate)
        return occurrenceDue.addingTimeInterval(TimeInterval(minutes * 60))
    }

    /// 写入 `tasks.duration_minutes`（NOT NULL）。
    func resolvedDurationMinutes(for occurrenceDue: Date) -> Int {
        Self.durationMinutes(from: durationPickerDate)
    }

    func resolvedTaskTypeForPayload() -> String {
        EditTaskViewModel.taskType(for: isFlexibleMode ? .flexible : .scheduled)
    }

    func resolvedDueDateForPayload() -> Date? {
        if isFlexibleMode { return nil }
        if isAllDay {
            let cal = TaskCalendar.calendar(forTaskTimezone: resolvedTimezoneForPayload())
            return cal.startOfDay(for: dueDate)
        }
        return dueDate
    }

    func resolvedEndDatetimeForPayload() -> Date? {
        if isFlexibleMode {
            guard hasFlexibleDeadline else { return nil }
            return EditTaskViewModel.normalizedFlexibleEndDatetime(from: flexibleDeadlineDate)
        }
        return resolvedEndDatetime(for: dueDate)
    }

    func resolvedDurationMinutesForPayload() -> Int {
        if isFlexibleMode { return 0 }
        return resolvedDurationMinutes(for: dueDate)
    }

    func resolvedIsAllDayForPayload() -> Bool {
        isFlexibleMode ? false : isAllDay
    }

    /// 新建用显示时区；编辑保留任务原时区（无则回退显示时区）。
    func resolvedTimezoneForPayload() -> String {
        if let existing = editingTask?.timezone?.trimmingCharacters(in: .whitespacesAndNewlines),
           existing.isEmpty == false {
            return existing
        }
        return AppDisplayTimeZone.effectiveTimeZone.identifier
    }

    func resolvedRecurrenceRuleForPayload() -> String? {
        isFlexibleMode ? nil : activeRecurrenceRuleString
    }

    func resolvedRecurrenceEndDateForPayloadStrict() -> Date? {
        isFlexibleMode ? nil : resolvedRecurrenceEndDateForPayload()
    }

    func resolvedRecurrenceIntervalForPayloadStrict() -> Int? {
        isFlexibleMode ? nil : resolvedRecurrenceIntervalForPayload()
    }

    static func resolvedInitialDurationMinutes(
        dueDate: Date?,
        endDatetime: Date?,
        durationMinutes: Int?
    ) -> Int {
        if let dueDate, let endDatetime, endDatetime > dueDate {
            return max(1, Int(endDatetime.timeIntervalSince(dueDate) / 60))
        }
        if let durationMinutes, durationMinutes > 0 {
            return durationMinutes
        }
        return FamilyTask.defaultDurationMinutes
    }

    /// 新建任务默认执行时间：当前时刻 +30 分钟，四舍五入到最近的整点或半点。
    static func getDefaultTaskTime(now: Date = Date()) -> Date {
        let interval: TimeInterval = 1800
        let targetTime = now.timeIntervalSince1970 + interval
        let roundedTime = round(targetTime / interval) * interval
        return Date(timeIntervalSince1970: roundedTime)
    }

    /// 新建任务默认执行时间：非全天时在选中日（或今天）上保留 `getDefaultTaskTime()` 的时刻；全天仍为当日 0 点。
    static func initialDueDateForNewTask(
        calendarDay: Date?,
        allDay: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        if allDay {
            if let calendarDay {
                return calendar.startOfDay(for: calendarDay)
            }
            return calendar.startOfDay(for: now)
        }

        let defaultTime = getDefaultTaskTime(now: now)

        guard let calendarDay else {
            return defaultTime
        }

        let dayStart = calendar.startOfDay(for: calendarDay)
        let timeParts = calendar.dateComponents([.hour, .minute, .second], from: defaultTime)
        var merged = calendar.dateComponents([.year, .month, .day], from: dayStart)
        merged.hour = timeParts.hour
        merged.minute = timeParts.minute
        merged.second = timeParts.second ?? 0
        return calendar.date(from: merged) ?? defaultTime
    }

    static func makeDurationPickerDate(minutes: Int) -> Date {
        let clamped = max(1, minutes)
        let hours = clamped / 60
        let remainder = clamped % 60
        let calendar = Calendar.current
        let anchor = calendar.startOfDay(for: Date())
        return calendar.date(
            bySettingHour: hours,
            minute: remainder,
            second: 0,
            of: anchor
        ) ?? anchor
    }

    static func durationMinutes(from pickerDate: Date) -> Int {
        let calendar = Calendar.current
        let hours = calendar.component(.hour, from: pickerDate)
        let minutes = calendar.component(.minute, from: pickerDate)
        return max(1, hours * 60 + minutes)
    }

    func resolvedBackgroundColorHex() -> String? {
        guard let raw = selectedBackgroundHex?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.isEmpty == false else {
            return nil
        }
        return raw.uppercased()
    }

    func resolvedLocationData() -> FamilyTask.LocationData? {
        let trimmed = locationName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        return FamilyTask.LocationData(name: trimmed, address: nil, latitude: nil, longitude: nil)
    }

    func resolvedEmergencyPhoneForPayload() -> String? {
        let collapsed = emergencyPhone.filter { character in
            character.isWhitespace == false && character.isNewline == false
        }
        return collapsed.isEmpty ? nil : collapsed
    }

    /// 「所有人」写入 `nil`；否则写入所选 membership id 列表。
    var resolvedInvolvedMemberIds: [UUID]? {
        if selectedAssigneeIds.isEmpty {
            return nil
        }
        return Array(selectedAssigneeIds)
    }

    /// 「为了谁」未选具体档案时写入 `nil`；否则写入 `family_profiles.id` 列表（`tasks.target_profile_ids`）。
    var resolvedTargetProfileIds: [UUID]? {
        if selectedTargetProfileIds.isEmpty {
            return nil
        }
        return Array(selectedTargetProfileIds)
    }

    var normalizedNote: String? {
        let value = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    var normalizedFinanceDetailNote: String? {
        let value = financeDetailNote.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// 表上仅 `description` 一列时，将「更多细节」与「财务详细说明」合并写入。
    var mergedDescriptionForPayload: String? {
        let a = normalizedNote
        let b = normalizedFinanceDetailNote
        switch (a, b) {
        case (nil, nil):
            return nil
        case (let x?, nil):
            return x
        case (nil, let y?):
            return y
        case (let x?, let y?):
            return "\(x)\n\n\(y)"
        }
    }

    var estimatedCostMinorUnits: Int? {
        let t = costInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.isEmpty == false else { return nil }
        guard let value = Double(t) else { return nil }
        return Int((value * 100).rounded())
    }

    var estimatedCostMajorUnits: Decimal? {
        let t = costInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.isEmpty == false else { return nil }
        return Decimal(string: t)
    }

    static func normalizedDecimalInput(_ raw: String) -> String {
        var output = ""
        var sawDot = false
        for ch in raw {
            if ("0" ... "9").contains(ch) {
                output.append(ch)
            } else if ch == "." || ch == "," {
                if sawDot == false {
                    output.append(".")
                    sawDot = true
                }
            }
        }
        return output
    }

    /// 插入成功后用于本地闹钟同步（字段与写入 payload 一致）。
    func familyTaskFromInsertPayload(_ payload: TaskInsertPayload) -> FamilyTask? {
        guard let creatorUUID = UUID(uuidString: payload.creatorId) else { return nil }
        guard let status = TaskStatus(rawValue: payload.status) else { return nil }
        let priority = TaskPriority(rawValue: payload.priority) ?? .normal
        return FamilyTask(
            id: payload.id,
            householdId: payload.householdId,
            creatorId: creatorUUID,
            parentTaskId: payload.parentTaskId,
            groupId: payload.groupId,
            originalDueDate: nil,
            involvedMemberIds: payload.involvedMemberIds,
            targetProfileId: nil,
            targetProfileIds: payload.targetProfileIds,
            targetSubject: nil,
            title: payload.title,
            description: payload.description,
            originalPrompt: nil,
            attachmentUrls: nil,
            externalContacts: nil,
            locationData: payload.locationData,
            geofence: payload.geofence,
            completionLocation: nil,
            externalSyncRefs: nil,
            alarmSetBy: nil,
            status: status,
            priority: priority,
            taskType: payload.taskType,
            dueDate: payload.dueDate,
            endDatetime: payload.endDatetime,
            durationMinutes: payload.durationMinutes,
            isAllDay: payload.isAllDay,
            timezone: payload.timezone,
            recurrenceRule: payload.recurrenceRule,
            recurrenceEndDate: payload.recurrenceEndDate,
            issue: nil,
            recurrenceInterval: payload.recurrenceInterval,
            reminderOffsets: payload.reminderOffsets,
            estimatedCost: payload.estimatedCost,
            backgroundColor: payload.backgroundColor,
            emergencyPhone: payload.emergencyPhone,
            createdAt: payload.createdAt,
            updatedAt: payload.updatedAt,
            updatedBy: UUID(uuidString: payload.updatedBy)
        )
    }
}

// MARK: - Delete confirm alert

private struct EditFormDeleteConfirmAlertModifier: ViewModifier {
    @Binding var isPresented: Bool
    let hasSeriesGrouping: Bool
    let onDeleteSingle: () -> Void
    let onDeleteThisAndFuture: () -> Void

    func body(content: Content) -> some View {
        content.alert(L10n.Schedule.deleteTask, isPresented: $isPresented) {
            Button(L10n.Schedule.deleteThisTaskOnly, role: .destructive, action: onDeleteSingle)
            if hasSeriesGrouping {
                Button(L10n.Schedule.deleteThisTaskAndLater, role: .destructive, action: onDeleteThisAndFuture)
            }
            Button(L10n.Common.cancel, role: .cancel) {}
        } message: {
            if hasSeriesGrouping {
                Text(L10n.Common.pleaseSelectAScopeToDelete.localized)
            } else {
                Text(L10n.Common.thisActionCannotBeUndone2.localized)
            }
        }
    }
}

#Preview {
    EditTaskView(formMode: .scheduled)
        .environmentObject(AppRouter())
}
