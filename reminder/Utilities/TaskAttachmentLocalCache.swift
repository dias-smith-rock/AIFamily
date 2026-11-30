import Foundation

/// 任务附件元数据本地缓存（`task_attachments` 行），与 Kingfisher 缩略图缓存配合。
enum TaskAttachmentLocalCache {
    static func cacheKey(for taskId: UUID) -> String {
        "task.attachments.\(taskId.uuidString.lowercased())"
    }

    static func load(taskId: UUID) -> [TaskAttachment]? {
        LocalCacheManager.shared.load(forKey: cacheKey(for: taskId))
    }

    static func load(taskId: UUID) async -> [TaskAttachment]? {
        await LocalCacheManager.shared.load(forKey: cacheKey(for: taskId))
    }

    static func save(_ attachments: [TaskAttachment], for taskId: UUID) {
        LocalCacheManager.shared.save(attachments, forKey: cacheKey(for: taskId))
    }

    static func remove(taskId: UUID) {
        LocalCacheManager.shared.remove(forKey: cacheKey(for: taskId))
    }

    static func remove(taskIds: [UUID]) {
        for id in Set(taskIds) {
            remove(taskId: id)
        }
    }
}
