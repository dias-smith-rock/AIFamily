import Foundation

/// 限制长时间 `await`，避免 SwiftUI `.refreshable` 因网络挂起一直转圈。
enum AsyncTimeout {
    @MainActor
    static func bounded(
        seconds: TimeInterval,
        operation: @MainActor @escaping () async -> Void
    ) async {
        let nanoseconds = UInt64(max(0.5, seconds) * 1_000_000_000)
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { @MainActor in
                await operation()
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: nanoseconds)
                return false
            }
            let finishedInTime = await group.next() ?? false
            group.cancelAll()
            #if DEBUG
            if finishedInTime == false {
                print("[AsyncTimeout] operation timed out after \(seconds)s")
            }
            #endif
        }
    }
}
