import Combine
import Foundation
import Kingfisher

@MainActor
final class TaskDetailViewModel: ObservableObject {
    @Published private(set) var attachments: [TaskAttachment] = []

    /// 先展示本地缓存，再静默拉网更新；缩略图由 Kingfisher 磁盘缓存承接。
    func loadAttachments(taskId: UUID) async {
        if let cached = await TaskAttachmentLocalCache.load(taskId: taskId) {
            attachments = cached
            TaskAttachmentImageLoading.prefetchThumbnails(for: cached)
            #if DEBUG
            print("[TaskDetailViewModel] cache hit \(cached.count) attachment(s) for task \(taskId.uuidString)")
            #endif
        }

        do {
            let remote = try await TaskAttachmentSupabaseSupport.fetchRecords(taskId: taskId)
            if attachments != remote {
                attachments = remote
            }
            TaskAttachmentLocalCache.save(remote, for: taskId)
            TaskAttachmentImageLoading.prefetchThumbnails(for: remote)
            #if DEBUG
            print("[TaskDetailViewModel] network loaded \(remote.count) attachment(s) for task \(taskId.uuidString)")
            #endif
        } catch {
            if attachments.isEmpty {
                attachments = []
            }
            #if DEBUG
            print("[TaskDetailViewModel] load attachments failed taskId=\(taskId.uuidString) error=\(error)")
            #endif
        }
    }
}
