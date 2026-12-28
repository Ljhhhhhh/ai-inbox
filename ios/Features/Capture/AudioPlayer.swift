import AVFoundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// 一次只放一段录音。
@MainActor
@Observable
final class AudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var current: UUID?
    private(set) var playing = false
    private(set) var progress = 0.0
    private(set) var failed: UUID?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var request = 0
    let files: AttachmentFiles

    init(files: AttachmentFiles) {
        self.files = files
    }

    /// 同一段再点是暂停或接着放。`missing` 表示原件还在服务器上。
    func toggle(_ attachment: InboxAttachment, missing: Bool = false) async {
        if current == attachment.id, let player {
            if player.isPlaying { player.pause(); playing = false; ticker?.cancel() } else { resume() }
            return
        }
        stop()
        request += 1
        let mine = request
        failed = nil
        guard let url = await files.url(for: attachment, missing: missing) else {
            if mine == request { failed = attachment.id }
            return
        }
        guard mine == request else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            // 按记录下的类型告诉播放器，不靠文件扩展名。
            let next = try AVAudioPlayer(contentsOf: url, fileTypeHint: UTType(mimeType: attachment.mimeType)?.identifier)
            next.delegate = self
            player = next
            current = attachment.id
            resume()
        } catch {
            if mine == request { failed = attachment.id }
        }
    }

    private func resume() {
        guard let player, player.play() else {
            failed = current
            return
        }
        playing = true
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let player = self.player else { return }
                self.progress = player.duration > 0 ? player.currentTime / player.duration : 0
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// 列表行上的播放键：放这条记录里的录音。
    func play(itemID: UUID, in model: HomeModel) async {
        guard let item = model.item(itemID), let attachment = item.attachments.first(where: { $0.kind == .audio }) else { return }
        await toggle(attachment, missing: item.notDownloaded.contains(attachment.id))
    }

    func stop() {
        request += 1
        ticker?.cancel()
        guard player != nil else { return }
        player?.stop()
        player = nil
        current = nil
        playing = false
        progress = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

/// 播放键，外面一圈是进度。列表底板和播放条共用。
struct PlayButton: View {
    let player: AudioPlayer
    let attachment: UUID
    var size: CGFloat = 44
    let toggle: () -> Void

    var body: some View {
        let mine = player.current == attachment
        Button(action: toggle) {
            ZStack {
                Circle().fill(Tide.mint)
                if mine {
                    Circle().trim(from: 0, to: player.progress)
                        .stroke(Tide.teal, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1.5)
                }
                Image(systemName: mine && player.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(Tide.teal)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mine && player.playing ? "暂停录音" : "播放录音")
        .accessibilityIdentifier("audio.play")
    }
}

/// 详情和待收下里的播放条。
struct AudioBar: View {
    let player: AudioPlayer
    let attachment: InboxAttachment
    var missing = false
    /// 取不到服务器原件的原因（`SyncStatus.downloadBlocker`）。
    var blocker: String?

    var body: some View {
        let mine = player.current == attachment.id
        HStack(spacing: 12) {
            PlayButton(player: player, attachment: attachment.id) { Task { await player.toggle(attachment, missing: missing) } }
            VStack(alignment: .leading, spacing: 6) {
                Text(HomeList.attachmentName(attachment)).tideFont(14.5, .semibold).foregroundStyle(Tide.ink)
                if player.files.downloading.contains(attachment.id) {
                    Text("正在下载…").tideFont(12.5).foregroundStyle(Tide.sub)
                } else if missing, let blocker {
                    Text("原件在服务器上，\(blocker)，下载不了。").tideFont(12.5)
                        .foregroundStyle(player.failed == attachment.id ? Tide.rust : Tide.sub)
                } else if player.failed == attachment.id {
                    Text(missing ? "没下载下来，点播放再试一次。" : blocker.map { "现在放不出来。\($0)，只在服务器上的原件取不到。" }
                         ?? "这段录音放不出来，原件还在。")
                        .tideFont(12.5).foregroundStyle(Tide.rust)
                } else if missing {
                    Text("还在服务器上，点播放才下载。").tideFont(12.5).foregroundStyle(Tide.sub)
                } else {
                    ProgressView(value: mine ? player.progress : 0).tint(Tide.teal)
                }
            }
        }
        .padding(12)
        .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
