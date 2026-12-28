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
    static func pickFiles(into store: Store, maxRemaining: Int, types: [UTType] = []) -> [Attachment] {
        guard maxRemaining > 0 else { return [] }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "添加"
        if !types.isEmpty { panel.allowedContentTypes = types }
        guard panel.runModal() == .OK else { return [] }
        guard store.isActiveSpace else { return [] }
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
            defer {
                if !store.isActiveSpace {
                    for item in added { try? FileManager.default.removeItem(at: store.attachmentURL(item.id)) }
                }
            }
            for provider in matched.prefix(maxRemaining) {
                guard store.isActiveSpace else { return }
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let url = await loadFileURL(from: provider) {
                        guard store.isActiveSpace else { return }
                        do { added.append(try importFile(from: url, into: store)) }
                        catch { store.notice = error.localizedDescription }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let image = await loadImage(from: provider) {
                        guard store.isActiveSpace else { return }
                        do { added.append(try importPasteboardImage(image, into: store)) }
                        catch { store.notice = error.localizedDescription }
                    }
                }
            }
            guard store.isActiveSpace else { return }
            // 一个都没进来也回调，调用方据此收尾
            onAdd(added)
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

/// 还没发出去的附件：一排标签，每个都能撤掉。
struct DraftAttachmentsStrip: View {
    @Binding var attachments: [Attachment]
    @ObservedObject var store: Store

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { att in
                    HStack(spacing: 6) {
                        if att.kind == "image" {
                            LocalImageThumb(url: store.attachmentURL(att.id), size: 20)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .accessibilityHidden(true)
                        } else {
                            LineIcon(.file, size: 14).foregroundStyle(Palette.teal)
                        }
                        Text(att.filename).font(.ui(12.5)).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 180).fixedSize()
                        Text(MediaImport.formatBytes(att.byteSize)).font(.ui(12)).foregroundStyle(Palette.sub)
                        Button { remove(att) } label: {
                            LineIcon(.close, size: 13, weight: 2)
                                .frame(width: 18, height: 18)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .pointer()
                        .help("移除附件")
                        .accessibilityLabel("移除附件 \(att.filename)")
                    }
                    .padding(.leading, 11).padding(.trailing, 6)
                    .frame(height: 28)
                    .background(Palette.field, in: Capsule())
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func remove(_ att: Attachment) {
        attachments.removeAll { $0.id == att.id }
        try? FileManager.default.removeItem(at: store.attachmentURL(att.id))
    }
}

struct LocalImageThumb: View {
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
            LineIcon(.img, size: size - 4).foregroundStyle(Palette.sub).frame(width: size, height: size)
        }
    }
}

extension Attachment {
    /// 没传完的附件照实说存在哪里。
    func uploadNote(everPaired: Bool) -> String? {
        state == "ready" ? nil : everPaired ? "等待上传" : "仅本机"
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
        VStack(alignment: .leading, spacing: 12) {
            if !images.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(images) { att in
                        ImageTile(attachment: att, store: store) { previewAttachment = att }
                    }
                }
            }
            if !files.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(files.enumerated()), id: \.element.id) { index, att in
                        fileRow(att).groupedRow(first: index == 0)
                    }
                }
                .rowGroup()
            }
        }
        .sheet(item: $previewAttachment) { att in
            AttachmentImageSheet(attachment: att, store: store)
        }
    }

    private func fileRow(_ att: Attachment) -> some View {
        HStack(spacing: 10) {
            LineIcon(.file, size: 20).foregroundStyle(Palette.teal)
            VStack(alignment: .leading, spacing: 1) {
                Text(att.filename).font(.ui(13.5, .medium)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 10) {
                    Text(MediaImport.formatBytes(att.byteSize))
                    if let note = att.uploadNote(everPaired: store.everPaired) {
                        Text(note)
                    } else if att.extractState == "succeeded" {
                        Text("已提取文本")
                    }
                }
                .font(.ui(12)).foregroundStyle(Palette.sub)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if loadingIds.contains(att.id) {
                ProgressView().controlSize(.small)
            }
            ActionButton(title: "打开", face: .quiet, height: .small) { openFile(att) }
            IconButton(icon: .copy, help: "复制文件") { Task { await store.copyAttachment(att) } }
        }
        .contextMenu {
            Button("复制文件") { Task { await store.copyAttachment(att) } }
            Button("打开") { openFile(att) }
        }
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
        let copy = try? Clipboard.namedCopy(of: source, for: att, isolatedUnder: store.isolated ? store.directory : nil)
        NSWorkspace.shared.open(copy ?? source)
    }
}

/// 一张图。指上去出现「复制图片」「放大看」，读屏和右键也能用到。
private struct ImageTile: View {
    let attachment: Attachment
    @ObservedObject var store: Store
    let preview: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: preview) {
            Color.clear
                .frame(height: 132)
                .frame(maxWidth: .infinity)
                .overlay { RemoteImageThumb(attachment: attachment, store: store) }
                .clipShape(shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointer()
        .modifier(FocusRing(shape: shape))
        .accessibilityLabel("图片 \(attachment.filename)")
        .accessibilityHint("放大看")
        .accessibilityAction(named: "复制图片") { copy() }
        .contextMenu {
            Button("复制图片") { copy() }
            Button("放大看", action: preview)
        }
        .overlay(alignment: .topTrailing) {
            if hovering {
                HStack(spacing: 4) {
                    IconButton(icon: .copy, help: "复制图片") { copy() }
                    IconButton(icon: .eye, help: "放大看", action: preview)
                }
                .background(Palette.raised, in: Capsule())
                .padding(6)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let note = attachment.uploadNote(everPaired: store.everPaired) {
                Text(note).font(.ui(12)).padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Palette.raised, in: Capsule()).padding(6)
            }
        }
        .onHover { hovering = $0 }
    }

    private func copy() { Task { await store.copyAttachment(attachment) } }
}

private struct RemoteImageThumb: View {
    let attachment: Attachment
    @ObservedObject var store: Store
    @State private var image: NSImage?
    @State private var missing = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Palette.field
                    VStack(spacing: 4) {
                        LineIcon(.img, size: 20)
                        if missing { Text("读不到这张图").font(.ui(12)) }
                    }
                    .foregroundStyle(Palette.sub)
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
            missing = image == nil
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
    /// 点「再试一次」加一，重新取图。
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(attachment.filename)
                    .font(.ui(14, .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                ActionButton(title: copied ? "已复制" : "复制图片", icon: copied ? .tick : .copy, face: .mint) { copy() }
                    .keyboardShortcut("c", modifiers: .command)
                    .help("复制图片（⌘C）")
                ActionButton(title: "关闭", face: .quiet) { dismiss() }.keyboardShortcut(.cancelAction)
                    // 空格也能关。
                    .background { Button("") { dismiss() }.keyboardShortcut(.space, modifiers: []).hidden() }
            }
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 820, maxHeight: 620)
            } else if let error {
                FailureLabel(error)
                ActionButton(title: "再试一次", icon: .sync) { self.error = nil; attempt += 1 }
            } else {
                ProgressView("正在加载图片…").padding(40)
            }
            if let extracted = attachment.extractedText, !extracted.isEmpty {
                ScrollView {
                    Text(extracted)
                        .font(.ui(12.5))
                        .foregroundStyle(Palette.sub)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .paperScrollbars()
                }
                .frame(maxHeight: 110)
                .padding(10)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(18)
        .frame(minWidth: 480, minHeight: 360)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .task(id: attempt) {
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
