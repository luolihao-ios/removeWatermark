import Foundation
import AVFoundation
import Photos

enum HistoryManager {
    static var resultsFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("处理结果", isDirectory: true)
    }

    static var logsFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("诊断日志", isDirectory: true)
    }

    static func loadHistory() async -> [HistoryItem] {
        let folder = resultsFolder
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        )) ?? []

        var items: [HistoryItem] = []
        for url in urls where url.pathExtension.lowercased() == "mp4" {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
            let date = values?.creationDate ?? values?.contentModificationDate ?? Date.distantPast
            let size = Int64(values?.fileSize ?? 0)
            let durationSeconds = try? await AVURLAsset(url: url).load(.duration).seconds
            let validDuration = (durationSeconds?.isFinite == true && (durationSeconds ?? 0) > 0) ? durationSeconds : nil
            items.append(HistoryItem(
                id: url,
                url: url,
                name: url.lastPathComponent,
                createdAt: date,
                fileSizeBytes: size,
                duration: validDuration
            ))
        }
        return items.sorted { $0.createdAt > $1.createdAt }
    }

    static func totalStorageBytes() -> Int64 {
        folderBytes(resultsFolder) + folderBytes(logsFolder)
    }

    private static func folderBytes(_ folder: URL) -> Int64 {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        )) ?? []
        var total: Int64 = 0
        for url in urls {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }

    static func deleteItem(_ item: HistoryItem) {
        try? FileManager.default.removeItem(at: item.url)
    }

    static func clearAllResultsAndLogs() {
        for folder in [resultsFolder, logsFolder] {
            let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    static func saveVideoToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw RepairError.message("没有相册写入权限，请在系统设置 → 净帧验证版中开启“添加照片”权限。")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
