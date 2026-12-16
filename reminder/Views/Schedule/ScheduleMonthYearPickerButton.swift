import SwiftUI

/// 打开月历的月份按钮。日视图周条用纯文字，其它视图用胶囊。
struct ScheduleMonthYearPickerButton: View {
    let title: String
    var showsBackground: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(AppTheme.ColorToken.accent)
            .padding(.horizontal, showsBackground ? 14 : 2)
            .padding(.vertical, showsBackground ? 10 : 4)
            .background {
                if showsBackground {
                    Capsule().fill(AppTheme.ColorToken.surfaceMuted)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
    }
}
