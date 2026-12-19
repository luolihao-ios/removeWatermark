import SwiftUI
import Photos
import PhotosUI
import UniformTypeIdentifiers

struct ImageEraserView: View {
    @ObservedObject var model: VideoEditorModel

    @State private var photoItem: PhotosPickerItem?
    @State private var showImageAlbumPicker = false
    @State private var isLoadingPickedImage = false
    @State private var importingFile = false
    @State private var originalImage: PlatformImage?
    @State private var originalData: Data?
    @State private var resultImage: PlatformImage?
    @State private var resultData: Data?

    @State private var eraseScene: ImageEraseScene = .selectedArea
    @State private var selectionBox: CGRect = CGRect(x: 0.62, y: 0.04, width: 0.34, height: 0.14)
    @State private var dragStart: CGPoint?
    @State private var isHoldingOriginal = false

    @State private var isRunning = false
    @State private var statusText = "选图后可直接框选图标、Logo、水印或路人，3~5 秒同步无痕出图"
    @State private var isSaving = false
    @State private var savedToPhotos = false
    @State private var localError: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let displayImg = (isHoldingOriginal ? originalImage : (resultImage ?? originalImage)) {
                    imageCanvasCard(displayImg)
                    modeControlsCard
                    actionSection
                } else {
                    emptyImportCard
                }
            }
            .padding()
        }
        .background(Color.platformGroupedBackground)
        .navigationTitle("图片消除")
        .inlineNavigationTitleIfSupported()
        .toolbar {
            ToolbarItemGroup(placement: .platformTrailing) {
                if originalImage != nil && !isRunning {
                    Button {
                        showImageAlbumPicker = true
                    } label: {
                        Image(systemName: "photo.badge.plus")
                    }
                    .accessibilityLabel("更换图片")
                }
                Button {
                    if !VideoEditorModel.unlimitedBetaMode {
                        model.showPaywall = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                        if VideoEditorModel.unlimitedBetaMode {
                            Text("内测不限")
                        } else {
                            Text("\(model.wallet?.creditsBalance ?? 10)").monospacedDigit()
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.pink.opacity(0.15), in: Capsule())
                }
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.image], allowsMultipleSelection: false) { res in
            switch res {
            case .success(let urls):
                guard let url = urls.first else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                if let raw = try? Data(contentsOf: url) {
                    loadImageBytes(raw)
                } else {
                    localError = "无法读取所选图片文件。"
                }
            case .failure(let err):
                localError = err.localizedDescription
            }
        }
        #if canImport(UIKit)
        .sheet(isPresented: $showImageAlbumPicker) {
            StrictPhotosPickerSheet(
                filter: .imagesOnly,
                onStartLoading: { isLoadingPickedImage = true },
                onImagePicked: { raw in
                    isLoadingPickedImage = false
                    loadImageBytes(raw)
                },
                onError: { msg in
                    isLoadingPickedImage = false
                    localError = msg
                },
                onDismiss: { showImageAlbumPicker = false }
            )
            .ignoresSafeArea()
        }
        #else
        .photosPicker(
            isPresented: $showImageAlbumPicker,
            selection: $photoItem,
            matching: .all(of: [.images, .not(.videos)]),
            photoLibrary: .shared()
        )
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            isLoadingPickedImage = true
            Task {
                defer { isLoadingPickedImage = false }
                do {
                    guard let raw = try await item.loadTransferable(type: Data.self) else {
                        throw RepairError.message("无法从相册读取图片。")
                    }
                    loadImageBytes(raw)
                } catch {
                    localError = error.localizedDescription
                }
                photoItem = nil
            }
        }
        #endif
        .alert("提示", isPresented: Binding(get: { localError != nil }, set: { if !$0 { localError = nil } })) {
            Button("知道了") { localError = nil }
        } message: {
            Text(localError ?? "")
        }
    }

    private var emptyImportCard: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: AIToolID.eraseImage.iconName)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(Color.pink.gradient, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI 图片无痕消除")
                            .font(.headline)
                        Text(VideoEditorModel.unlimitedBetaMode
                             ? "支持框选任意区域去除图形 Logo、水印、路人或杂物（测试版不限点数，秒出图）"
                             : "支持框选任意区域去除图形 Logo、水印、路人或杂物（2 点/张，秒出图）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.background, in: RoundedRectangle(cornerRadius: 16))

            VStack(spacing: 12) {
                Button {
                    showImageAlbumPicker = true
                } label: {
                    Label("从相册选择图片", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)

                Button {
                    importingFile = true
                } label: {
                    Label("从“文件”导入图片", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)

                if isLoadingPickedImage {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在读取相册图片…").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(isLoadingPickedImage)
        }
    }

    private func imageCanvasCard(_ img: PlatformImage) -> some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let imgSize = imagePixelSize(img)
                let fitted = aspectFitRect(imageSize: imgSize, in: geo.size)
                ZStack {
                    Color.black.opacity(0.92)
                    Image(platformImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)

                    if resultImage == nil && eraseScene == .selectedArea {
                        let boxRect = CGRect(
                            x: fitted.minX + selectionBox.minX * fitted.width,
                            y: fitted.minY + selectionBox.minY * fitted.height,
                            width: selectionBox.width * fitted.width,
                            height: selectionBox.height * fitted.height
                        )
                        Rectangle()
                            .fill(Color.pink.opacity(0.24))
                            .overlay(Rectangle().stroke(Color.pink, lineWidth: 2))
                            .frame(width: max(8, boxRect.width), height: max(8, boxRect.height))
                            .position(x: boxRect.midX, y: boxRect.midY)
                            .allowsHitTesting(false)
                    }

                    if resultImage != nil {
                        VStack {
                            HStack {
                                Text(isHoldingOriginal ? "原图" : "消除后")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(.black.opacity(0.65), in: Capsule())
                                Spacer()
                            }
                            Spacer()
                        }
                        .padding(10)
                        .allowsHitTesting(false)
                    }

                    if !isRunning {
                        VStack {
                            HStack {
                                Spacer()
                                Button {
                                    clearCurrentImage()
                                } label: {
                                    Label("删除", systemImage: "xmark.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(.black.opacity(0.68), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("删除当前图片")
                            }
                            Spacer()
                        }
                        .padding(10)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            guard resultImage == nil && eraseScene == .selectedArea else { return }
                            let start = dragStart ?? value.startLocation
                            if dragStart == nil { dragStart = start }
                            let nx1 = (min(start.x, value.location.x) - fitted.minX) / max(1, fitted.width)
                            let ny1 = (min(start.y, value.location.y) - fitted.minY) / max(1, fitted.height)
                            let nx2 = (max(start.x, value.location.x) - fitted.minX) / max(1, fitted.width)
                            let ny2 = (max(start.y, value.location.y) - fitted.minY) / max(1, fitted.height)
                            let cx1 = max(0, min(0.95, nx1))
                            let cy1 = max(0, min(0.95, ny1))
                            let cx2 = max(cx1 + 0.04, min(1, nx2))
                            let cy2 = max(cy1 + 0.04, min(1, ny2))
                            selectionBox = CGRect(x: cx1, y: cy1, width: cx2 - cx1, height: cy2 - cy1)
                        }
                        .onEnded { _ in
                            dragStart = nil
                        }
                )
            }
            .frame(height: 360)
            .clipShape(RoundedRectangle(cornerRadius: 14))

            if resultImage != nil {
                HStack {
                    Button {
                        isHoldingOriginal.toggle()
                    } label: {
                        Label(isHoldingOriginal ? "切换回消除后" : "切换看原图对比", systemImage: "eye")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Button {
                        // 允许基于消除后的图继续二次框选消除！
                        if let resImg = resultImage, let resBytes = resultData {
                            originalImage = resImg
                            originalData = resBytes
                            resultImage = nil
                            resultData = nil
                            savedToPhotos = false
                            statusText = "已载入上一轮结果，可继续框选擦除其他位置"
                        }
                    } label: {
                        Label("继续精修下一处", systemImage: "wand.and.stars")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if eraseScene == .selectedArea {
                Text("在图片上直接拖动手指即可框选任意图标、水印或路人")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !isRunning {
                HStack(spacing: 10) {
                    Button {
                        showImageAlbumPicker = true
                    } label: {
                        Label("重新选图", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(role: .destructive) {
                        clearCurrentImage()
                    } label: {
                        Label("删除重传", systemImage: "trash")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private var modeControlsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("消除模式")
                .font(.subheadline.weight(.semibold))

            Picker("消除模式", selection: $eraseScene) {
                ForEach(ImageEraseScene.allCases) { sc in
                    Text(sc.title).tag(sc)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isRunning)

            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private var actionSection: some View {
        VStack(spacing: 10) {
            if isRunning {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("火山引擎 AI 正在无痕消除图片（约 3~5 秒）…")
                        .font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(.background, in: RoundedRectangle(cornerRadius: 14))
            } else {
                Button {
                    Task { await runImageErase() }
                } label: {
                    HStack {
                        Image(systemName: "wand.and.stars")
                        Text(VideoEditorModel.unlimitedBetaMode
                             ? (resultImage == nil ? "开始 AI 图片无痕消除" : "重新按当前模式消除")
                             : (resultImage == nil ? "开始 AI 图片无痕消除（2 点）" : "重新按当前模式消除（2 点）"))
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)

                if let resultData {
                    HStack(spacing: 10) {
                        Button {
                            Task { await saveImageToPhotos(resultData) }
                        } label: {
                            Label(savedToPhotos ? "已存相册" : "保存到相册", systemImage: savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.teal)
                        .disabled(isSaving)

                        if let shareURL = writeTempSharePNG(resultData) {
                            ShareLink(item: shareURL) {
                                Label("分享", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private func clearCurrentImage() {
        guard !isRunning else { return }
        originalImage = nil
        originalData = nil
        resultImage = nil
        resultData = nil
        savedToPhotos = false
        isHoldingOriginal = false
        statusText = "选图后可直接框选图标、Logo、水印或路人，3~5 秒同步无痕出图"
    }

    private func loadImageBytes(_ raw: Data) {
        guard let img = PlatformImage.fromData(raw) else {
            localError = "无法解析该图片格式。"
            return
        }
        originalImage = img
        originalData = img.encodedJPEGData(maxLongSide: 2048) ?? raw
        resultImage = nil
        resultData = nil
        savedToPhotos = false
        isHoldingOriginal = false
        statusText = "图片已载入（\(Int(imagePixelSize(img).width))×\(Int(imagePixelSize(img).height))），拖动框选或选全图模式即可消除"
    }

    private func runImageErase() async {
        guard let imgData = originalData else { return }
        if !VideoEditorModel.unlimitedBetaMode, !model.demoMode, (model.wallet?.creditsBalance ?? 0) < 2 {
            model.showPaywall = true
            return
        }

        isRunning = true
        defer { isRunning = false }
        do {
            if model.demoMode {
                try await Task.sleep(nanoseconds: 500_000_000)
                resultImage = originalImage
                resultData = imgData
                statusText = "本地演示模式完成（未消耗点数）"
                return
            }

            let presign = try await model.apiClient.presignUpload(
                toolId: .eraseImage,
                filename: "photo.jpg",
                contentType: "image/jpeg"
            )
            try await model.apiClient.uploadData(imgData, to: presign.uploadUrl, contentType: "image/jpeg")
            let job = try await model.apiClient.createImageEraseJob(
                objectKey: presign.objectKey,
                scene: eraseScene,
                selectedArea: eraseScene == .selectedArea ? selectionBox : nil
            )
            guard job.status == "completed", let outURL = job.resultUrl else {
                throw RepairError.message(job.errorMessage ?? "图片消除失败，点数已自动退还。")
            }
            let cleanedBytes = try await model.apiClient.downloadImageData(from: outURL)
            guard let cleanedImg = PlatformImage.fromData(cleanedBytes) else {
                throw RepairError.message("无法解码云端返回的结果图片。")
            }
            resultData = cleanedBytes
            resultImage = cleanedImg
            savedToPhotos = false
            isHoldingOriginal = false
            statusText = VideoEditorModel.unlimitedBetaMode ? "图片无痕消除完成！" : "图片无痕消除完成！消耗 2 点"
            await model.refreshAuthIfOnline()
        } catch {
            localError = error.localizedDescription
            await model.refreshAuthIfOnline()
        }
    }

    private func saveImageToPhotos(_ data: Data) async {
        isSaving = true
        defer { isSaving = false }
        do {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                throw RepairError.message("请在系统设置中允许访问相册以保存图片。")
            }
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: data, options: nil)
            }
            savedToPhotos = true
            model.showToast("图片已保存到系统相册")
        } catch {
            localError = error.localizedDescription
        }
    }

    private func writeTempSharePNG(_ data: Data) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jingzhen-erased.png")
        try? data.write(to: url, options: .atomic)
        return url
    }

    private func imagePixelSize(_ img: PlatformImage) -> CGSize {
        if let cg = img.platformCGImage {
            return CGSize(width: cg.width, height: cg.height)
        }
        return CGSize(width: 1080, height: 1080)
    }

    private func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        let wRatio = container.width / max(1, imageSize.width)
        let hRatio = container.height / max(1, imageSize.height)
        let scale = min(wRatio, hRatio)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
    }
}
