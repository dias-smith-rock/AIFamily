import SwiftUI
import UIKit

/// 菜单勾选位：选中显示勾，未选中用同尺寸透明图占位，保证标题对齐。
enum MenuSelectionIcon {
    static func image(isSelected: Bool) -> Image {
        if isSelected {
            return Image(systemName: "checkmark")
        }
        return Image(uiImage: clearSlot)
    }

    private static let clearSlot: UIImage = {
        let side: CGFloat = 20
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let image = renderer.image { _ in }
        return image.withRenderingMode(.alwaysOriginal)
    }()
}
