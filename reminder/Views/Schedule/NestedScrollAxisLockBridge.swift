import SwiftUI

#if canImport(UIKit)
import UIKit

/// 按绑定即时开关附近纵向 `UIScrollView`（切日横滑锁定后禁用列表滚动）。
struct VerticalScrollEnableBridge: UIViewRepresentable {
    var isEnabled: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let enabled = isEnabled
        DispatchQueue.main.async {
            for scroll in Self.verticalScrollViews(near: uiView) {
                if scroll.isScrollEnabled != enabled {
                    scroll.isScrollEnabled = enabled
                }
            }
        }
    }

    private static func verticalScrollViews(near anchor: UIView) -> [UIScrollView] {
        var container: UIView = anchor
        var hops = 0
        while let parent = container.superview, hops < 10 {
            container = parent
            hops += 1
            if container.bounds.height > 200 { break }
        }
        var result: [UIScrollView] = []
        var stack: [UIView] = [container]
        while let node = stack.popLast() {
            if let scroll = node as? UIScrollView,
               scroll.isPagingEnabled == false,
               scroll.contentSize.height > scroll.bounds.height + 1 {
                result.append(scroll)
            }
            stack.append(contentsOf: node.subviews)
        }
        return result
    }
}

/// 同一手指拖动里，嵌套的横向分页 / 纵向列表只认最先成立的轴向。
/// 斜向滑动时锁定后会把另一轴向的 `contentOffset` 钉回手势起点。
struct NestedScrollAxisLockBridge: UIViewRepresentable {
    var minimumMovement: CGFloat = 10

    func makeCoordinator() -> Coordinator {
        Coordinator(minimumMovement: minimumMovement)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.minimumMovement = minimumMovement
        DispatchQueue.main.async {
            context.coordinator.attach(near: uiView)
        }
    }

    final class Coordinator: NSObject {
        var minimumMovement: CGFloat
        private enum Axis {
            case horizontal
            case vertical
        }

        private var lockedAxis: Axis?
        private var observedScrolls = NSHashTable<UIScrollView>.weakObjects()
        private var startOffsets: [ObjectIdentifier: CGPoint] = [:]
        private var isClamping = false
        private var attachedTargets = NSHashTable<UIScrollView>.weakObjects()

        init(minimumMovement: CGFloat) {
            self.minimumMovement = minimumMovement
        }

        func attach(near anchor: UIView) {
            let scrolls = Self.collectScrollViews(near: anchor)
            observedScrolls.removeAllObjects()
            for scroll in scrolls {
                observedScrolls.add(scroll)
                scroll.isDirectionalLockEnabled = true
                guard attachedTargets.contains(scroll) == false else { continue }
                attachedTargets.add(scroll)
                scroll.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
            }
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let active = gesture.view as? UIScrollView else { return }
            let scrolls = observedScrolls.allObjects
            switch gesture.state {
            case .began:
                lockedAxis = nil
                startOffsets = Dictionary(uniqueKeysWithValues: scrolls.map {
                    (ObjectIdentifier($0), $0.contentOffset)
                })
                if startOffsets[ObjectIdentifier(active)] == nil {
                    startOffsets[ObjectIdentifier(active)] = active.contentOffset
                }
            case .changed:
                let translation = gesture.translation(in: active)
                if lockedAxis == nil {
                    let absX = abs(translation.x)
                    let absY = abs(translation.y)
                    guard max(absX, absY) >= minimumMovement else { return }
                    lockedAxis = absX > absY ? .horizontal : .vertical
                }
                clampOtherAxis(scrolls: scrolls)
            case .ended, .cancelled, .failed:
                lockedAxis = nil
                startOffsets.removeAll(keepingCapacity: true)
            default:
                break
            }
        }

        private func clampOtherAxis(scrolls: [UIScrollView]) {
            guard let lockedAxis, isClamping == false else { return }
            isClamping = true
            defer { isClamping = false }

            for scroll in scrolls {
                guard let start = startOffsets[ObjectIdentifier(scroll)] else { continue }
                switch lockedAxis {
                case .horizontal:
                    guard Self.canScrollVertically(scroll) else { continue }
                    guard abs(scroll.contentOffset.y - start.y) > 0.5 else { continue }
                    scroll.setContentOffset(
                        CGPoint(x: scroll.contentOffset.x, y: start.y),
                        animated: false
                    )
                case .vertical:
                    guard Self.canScrollHorizontally(scroll) else { continue }
                    guard abs(scroll.contentOffset.x - start.x) > 0.5 else { continue }
                    scroll.setContentOffset(
                        CGPoint(x: start.x, y: scroll.contentOffset.y),
                        animated: false
                    )
                }
            }
        }

        private static func canScrollHorizontally(_ scroll: UIScrollView) -> Bool {
            scroll.contentSize.width > scroll.bounds.width + 1
        }

        private static func canScrollVertically(_ scroll: UIScrollView) -> Bool {
            scroll.contentSize.height > scroll.bounds.height + 1
        }

        /// 从 background 锚点向上找到日程容器，再收集其下所有 `UIScrollView`。
        private static func collectScrollViews(near anchor: UIView) -> [UIScrollView] {
            var container: UIView = anchor
            var hops = 0
            while let parent = container.superview, hops < 12 {
                container = parent
                hops += 1
                if container.bounds.width > 200, container.bounds.height > 240 {
                    break
                }
            }

            var result: [UIScrollView] = []
            var stack: [UIView] = [container]
            while let node = stack.popLast() {
                if let scroll = node as? UIScrollView {
                    result.append(scroll)
                }
                stack.append(contentsOf: node.subviews)
            }
            return result
        }
    }
}
#endif
