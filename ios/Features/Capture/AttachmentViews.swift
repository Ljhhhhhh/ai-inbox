import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension InboxAttachmentKind {
    var glyph: TideGlyph {
        switch self {
        case .audio: .mic
        case .image: .image
        case .file: .file
        }
    }
}

/// 图片缩略图，按需缩小解码。读不出来时放一个图标。
struct AttachmentThumbnail: View {
    let attachment: InboxAttachment
    let media: (any InboxCaptureMedia)?
    /// 已经拿到手的文件（下载来的）；nil 时找本机原件。
    var file: URL?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Tide.field
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                TideIcon(attachment.kind.glyph, size: 22).foregroundStyle(Tide.teal)
            }
        }
        .task(id: file) {
            guard attachment.kind == .image else { return }
            var url = file
            if url == nil { url = try? await media?.localFile(for: attachment) }
            guard let url else { return }
            image = await Task.detached { Self.downsample(url) }.value
        }
    }

    private nonisolated static func downsample(_ url: URL) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 700]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// 写字面板里已经带上的附件。
struct AttachmentStrip: View {
    let model: HomeModel
    /// 不给就是首页草稿的附件。
    var attachments: [InboxAttachment]? = nil
    var remove: ((UUID) -> Void)? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments ?? model.draft.attachments) { attachment in
                    HStack(spacing: 8) {
                        AttachmentThumbnail(attachment: attachment, media: model.media)
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(HomeList.attachmentName(attachment)).tideFont(13.5).foregroundStyle(Tide.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let location = PhotoLocation.note(attachment.id, in: model.local) {
                                Text(location).tideFont(12.5).foregroundStyle(Tide.rust)
                                    .accessibilityIdentifier("composer.location")
                            }
                        }
                        .frame(maxWidth: 140, alignment: .leading)
                        Button {
                            if let remove { remove(attachment.id) } else { model.removeAttachment(attachment.id) }
                        } label: {
                            TideIcon(.close, size: 14).foregroundStyle(Tide.sub).frame(width: 44, height: 44)
                        }
                        .buttonStyle(TidePressStyle(shape: AnyShape(Circle())))
                        .accessibilityLabel("移除 \(HomeList.attachmentName(attachment))")
                        .accessibilityIdentifier("composer.remove")
                    }
                    .padding(.leading, 6)
                    .background(Tide.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(.horizontal, 18)
        }
        .disabled(remove == nil && model.saving)
    }
}

/// 附件的三个来处。
enum AttachmentSource: String, Identifiable {
    case photos, camera, files
    var id: String { rawValue }

    /// 模拟器和没写用途说明的包里没有「拍照」。
    @MainActor static var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
            && Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }
}

struct AttachmentSourceRow: View {
    let choose: (AttachmentSource) -> Void

    var body: some View {
        HStack(spacing: 8) {
            TidePill(title: "照片", glyph: .image, primary: false) { choose(.photos) }
                .accessibilityIdentifier("composer.photos")
            if AttachmentSource.cameraAvailable {
                TidePill(title: "拍照", glyph: .camera, primary: false) { choose(.camera) }
                    .accessibilityIdentifier("composer.camera")
            }
            TidePill(title: "文件", glyph: .clip, primary: false) { choose(.files) }
                .accessibilityIdentifier("composer.files")
        }
        .padding(.horizontal, 18)
    }
}

/// 系统的相册、相机和文件选择。拿到的内容先复制成原件，临时文件随即删掉。
private struct AttachmentPickers: ViewModifier {
    /// 复制成原件并挂上去；临时文件在它返回后删掉。
    let take: (URL, InboxAttachmentKind, String, String?, PhotoLocation.Outcome?) async -> Void
    let failed: (String) -> Void
    @Binding var source: AttachmentSource?
    @State private var photos: [PhotosPickerItem] = []

    private func shown(_ value: AttachmentSource) -> Binding<Bool> {
        Binding(get: { source == value }, set: { if !$0 && source == value { source = nil } })
    }

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: shown(.photos), selection: $photos, maxSelectionCount: 9, matching: .images)
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                Task { for (index, item) in items.enumerated() { await add(item, index: index) } }
            }
            .fileImporter(isPresented: shown(.files), allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else {
                    failed("没能打开这个文件。")
                    return
                }
                Task { for url in urls { await add(url) } }
            }
            .fullScreenCover(isPresented: shown(.camera)) {
                CameraCapture { image in
                    source = nil
                    if let image { Task { await add(image) } }
                }
                .ignoresSafeArea()
            }
    }

    private func add(_ url: URL) async {
        let type = UTType(filenameExtension: url.pathExtension)
        let kind: InboxAttachmentKind = type?.conforms(to: .image) == true ? .image
            : type?.conforms(to: .audio) == true ? .audio : .file
        await take(url, kind, url.lastPathComponent, type?.preferredMIMEType, nil)
    }

    private func add(_ item: PhotosPickerItem, index: Int) async {
        let type = item.supportedContentTypes.first { $0.conforms(to: .image) } ?? .jpeg
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            failed("这张照片没读出来，请再选一次。")
            return
        }
        let name = (index == 0 ? "照片" : "照片 \(index + 1)") + "." + (type.preferredFilenameExtension ?? "jpg")
        let location = await Task.detached(priority: .userInitiated) { PhotoLocation.strip(data) }.value
        if case .removed(let clean) = location {
            await add(clean, name: name, type: type, location: location)
        } else {
            await add(data, name: name, type: type, location: location)
        }
    }

    private func add(_ image: UIImage) async {
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            failed("这张照片没存下，请再拍一次。")
            return
        }
        await add(data, name: "拍照.jpg", type: .jpeg)
    }

    private func add(_ data: Data, name: String, type: UTType, location: PhotoLocation.Outcome? = nil) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            failed("手机空间不够，附件没加上。")
            return
        }
        await take(file, .image, name, type.preferredMIMEType, location)
    }
}

extension View {
    func attachmentPickers(_ model: HomeModel, source: Binding<AttachmentSource?>) -> some View {
        attachmentPickers(source: source, failed: { model.attachFailed($0) }) { url, kind, name, mime, location in
            await model.attach(url, kind: kind, filename: name, mimeType: mime, location: location)
        }
    }

    func attachmentPickers(source: Binding<AttachmentSource?>, failed: @escaping (String) -> Void,
                           take: @escaping (URL, InboxAttachmentKind, String, String?,
                                            PhotoLocation.Outcome?) async -> Void) -> some View {
        modifier(AttachmentPickers(take: take, failed: failed, source: source))
    }
}

private struct CameraCapture: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(done: @escaping (UIImage?) -> Void) { self.done = done }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}

/// 详情里的附件：录音可以播，图片和文件点开预览。还在服务器上的点开才下载。
struct AttachmentList: View {
    let attachments: [InboxAttachment]
    var missing: Set<UUID> = []
    /// 取不到服务器原件的原因（`SyncStatus.downloadBlocker`）。
    var blocker: String?
    let player: AudioPlayer
    /// 照片位置的说明记在哪。
    let notes: UserDefaults
    @State private var preview: URL?
    @State private var fetched: [UUID: URL] = [:]

    private var files: AttachmentFiles { player.files }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(attachments) { attachment in
                switch attachment.kind {
                case .audio:
                    AudioBar(player: player, attachment: attachment, missing: missing.contains(attachment.id), blocker: blocker)
                case .image where !missing.contains(attachment.id):
                    Button { open(attachment) } label: {
                        AttachmentThumbnail(attachment: attachment, media: files.media, file: fetched[attachment.id])
                            .frame(maxWidth: .infinity)
                            .frame(height: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("图片 \(attachment.filename)，点开查看")
                    .accessibilityIdentifier("detail.image")
                    if let location = PhotoLocation.note(attachment.id, in: notes) {
                        Text("这张照片\(location)信息。").tideFont(12.5).foregroundStyle(Tide.rust)
                            .accessibilityIdentifier("detail.location")
                    }
                case .image, .file:
                    fileRow(attachment)
                }
            }
        }
        .quickLookPreview($preview)
        .onDisappear { player.stop() }
    }

    private func fileRow(_ attachment: InboxAttachment) -> some View {
        let size = ByteCountFormatter.string(fromByteCount: attachment.byteCount, countStyle: .file)
        let downloading = files.downloading.contains(attachment.id)
        let failed = files.failed.contains(attachment.id)
        let kept = PhotoLocation.note(attachment.id, in: notes).map { "\(size)，\($0)" } ?? size
        let note = downloading ? "正在下载…" : note(attachment.id, size: size, kept: kept, failed: failed)
        return Button { open(attachment) } label: {
            HStack(spacing: 12) {
                TideIcon(attachment.kind.glyph, size: 22).foregroundStyle(Tide.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text(attachment.filename).tideFont(14.5, .semibold).foregroundStyle(Tide.ink)
                        .multilineTextAlignment(.leading)
                    Text(note).tideFont(12.5).foregroundStyle(failed ? Tide.rust : Tide.sub)
                }
                Spacer(minLength: 0)
                if downloading { ProgressView() }
            }
            .padding(14)
            .frame(minHeight: 54)
        }
        .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous)),
                                    base: Tide.field))
        .disabled(downloading)
        .accessibilityIdentifier("detail.file")
    }

    /// 还在服务器上、眼下又取不到时，先说原因，不说「点开才下载」。
    private func note(_ id: UUID, size: String, kept: String, failed: Bool) -> String {
        if missing.contains(id) {
            if let blocker { return "\(size)，原件在服务器上，\(blocker)，下载不了" }
            return failed ? "没下载下来，点一下重试" : "\(size)，点开才下载"
        }
        guard failed else { return kept }
        return blocker.map { "现在打不开。\($0)，只在服务器上的原件取不到" } ?? "现在打不开，记录没有改动"
    }

    private func open(_ attachment: InboxAttachment) {
        Task {
            guard let url = await files.url(for: attachment, missing: missing.contains(attachment.id)) else { return }
            fetched[attachment.id] = url
            preview = try? AttachmentFiles.previewCopy(of: url, named: attachment.filename, id: attachment.id)
        }
    }
}
