import AppKit
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum MediaImport {
    static let maxAttachmentBytes = 200 * 1024 * 1024
    static let maxImageDimension: CGFloat = 2048
    static let jpegQuality: CGFloat = 0.82

    static func mimeType(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension), let mime = type.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }

    static func isImage(url: URL, mime: String) -> Bool {
        if mime.hasPrefix("image/") { return true }
        if let type = UTType(filenameExtension: url.pathExtension) {
            return type.conforms(to: .image)
        }
        return false
    }

    static func compressImage(data: Data, filename: String) -> (data: Data, filename: String, mimeType: String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxImageDimension),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: jpegQuality]) else { return nil }
        let base = (filename as NSString).deletingPathExtension
        let outName = (base.isEmpty ? "image" : base) + ".jpg"
        return (jpeg, outName, "image/jpeg")
    }

    @MainActor
    static func importFile(from url: URL, into store: Store) throws -> Attachment {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let raw = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !raw.isEmpty else { throw ClientFailure(message: "文件内容为空，无法上传。") }
        let origName = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
        let origMime = mimeType(for: url)
        let image = isImage(url: url, mime: origMime)

        var finalData = raw
        var finalName = origName
        var finalMime = origMime
        if image, origMime != "image/gif", let compressed = compressImage(data: raw, filename: origName) {
            finalData = compressed.data
            finalName = compressed.filename
            finalMime = compressed.mimeType
        }
        guard finalData.count <= maxAttachmentBytes else {
            throw ClientFailure(message: "「\(finalName)」超过 200 MiB 上限，无法上传。")
        }
        return try saveBlob(data: finalData, kind: image ? "image" : "file", filename: finalName, mimeType: finalMime, into: store)
    }

    @MainActor
    static func importPasteboardImage(_ image: NSImage, into store: Store) throws -> Attachment {
        guard let tiff = image.tiffRepresentation,
              let compressed = compressImage(data: tiff, filename: "screenshot-\(Int(Date().timeIntervalSince1970)).jpg") else {
            throw ClientFailure(message: "无法读取剪贴板中的图片。")
        }
        return try saveBlob(data: compressed.data, kind: "image", filename: compressed.filename, mimeType: compressed.mimeType, into: store)
    }

    @MainActor
    static func saveBlob(data: Data, kind: String, filename: String, mimeType: String, into store: Store) throws -> Attachment {
        let id = UUID()
        let dest = store.attachmentURL(id)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: dest, options: .atomic)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return Attachment(id: id, kind: kind, filename: filename, mimeType: mimeType,
                          byteSize: data.count, sha256: hash, state: "pending")
    }

    @MainActor
    static func pickFiles(into store: Store, maxRemaining: Int) -> [Attachment] {
        guard maxRemaining > 0 else { return [] }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return [] }
        var added: [Attachment] = []
        for url in panel.urls.prefix(maxRemaining) {
            do {
                added.append(try importFile(from: url, into: store))
            } catch {
                store.notice = error.localizedDescription
            }
        }
        return added
    }

    @MainActor
    static func handleDrop(providers: [NSItemProvider], into store: Store, maxRemaining: Int, onAdd: @escaping ([Attachment]) -> Void) -> Bool {
        guard maxRemaining > 0 else { return false }
        let matched = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ||
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
        guard !matched.isEmpty else { return false }
        Task { @MainActor in
            var added: [Attachment] = []
            for provider in matched.prefix(maxRemaining) {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let url = await loadFileURL(from: provider) {
                        do { added.append(try importFile(from: url, into: store)) }
                        catch { store.notice = error.localizedDescription }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let image = await loadImage(from: provider) {
                        do { added.append(try importPasteboardImage(image, into: store)) }
                        catch { store.notice = error.localizedDescription }
                    }
                }
            }
            if !added.isEmpty { onAdd(added) }
        }
        return true
    }

    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    cont.resume(returning: url)
                } else if let url = item as? URL {
                    cont.resume(returning: url)
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private static func loadImage(from provider: NSItemProvider) async -> NSImage? {
        await withCheckedContinuation { cont in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                cont.resume(returning: data.flatMap(NSImage.init(data:)))
            }
        }
    }

    static func formatBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

struct DraftAttachmentsStrip: View {
    @Binding var attachments: [Attachment]
    @ObservedObject var store: Store

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { att in
                    if att.kind == "image" {
                        ZStack(alignment: .topTrailing) {
                            LocalImageThumb(url: store.attachmentURL(att.id), size: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                            removeButton(for: att)
                        }
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(att.filename)
                                    .font(Palette.sans(12).weight(.medium))
                                    .foregroundStyle(Palette.ink)
                                    .lineLimit(1)
                                    .frame(maxWidth: 130, alignment: .leading)
                                Text(MediaImport.formatBytes(att.byteSize))
                                    .font(Palette.sans(10.5))
                                    .foregroundStyle(Palette.muted)
                            }
                            Button { remove(att) } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Palette.muted)
                                    .frame(width: 18, height: 18)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .pointer()
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func removeButton(for att: Attachment) -> some View {
        Button { remove(att) } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(.white, Palette.ink.opacity(0.75))
                .frame(width: 18, height: 18)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointer()
        .offset(x: 4, y: -4)
    }

    private func remove(_ att: Attachment) {
        attachments.removeAll { $0.id == att.id }
        try? FileManager.default.removeItem(at: store.attachmentURL(att.id))
    }
}

private struct LocalImageThumb: View {
    let url: URL
    let size: CGFloat

    var body: some View {
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipped()
        } else {
            ZStack {
                Palette.parchment
                Image(systemName: "photo").foregroundStyle(Palette.muted)
            }
            .frame(width: size, height: size)
        }
    }
}

struct AttachmentsGalleryView: View {
    let attachments: [Attachment]
    @ObservedObject var store: Store
    @State private var previewAttachment: Attachment?
    @State private var loadingIds: Set<UUID> = []

    private var images: [Attachment] { attachments.filter { $0.kind == "image" } }
    private var files: [Attachment] { attachments.filter { $0.kind == "file" } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !images.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 200), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(images) { att in
                        RemoteImageThumb(attachment: att, store: store)
                            .frame(height: 120)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onTapGesture { previewAttachment = att }
                            .pointer()
                            .contextMenu {
                                Button("复制图片") { Task { await store.copyAttachment(att) } }
                                Button("查看大图") { previewAttachment = att }
                            }
                            .overlay(alignment: .topTrailing) { copyButton(att, title: "复制图片").padding(5) }
                    }
                }
            }
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(files) { att in
                        HStack(spacing: 8) {
                        Button { openFile(att) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "doc.text.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(Palette.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(att.filename)
                                        .font(Palette.sans(13).weight(.medium))
                                        .foregroundStyle(Palette.ink)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(MediaImport.formatBytes(att.byteSize))
                                        if att.state != "ready" {
                                            Text(store.everPaired ? "· 等待上传" : "· 仅本机")
                                        } else if att.extractState == "succeeded" {
                                            Text("· 已提取文本").foregroundStyle(Palette.green)
                                        }
                                    }
                                    .font(Palette.sans(11.5))
                                    .foregroundStyle(Palette.muted)
                                }
                                Spacer()
                                if loadingIds.contains(att.id) {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Palette.muted)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .pointer()
                        .contextMenu {
                            Button("复制文件") { Task { await store.copyAttachment(att) } }
                            Button("打开") { openFile(att) }
                        }
                        copyButton(att, title: "复制文件")
                        }
                    }
                }
            }
        }
        .sheet(item: $previewAttachment) { att in
            AttachmentImageSheet(attachment: att, store: store)
        }
    }

    private func copyButton(_ att: Attachment, title: String) -> some View {
        Button { Task { await store.copyAttachment(att) } } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.green)
                .frame(width: 26, height: 26)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .help(title)
        .accessibilityLabel(title)
    }

    private func openFile(_ att: Attachment) {
        let local = store.attachmentURL(att.id)
        if FileManager.default.fileExists(atPath: local.path) {
            open(local, as: att)
            return
        }
        guard !loadingIds.contains(att.id) else { return }
        loadingIds.insert(att.id)
        Task {
            defer { loadingIds.remove(att.id) }
            do {
                let downloaded = try await store.downloadAttachment(att)
                open(downloaded, as: att)
            } catch {
                store.notice = "下载附件失败：\(error.localizedDescription)"
            }
        }
    }

    private func open(_ source: URL, as att: Attachment) {
        NSWorkspace.shared.open((try? Clipboard.namedCopy(of: source, for: att)) ?? source)
    }
}

private struct RemoteImageThumb: View {
    let attachment: Attachment
    @ObservedObject var store: Store
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Palette.parchment
                    Image(systemName: "photo")
                        .font(.system(size: 20))
                        .foregroundStyle(Palette.muted)
                }
            }
        }
        .task(id: attachment.id) {
            let local = store.attachmentURL(attachment.id)
            if let img = NSImage(contentsOf: local) {
                image = img
                return
            }
            let thumb = store.thumbnailURL(attachment.id)
            if let img = NSImage(contentsOf: thumb) {
                image = img
                return
            }
            if let fetched = try? await store.downloadThumbnail(attachment) {
                image = NSImage(contentsOf: fetched)
            }
        }
    }
}

private struct AttachmentImageSheet: View {
    let attachment: Attachment
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var image: NSImage?
    @State private var error: String?
    @State private var copied = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(attachment.filename)
                    .font(Palette.sans(14).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                ActionButton(title: copied ? "已复制" : "复制图片", icon: copied ? "checkmark" : "doc.on.doc", face: .line) { copy() }
                    .keyboardShortcut("c", modifiers: .command)
                    .help("复制图片（⌘C）")
                ActionButton(title: "关闭", face: .quiet) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 820, maxHeight: 620)
            } else if let error {
                FailureLabel(error)
            } else {
                ProgressView("正在加载图片…").padding(40)
            }
            if let extracted = attachment.extractedText, !extracted.isEmpty {
                ScrollView {
                    Text(extracted)
                        .font(Palette.sans(12.5))
                        .foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .paperScrollbars()
                }
                .frame(maxHeight: 110)
                .padding(10)
                .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(18)
        .frame(minWidth: 480, minHeight: 360)
        .background(Palette.paper)
        .task(id: attachment.id) {
            let local = store.attachmentURL(attachment.id)
            if let img = NSImage(contentsOf: local) {
                image = img
                return
            }
            do {
                let downloaded = try await store.downloadAttachment(attachment)
                image = NSImage(contentsOf: downloaded)
            } catch {
                self.error = "无法加载图片：\(error.localizedDescription)"
            }
        }
    }

    private func copy() {
        // 正在图内文字里选了一段时，⌘C 仍然复制选中的文字。
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.selectedRange().length > 0 {
            text.copy(nil)
            return
        }
        Task { copied = await store.copyAttachment(attachment) }
    }
}
