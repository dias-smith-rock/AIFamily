import SwiftUI

#if canImport(UIKit)
import UIKit

/// 日视图左右切日跟手容器：用 `UIView.transform` 平移，不写入 SwiftUI `@State` offset。
/// 避免跟手时重建整页时间轴（埋点曾卡在 `daySwipe.began`）。
struct DaySwipeFollowContainer<Content: View>: UIViewControllerRepresentable {
    var maxDragOffset: CGFloat = 96
    var dampening: CGFloat = 0.55
    var commitThreshold: CGFloat = 50
    var onCommitDayDelta: (Int) -> Void
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> ContainerController {
        let controller = ContainerController(
            rootView: content(),
            coordinator: context.coordinator
        )
        context.coordinator.container = controller
        return controller
    }

    func updateUIViewController(_ controller: ContainerController, context: Context) {
        context.coordinator.parent = self
        // 拖动跟手中不要刷新 rootView，避免把 transform 冲掉或触发大图重建。
        guard controller.isFollowDragging == false else { return }
        controller.hosting.rootView = content()
    }

    final class Coordinator {
        var parent: DaySwipeFollowContainer
        weak var container: ContainerController?

        init(parent: DaySwipeFollowContainer) {
            self.parent = parent
        }
    }

    final class ContainerController: UIViewController, UIGestureRecognizerDelegate {
        let hosting: UIHostingController<Content>
        private weak var coordinator: Coordinator?
        private var panRecognizer: UIPanGestureRecognizer?
        private(set) var isFollowDragging = false
        private var scrollViewsDisabledDuringDrag: [UIScrollView] = []

        init(rootView: Content, coordinator: Coordinator) {
            self.hosting = UIHostingController(rootView: rootView)
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            return nil
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.clipsToBounds = true

            hosting.view.backgroundColor = .clear
            if #available(iOS 16.4, *) {
                hosting.safeAreaRegions = []
            }
            addChild(hosting)
            view.addSubview(hosting.view)
            hosting.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
                hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
            hosting.didMove(toParent: self)

            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = false
            pan.maximumNumberOfTouches = 1
            view.addGestureRecognizer(pan)
            panRecognizer = pan
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: view)
            // 明显偏横向才接手，纵滑留给内部 ScrollView。
            return abs(velocity.x) > abs(velocity.y) * 1.2 && abs(velocity.x) > 40
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // 未 begin 前可与内部纵滑共存；begin 后我们会关掉内部 scroll。
            true
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            let parent = coordinator?.parent
            let maxOffset = parent?.maxDragOffset ?? 96
            let dampening = parent?.dampening ?? 0.55
            let threshold = parent?.commitThreshold ?? 50
            let translation = pan.translation(in: view)

            switch pan.state {
            case .began:
                isFollowDragging = true
                disableNestedScrolling()
                Task { @MainActor in
                    ScheduleFreezeProbe.log("daySwipe.began", [
                        "dx": String(format: "%.1f", translation.x),
                        "dy": String(format: "%.1f", translation.y),
                        "note": "uikitTransform",
                    ])
                }
            case .changed:
                let x = max(-maxOffset, min(maxOffset, translation.x * dampening))
                hosting.view.transform = CGAffineTransform(translationX: x, y: 0)
            case .ended, .cancelled, .failed:
                let velocityX = pan.velocity(in: view).x
                let predicted = translation.x + velocityX * 0.18
                let effective = abs(predicted) > abs(translation.x) ? predicted : translation.x
                let action: String
                let delta: Int?
                if effective > threshold {
                    delta = -1
                    action = "prevDay"
                } else if effective < -threshold {
                    delta = 1
                    action = "nextDay"
                } else {
                    delta = nil
                    action = "cancel"
                }
                Task { @MainActor in
                    ScheduleFreezeProbe.log("daySwipe.ended", [
                        "dx": String(format: "%.1f", translation.x),
                        "effective": String(format: "%.1f", effective),
                        "action": action,
                        "note": "uikitTransform",
                    ])
                }
                UIView.animate(
                    withDuration: 0.28,
                    delay: 0,
                    usingSpringWithDamping: 0.88,
                    initialSpringVelocity: 0.2,
                    options: [.curveEaseOut, .allowUserInteraction]
                ) {
                    self.hosting.view.transform = .identity
                } completion: { _ in
                    self.isFollowDragging = false
                    self.restoreNestedScrolling()
                    if let delta {
                        let commit = self.coordinator?.parent.onCommitDayDelta
                        Task { @MainActor in
                            commit?(delta)
                        }
                    }
                }
            default:
                break
            }
        }

        private func disableNestedScrolling() {
            restoreNestedScrolling()
            var stack: [UIView] = [hosting.view]
            while let node = stack.popLast() {
                if let scroll = node as? UIScrollView {
                    if scroll.isScrollEnabled {
                        scroll.isScrollEnabled = false
                        scrollViewsDisabledDuringDrag.append(scroll)
                    }
                }
                stack.append(contentsOf: node.subviews)
            }
        }

        private func restoreNestedScrolling() {
            for scroll in scrollViewsDisabledDuringDrag {
                scroll.isScrollEnabled = true
            }
            scrollViewsDisabledDuringDrag.removeAll(keepingCapacity: true)
        }
    }
}
#endif
