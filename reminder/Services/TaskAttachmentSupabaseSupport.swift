import Foundation
import UIKit

#if canImport(Supabase)
import Supabase
#endif

enum TaskAttachmentSupabaseSupport {
    static let bucket = "task_attachments"
    static let mimeType = "image/jpeg"

    private static let tableSelectColumns = """
        id,\
        task_id,\
        file_url,\
        file_type,\
        file_size_bytes,\
        created_by,\
        created_at
        """

    struct UploadedFile: Sendable, Equatable {
        var fileUrl: String
        var fileSizeBytes: Int64
        var fileType: String
    }

    /// 并发上传 JPEG 至 `task_attachments` 桶。
    @MainActor
    static func uploadImages(
        _ images: [UIImage],
        householdId: UUID,
        usePremiumQuality: Bool = false
    ) async throws -> [UploadedFile] {
        let payloads = images.compactMap { image -> Data? in
            if usePremiumQuality {
                return CameraImageCompression.compressForUploadPremium(image)
            }
            return CameraImageCompression.compressForUpload(image)
        }
        guard payloads.count == images.count else {
            throw TaskAttachmentSupabaseError.imageEncodingFailed
        }
        return try await uploadJPEGData(payloads, householdId: householdId)
    }

    /// 直接上传已编码 JPEG（用于 AI 识图等已压缩的裁剪图，避免重新编码）。
    @MainActor
    static func uploadJPEGData(_ payloads: [Data], householdId: UUID) async throws -> [UploadedFile] {
        guard payloads.isEmpty == false else { return [] }

        #if canImport(Supabase)
        let client = SupabaseManager.shared.client
        let session = try await client.auth.session
        let userFolder = session.user.id.uuidString.lowercased()
        let householdFolder = householdId.uuidString.lowercased()

        return try await withThrowingTaskGroup(of: UploadedFile.self) { group in
            for data in payloads {
                group.addTask {
                    try await uploadSingleJPEG(
                        data: data,
                        client: client,
                        userFolder: userFolder,
                        householdFolder: householdFolder
                    )
                }
            }

            var uploads: [UploadedFile] = []
            uploads.reserveCapacity(payloads.count)
            for try await upload in group {
                uploads.append(upload)
            }
            return uploads
        }
        #else
        _ = payloads
        _ = householdId
        return []
        #endif
    }

    #if canImport(Supabase)
    private static func uploadSingleJPEG(
        data: Data,
        client: SupabaseClient,
        userFolder: String,
        householdFolder: String
    ) async throws -> UploadedFile {
        let fileName = "\(UUID().uuidString).jpg"
        let candidatePaths = [
            "\(userFolder)/\(fileName)",
            "\(householdFolder)/\(fileName)",
            fileName,
        ]

        var lastError: Error?
        for path in candidatePaths {
            do {
                _ = try await client.storage
                    .from(bucket)
                    .upload(
                        path,
                        data: data,
                        options: FileOptions(contentType: mimeType, upsert: false)
                    )
                let url = try client.storage
                    .from(bucket)
                    .getPublicURL(path: path)
                    .absoluteString
                return UploadedFile(
                    fileUrl: url,
                    fileSizeBytes: Int64(data.count),
                    fileType: mimeType
                )
            } catch {
                lastError = error
                #if DEBUG
                print("[TaskAttachmentUpload] failed path=\(path) error=\(error.localizedDescription)")
                #endif
            }
        }

        throw lastError ?? TaskAttachmentSupabaseError.uploadFailed
    }
    #endif

    @MainActor
    static func fetchRecords(taskId: UUID) async throws -> [TaskAttachment] {
        #if canImport(Supabase)
        let rows: [TaskAttachment] = try await SupabaseManager.shared.client
            .from("task_attachments")
            .select(tableSelectColumns)
            .eq("task_id", value: taskId.uuidString)
            .order("created_at", ascending: true)
            .execute()
            .value
        TaskAttachmentLocalCache.save(rows, for: taskId)
        return rows
        #else
        _ = taskId
        throw TaskAttachmentSupabaseError.sdkUnavailable
        #endif
    }

    /// 批量查询哪些任务在 `task_attachments` 中有记录（列表卡片角标用）。
    @MainActor
    static func fetchTaskIDsHavingAttachments(taskIDs: [UUID]) async throws -> Set<UUID> {
        let uniqueIDs = Array(Set(taskIDs))
        guard uniqueIDs.isEmpty == false else { return [] }

        #if canImport(Supabase)
        /// 与 `SupabaseCodec.makeDecoder()` 的 `convertFromSnakeCase` 一致：勿写 `= "task_id"`。
        struct TaskIDRow: Decodable {
            let taskId: UUID
        }

        var result = Set<UUID>()
        // PostgREST `in` 过长时分批，避免 URL 限制。
        let chunkSize = 80
        var start = 0
        while start < uniqueIDs.count {
            let end = min(start + chunkSize, uniqueIDs.count)
            let chunk = Array(uniqueIDs[start..<end]).map { $0.uuidString.lowercased() }
            let rawResponse = try await SupabaseManager.shared.client
                .from("task_attachments")
                .select("task_id")
                .in("task_id", values: chunk)
                .execute()
            let rows = try SupabaseCodec.makeDecoder().decode([TaskIDRow].self, from: rawResponse.data)
            for row in rows {
                result.insert(row.taskId)
            }
            start = end
        }
        return result
        #else
        _ = uniqueIDs
        throw TaskAttachmentSupabaseError.sdkUnavailable
        #endif
    }

    @MainActor
    static func deleteRecords(ids: [UUID], invalidateTaskIds: [UUID] = []) async throws {
        guard ids.isEmpty == false else { return }

        #if canImport(Supabase)
        let idStrings = ids.map { $0.uuidString.lowercased() }
        try await SupabaseManager.shared.client
            .from("task_attachments")
            .delete()
            .in("id", values: idStrings)
            .execute()
        TaskAttachmentLocalCache.remove(taskIds: invalidateTaskIds)
        #else
        _ = ids
        _ = invalidateTaskIds
        throw TaskAttachmentSupabaseError.sdkUnavailable
        #endif
    }

    @MainActor
    static func insertRecords(taskId: UUID, uploads: [UploadedFile]) async throws {
        try await insertRecords(taskIds: [taskId], uploads: uploads)
    }

    /// 将同一批附件（共享 `file_url`，不重复上传）关联到多个任务。
    @MainActor
    static func insertRecords(taskIds: [UUID], uploads: [UploadedFile]) async throws {
        let uniqueTaskIds = Array(Set(taskIds))
        guard uniqueTaskIds.isEmpty == false, uploads.isEmpty == false else { return }

        #if canImport(Supabase)
        var rows: [TaskAttachmentInsertRow] = []
        rows.reserveCapacity(uniqueTaskIds.count * uploads.count)
        for taskId in uniqueTaskIds {
            for upload in uploads {
                rows.append(
                    TaskAttachmentInsertRow(
                        taskId: taskId,
                        fileUrl: upload.fileUrl,
                        fileType: upload.fileType,
                        fileSizeBytes: upload.fileSizeBytes
                    )
                )
            }
        }
        print("👉 准备向 task_attachments 插入 \(rows.count) 条数据...")
        print("👉 关联的 Task IDs 为: \(uniqueTaskIds.map(\.uuidString).joined(separator: ", "))")

        do {
            _ = try await SupabaseManager.shared.client
                .from("task_attachments")
                .insert(rows)
                .execute()
            // 写入后清本地元数据，下次打开详情会拉最新列表。
            TaskAttachmentLocalCache.remove(taskIds: uniqueTaskIds)
            print("✅ 附件记录写入数据库成功！")
        } catch {
            print("❌ 附件表写入彻底失败，报错详情: \(error)")
            print("❌ 报错数据的具体内容: \(rows)")
            throw error
        }
        #else
        _ = uniqueTaskIds
        _ = uploads
        throw TaskAttachmentSupabaseError.sdkUnavailable
        #endif
    }

    /// 兼容仅 URL 列表的写入（无 `file_size_bytes`）。
    @MainActor
    static func insertRecords(taskId: UUID, fileURLs: [String]) async throws {
        let uploads = fileURLs.map {
            UploadedFile(fileUrl: $0, fileSizeBytes: 0, fileType: mimeType)
        }
        try await insertRecords(taskId: taskId, uploads: uploads)
    }

    /// 将源任务附件按 `file_url` 复制到目标任务（跳过目标上已有相同 URL）。
    @MainActor
    static func cloneAttachments(from sourceTaskId: UUID, to targetTaskIds: [UUID]) async throws {
        let uniqueTargets = Array(Set(targetTaskIds).subtracting([sourceTaskId]))
        guard uniqueTargets.isEmpty == false else { return }

        #if canImport(Supabase)
        let sourceAttachments = try await fetchRecords(taskId: sourceTaskId)
        guard sourceAttachments.isEmpty == false else { return }

        let targetIdStrings = uniqueTargets.map { $0.uuidString.lowercased() }
        let existingOnTargets: [TaskAttachment] = try await SupabaseManager.shared.client
            .from("task_attachments")
            .select(tableSelectColumns)
            .in("task_id", values: targetIdStrings)
            .execute()
            .value

        var existingURLsByTask: [UUID: Set<String>] = [:]
        for row in existingOnTargets {
            existingURLsByTask[row.taskId, default: []].insert(row.fileUrl)
        }

        var rows: [TaskAttachmentInsertRow] = []
        for taskId in uniqueTargets {
            let existingURLs = existingURLsByTask[taskId] ?? []
            for attachment in sourceAttachments where existingURLs.contains(attachment.fileUrl) == false {
                rows.append(
                    TaskAttachmentInsertRow(
                        taskId: taskId,
                        fileUrl: attachment.fileUrl,
                        fileType: attachment.fileType,
                        fileSizeBytes: attachment.fileSizeBytes
                    )
                )
            }
        }

        guard rows.isEmpty == false else { return }

        _ = try await SupabaseManager.shared.client
            .from("task_attachments")
            .insert(rows)
            .execute()
        #else
        _ = sourceTaskId
        _ = uniqueTargets
        throw TaskAttachmentSupabaseError.sdkUnavailable
        #endif
    }

    /// 在多个任务上按 `file_url` 删除附件行（用于系列「此及以后」同步删除）。
    @MainActor
    static func deleteRecords(matchingFileURLs fileURLs: [String], fromTaskIds taskIds: [UUID]) async throws {
        let uniqueURLs = Array(Set(fileURLs.filter { $0.isEmpty == false }))
        let uniqueTaskIds = Array(Set(taskIds))
        guard uniqueURLs.isEmpty == false, uniqueTaskIds.isEmpty == false else { return }

        #if canImport(Supabase)
        let taskIdStrings = uniqueTaskIds.map { $0.uuidString.lowercased() }
        try await SupabaseManager.shared.client
            .from("task_attachments")
            .delete()
            .in("task_id", values: taskIdStrings)
            .in("file_url", values: uniqueURLs)
            .execute()
        TaskAttachmentLocalCache.remove(taskIds: uniqueTaskIds)
        #else
        _ = uniqueURLs
        _ = uniqueTaskIds
        throw TaskAttachmentSupabaseError.sdkUnavailable
        #endif
    }

    /// 仅上传并返回公共 URL（不写表）。
    @MainActor
    static func uploadImageURLs(_ images: [UIImage], householdId: UUID) async throws -> [String] {
        try await uploadImages(images, householdId: householdId).map(\.fileUrl)
    }
}

enum TaskAttachmentSupabaseError: LocalizedError {
    case imageEncodingFailed
    case sdkUnavailable
    case taskPayloadAssemblyFailed
    case uploadFailed

    var errorDescription: String? {
        switch self {
        case .imageEncodingFailed:
            return AppLocalized.localizedSync(L10n.Common.imageCompressionFailedPleaseTryAgain)
        case .sdkUnavailable:
            return AppLocalized.localizedSync(L10n.Common.supabaseSdkIsNotAvailableInThisBuild)
        case .taskPayloadAssemblyFailed:
            return AppLocalized.localizedSync(L10n.Schedule.failedToPrepareTaskDataPleaseTryAgain)
        case .uploadFailed:
            return AppLocalized.localizedSync(L10n.Common.attachmentUploadFailedPleaseTryAgainLater)
        }
    }
}
