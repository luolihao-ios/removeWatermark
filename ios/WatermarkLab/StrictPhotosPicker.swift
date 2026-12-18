import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

enum StrictMediaFilter {
    case videosOnly
    case imagesOnly
}

#if canImport(UIKit)
import UIKit

/// 基于 UIKit PHPickerViewController 的严格媒体选择器：
/// - videosOnly：相册中仅展示视频（不显示照片）
/// - imagesOnly：相册中仅展示图片（不显示视频）
struct StrictPhotosPickerSheet: UIViewControllerRepresentable {
    let filter: StrictMediaFilter
    var onStartLoading: (() -> Void)?
    var onVideoPicked: ((URL) -> Void)?
    var onImagePicked: ((Data) -> Void)?
    var onError: (String) -> Void
    var onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current
        switch filter {
        case .videosOnly:
            config.filter = .videos
        case .imagesOnly:
            config.filter = .all(of: [.images, .not(.videos)])
        }
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: StrictPhotosPickerSheet

        init(_ parent: StrictPhotosPickerSheet) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.onDismiss()
            guard let first = results.first else { return }
            let provider = first.itemProvider

            switch parent.filter {
            case .videosOnly:
                let typeId: String
                if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                    typeId = UTType.movie.identifier
                } else if provider.hasItemConformingToTypeIdentifier(UTType.mpeg4Movie.identifier) {
                    typeId = UTType.mpeg4Movie.identifier
                } else if provider.hasItemConformingToTypeIdentifier(UTType.quickTimeMovie.identifier) {
                    typeId = UTType.quickTimeMovie.identifier
                } else {
                    DispatchQueue.main.async {
                        self.parent.onError("请选择相册中的视频文件。")
                    }
                    return
                }

                DispatchQueue.main.async {
                    self.parent.onStartLoading?()
                }
                provider.loadFileRepresentation(forTypeIdentifier: typeId) { url, error in
                    if let error {
                        DispatchQueue.main.async {
                            self.parent.onError("读取相册视频失败：\(error.localizedDescription)")
                        }
                        return
                    }
                    guard let url else {
                        DispatchQueue.main.async {
                            self.parent.onError("无法从相册读取该视频。")
                        }
                        return
                    }
                    let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
                    let dst = FileManager.default.temporaryDirectory
                        .appendingPathComponent("picked-\(UUID().uuidString)")
                        .appendingPathExtension(ext)
                    do {
                        try FileManager.default.copyItem(at: url, to: dst)
                        DispatchQueue.main.async {
                            self.parent.onVideoPicked?(dst)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.parent.onError("读取相册视频失败：\(error.localizedDescription)")
                        }
                    }
                }

            case .imagesOnly:
                guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
                    DispatchQueue.main.async {
                        self.parent.onError("请选择相册中的图片文件。")
                    }
                    return
                }
                DispatchQueue.main.async {
                    self.parent.onStartLoading?()
                }
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                    if let error {
                        DispatchQueue.main.async {
                            self.parent.onError("读取相册图片失败：\(error.localizedDescription)")
                        }
                        return
                    }
                    guard let data, !data.isEmpty else {
                        DispatchQueue.main.async {
                            self.parent.onError("无法从相册读取该图片。")
                        }
                        return
                    }
                    DispatchQueue.main.async {
                        self.parent.onImagePicked?(data)
                    }
                }
            }
        }
    }
}
#endif
