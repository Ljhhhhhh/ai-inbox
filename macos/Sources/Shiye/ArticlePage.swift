import SwiftUI

extension DetailView {
    // MARK: - 文章

    @ViewBuilder var articlePage: some View {
        VStack(alignment: .leading, spacing: 4) {
            sourceLine
            title(entry.displayTitle)
            if let reading = entry.reading { readingTags(reading).padding(.top, 8) }
        }
        topCards
        if let id = entry.audioId { AudioBar(id: id, store: store, playback: playback) }
        if let reading = entry.reading {
            summary(reading)
        } else {
            extractionCard
        }
        if let notes = entry.captureNotes, !notes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("收录时写的")
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                        Text(note).font(.ui(14)).lineSpacing(6).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(.mint)
            }
        }
        connectionSection(title: "相关记录")
        recordActions
    }

    /// 文章底部：复制和精选。继续追问由底下的提问框代替。
    var recordActions: some View {
        TagFlow(spacing: 4) {
            ActionButton(title: "复制内容", icon: .copy, face: .plain, height: .small) { store.copyContent(entry) }
            excerptButton
        }
        .padding(.leading, -11)
    }

    var excerptButton: some View {
        ActionButton(title: "精选到知识库", icon: .lib, face: .plain, height: .small) {
            let paragraph = entry.paragraphs.first { $0.id == store.anchor } ?? entry.paragraphs.first
            let text = paragraph?.text ?? entry.bodyText ?? entry.originalText
            if !text.isEmpty {
                store.stageExcerpt(text: text, citations: [Citation(entryId: entry.id, paragraphId: paragraph?.id,
                                                                    title: entry.title, source: entry.source.label, quote: text)])
            }
        }
        .disabled(entry.paragraphs.isEmpty && entry.originalText.isEmpty)
    }

    /// 待办和原文页底部的一行。
    var links: some View {
        VStack(alignment: .leading, spacing: 15) {
            Rectangle().fill(Palette.line).frame(height: 1)
            TagFlow(spacing: 10) {
                ActionButton(title: "继续追问", face: entry.kind == .task ? .mint : .solid, height: .small) {
                    store.anchor = nil
                    store.tab = .discussion
                }
                ActionButton(title: "复制内容", icon: .copy, face: .plain, height: .small) { store.copyContent(entry) }
                excerptButton
            }
        }
    }

    // MARK: - 来源与标签

    var pendingMark: String? {
        store.isPending(entry.id) ? (store.everPaired ? "待同步" : "仅本机") : nil
    }

    var sourceLine: some View {
        let label = entry.source.label
        let site = entry.siteName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let author = entry.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let showSite = !site.isEmpty && site.caseInsensitiveCompare(label) != .orderedSame
            && site.caseInsensitiveCompare(author) != .orderedSame
        var parts: [String] = []
        if entry.kind == .task { parts.append(entry.kind.label) }
        if !author.isEmpty { parts.append(author) }
        if showSite { parts.append(site) }
        parts.append(label)
        parts.append(displayDate(entry.createdAt, timezone: entry.timezone) + " 收下")
        if let agent = entry.agentLabel { parts.append(agent) }
        if let pendingMark { parts.append(pendingMark) }
        return TagFlow(spacing: 10) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in Text(part) }
        }
        .font(.ui(12))
        .foregroundStyle(Palette.sub)
    }

    /// 分类、总评和最突出的几项判断，完整判断仍在下方。
    @ViewBuilder func readingTags(_ reading: Reading) -> some View {
        let marks = reading.assessments ?? []
        if entry.categoryName != nil || !reading.judgment.isEmpty || !marks.isEmpty {
            TagFlow(spacing: 12) {
                if let category = entry.categoryName {
                    let active = store.categoryScope != nil
                    let count = store.categoryCount(category)
                    if active || count > 1 {
                        let help = active ? "返回\(store.listTitle)" : "看同类的 \(count) 篇文章"
                        Button {
                            if active { store.closeCategory() } else { store.openCategory(category) }
                        } label: {
                            HStack(spacing: 4) {
                                Text(category)
                                LineIcon(.right, size: 11, weight: 2.2)
                            }
                        }
                        .buttonStyle(ChipStyle(selected: active))
                        .help(help)
                        .accessibilityLabel("分类：" + category)
                        .accessibilityHint(help)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    } else {
                        Text(category).font(.ui(12.5)).padding(.horizontal, 11).frame(height: 28)
                            .background(Palette.field, in: Capsule())
                    }
                }
                if !reading.judgment.isEmpty { judgment(reading.judgment) }
                ForEach(Array(reading.highlights(3).enumerated()), id: \.offset) { _, mark in
                    DotTag(text: mark.levelLabel, color: mark.tone < 0 ? Palette.warnBar : Palette.goodBar,
                           ink: mark.tone < 0 ? Palette.rust : Palette.good)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(mark.label)：\(mark.levelLabel)")
                }
                if !marks.isEmpty {
                    TrailingIconButton(title: "全部 \(marks.count) 项", icon: .down) { marksJump += 1 }
                }
            }
        }
    }

    private func judgment(_ text: String) -> some View {
        let good = text.contains("值得"), fair = text.contains("略读")
        return DotTag(text: text, color: good ? Palette.goodBar : fair ? Palette.fairBar : Palette.muteBar,
                      ink: good ? Palette.good : fair ? Palette.fair : Palette.sub, weight: .semibold)
    }

    // MARK: - 提炼

    @ViewBuilder private func summary(_ reading: Reading) -> some View {
        if entry.coverage == "partial" {
            StateCard(icon: .warn, title: "只取到一部分", detail: entry.partialCoverageNotice, tone: .warn) {
                ActionButton(title: "贴入全文", icon: .pen, face: .mint, height: .small) { startSupplement() }
                    .disabled(readOnly)
            }
        } else if let note = entry.extractionNote {
            Text(note).font(.ui(13)).foregroundStyle(Palette.sub)
        }
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("提炼")
            Text(reading.summary).readingText().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        if let points = reading.keyPoints, !points.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("要点")
                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text("\(index + 1)").font(.ui(15.5, .semibold)).foregroundStyle(Palette.teal)
                            .frame(minWidth: 10, alignment: .leading)
                        Text(point).readingText().textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        if let marks = reading.assessments, !marks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("内容判断")
                VStack(spacing: 0) {
                    ForEach(Array(marks.enumerated()), id: \.offset) { index, mark in
                        AssessmentRow(mark: mark).groupedRow(first: index == 0)
                    }
                }
                .rowGroup()
            }
            .id("assessments")
        }
        if reading.keyPoints == nil && reading.assessments == nil {
            StateCard(icon: .review, title: "这份提炼是旧规则写的", detail: "重新提炼后可得到要点、分类与内容判断。") {
                ActionButton(title: "重新提炼", icon: .sync, face: .mint, height: .small) { reanalyze() }
                    .disabled(store.isProcessing(entry.id) || readOnly)
            }
        }
    }

    // MARK: - 还没有提炼

    @ViewBuilder private var extractionCard: some View {
        let note = entry.extractionNote
        if entry.hasProcessingFailure, let error = entry.processingError {
            let noText = entry.extractionState == "failed" || entry.snapshotId == nil
            StateCard(icon: .warn, title: noText ? "没取到原文" : "提炼没成功", detail: error, tone: .warn) {
                retryButton(noText ? "再取一次" : "重新提炼")
                supplementButton
            }
        } else if !store.connected {
            StateCard(icon: .server, title: "还没连上服务器",
                      detail: [note, "已存本机，连接服务器后可提炼。"].compactMap { $0 }.joined(separator: "\n"), tone: .field) {
                ActionButton(title: "连接服务器", face: .mint, height: .small) { store.openSettingsOverlay(tab: .sync) }
                supplementButton
            }
        } else if store.isPending(entry.id) || store.isProcessing(entry.id) {
            StateCard(icon: .sync, title: "等待同步", detail: "已存本机，发给服务器以后开始提炼。", tone: .field) {
                supplementButton
            }
        } else if entry.processingPending && entry.paragraphs.isEmpty {
            StateCard(title: "正在取原文", detail: note ?? "链接已经收好了，可以先去做别的。", tone: .field) {
                supplementButton
            }
        } else if entry.processingPending {
            let count = entry.paragraphs.reduce(0) { $0 + $1.text.count }
            StateCard(title: "正在提炼", detail: "原文 \(count) 字已存好。", tone: .field) {
                ActionButton(title: "先看原文", icon: .book, face: .quiet, height: .small) { store.tab = .snapshot }
                supplementButton
            }
        } else {
            StateCard(icon: .link, title: entry.paragraphs.isEmpty && entry.sourceUrl != nil ? "只存了链接" : "还没有提炼",
                      detail: note ?? "当前只有已保存的原始内容。", tone: .field) {
                retryButton(entry.snapshotId == nil ? "重新提取" : "重新提炼")
                supplementButton
            }
        }
    }

    private func retryButton(_ title: String) -> some View {
        Group {
            if store.connected {
                ActionButton(title: title, icon: .sync, face: .mint, height: .small) { reanalyze() }
                    .disabled(store.isProcessing(entry.id) || readOnly)
            } else {
                ActionButton(title: "连接服务器", face: .mint, height: .small) { store.openSettingsOverlay(tab: .sync) }
            }
        }
    }

    private var supplementButton: some View {
        ActionButton(title: "贴入正文", icon: .pen, face: .quiet, height: .small) { startSupplement() }
            .disabled(readOnly)
    }

    private func reanalyze() {
        store.requestAnalysis(entry, skill: .general)
        Task { await store.sync() }
    }

    private func startSupplement() {
        bodyDraft = ""
        partial = false
        showSupplement = true
    }

    // MARK: - 冲突和同步失败

    @ViewBuilder var syncFailureCard: some View {
        if let failure = store.library.failedIntents.first(where: { $0.entryId == entry.id && $0.action == .upsert }) {
            let creation = failure.previous == nil
            StateCard(icon: .warn, title: creation ? "这条没有同步上去" : "这次修改没有同步上去",
                      detail: (failure.error ?? "此条记录同步失败。") + "\n内容还在这台 Mac。", tone: .err) {
                if creation {
                    if !store.library.remoteEntries.contains(where: { $0.id == entry.id }) {
                        ActionButton(title: "改一改再同步", icon: .pen, face: .mint, height: .small) {
                            correctedText = entry.originalText.replacingOccurrences(of: "\0", with: "")
                            showCaptureCorrection = true
                        }
                        .disabled(readOnly)
                    }
                    ActionButton(title: "复制原文", icon: .copy, face: .quiet, height: .small) { copy(entry.originalText) }
                } else {
                    ActionButton(title: "再试一次", icon: .sync, face: .mint, height: .small) { store.retryHeld(failure.id) }
                        .disabled(readOnly)
                    ActionButton(title: "复制内容", icon: .copy, face: .quiet, height: .small) { store.copyContent(entry) }
                }
            }
        }
    }

    func conflictCard(_ conflict: Entry) -> some View {
        let reminderDraft = !store.isRecordConflict(entry.id)
        let summary = Store.reminderDraftSummary(conflict, server: entry)
        let (local, server) = store.conflictSides(entry)
        let redoRecord = local.kind != server.kind || local.title != server.title || local.bodyText != server.bodyText
            || local.archived != server.archived || (local.bookmarked ?? false) != (server.bookmarked ?? false)
        let redo = reminderDraft ? summary.redo : redoRecord ? "用这台 Mac 的" : nil
        func body(_ text: String?) -> String { text.flatMap { $0.isEmpty ? nil : $0 } ?? "（空）" }
        // 本机有排队的提醒修改时，当前记录上显示的是它，不能当成服务器状态
        let reminderPending = store.library.intents.contains { $0.entryId == entry.id && Store.reminderChange($0) }
        let serverTask = entry.kind == .task && !reminderPending ? entry : server

        func side(_ name: String, _ lines: [String]) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.ui(12)).foregroundStyle(Palette.sub)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.ui(13.5)).lineLimit(3).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(.field)
            .accessibilityElement(children: .combine)
        }
        func state(_ value: Entry) -> String {
            "\(value.kind.label)  \(value.archived ? "归档" : "收件箱")"
        }
        var mine = [state(local)]
        var theirs = [state(server) + (server.kind == .task ? "  " + Store.serverState(serverTask) : "")]
        if local.title != server.title { mine.append("标题：\(local.title)"); theirs.append("标题：\(server.title)") }
        if local.bodyText != server.bodyText {
            mine.append("正文：\(body(local.bodyText))")
            theirs.append("正文：\(body(server.bodyText))")
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                LineIcon(.merge, size: 18, weight: 2).foregroundStyle(Palette.rust)
                Text(reminderDraft ? "提醒冲突（已按服务器状态更新提醒）" : "这条在两台设备上都改过")
                    .font(.ui(13.5, .semibold))
            }
            if reminderDraft {
                side("这台 Mac 离线时改的", [summary.draft])
                side("服务器当前状态", [summary.server])
                if let message = conflict.reminderConflict { Text(message).font(.ui(12)).foregroundStyle(Palette.sub) }
            } else {
                side("这台 Mac", mine)
                side("服务器版本", theirs)
                Text("选好之前，之后改的类型、归档和提醒只存本机。").font(.ui(12)).foregroundStyle(Palette.sub)
            }
            TagFlow(spacing: 6) {
                ActionButton(title: "用服务器的", face: .mint, height: .small) {
                    store.resolve(entry.id, useLocal: false); Task { await store.sync() }
                }
                if let redo {
                    ActionButton(title: redo, face: .mint, height: .small) {
                        store.resolve(entry.id, useLocal: true); Task { await store.sync() }
                    }
                }
            }
            .disabled(readOnly)
        }
    }

    // MARK: - 弹窗

    var correctionSheet: some View {
        sheet(title: "改一改再同步", note: "修正前的原始输入会继续保留在本机。", text: $correctedText, label: "修正后的内容") {
            ActionButton(title: "取消", face: .quiet) { showCaptureCorrection = false }.keyboardShortcut(.cancelAction)
            ActionButton(title: "保存并重试", face: .solid) {
                if store.correctFailedCapture(entry, text: correctedText) {
                    showCaptureCorrection = false
                    Task { await store.sync() }
                }
            }
            .disabled(correctedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      || correctedText.unicodeScalars.contains { $0.value == 0 })
        }
    }

    var manualSheet: some View {
        sheet(title: "贴入正文", note: "贴进来以后会重新提炼，链接不变。", text: $bodyDraft, label: "补录正文") {
            Toggle("只有部分正文", isOn: $partial).toggleStyle(.paperSwitch).font(.ui(13))
            Spacer()
            ActionButton(title: "取消", face: .quiet) { showSupplement = false }.keyboardShortcut(.cancelAction)
            ActionButton(title: "保存正文", face: .solid) {
                if store.supplement(entry, with: bodyDraft, partial: partial) {
                    showSupplement = false
                    store.tab = .snapshot
                    Task { await store.sync() }
                }
            }
            .disabled(bodyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func sheet<Footer: View>(title: String, note: String, text: Binding<String>, label: String,
                                     @ViewBuilder footer: () -> Footer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.ui(18, .semibold))
            Text(note).font(.ui(12)).foregroundStyle(Palette.sub)
            TextEditor(text: text).font(.writing(15)).scrollContentBackground(.hidden)
                .padding(10)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(minHeight: 180).accessibilityLabel(label)
            Text("\(text.wrappedValue.count) 字").font(.ui(12)).foregroundStyle(Palette.sub)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                footer()
            }
        }
        .padding(22).frame(width: 500).background(Palette.paper).foregroundStyle(Palette.ink)
    }
}

/// 圆点加文字。颜色只是辅助，文字本身说清楚。
struct DotTag: View {
    let text: String
    let color: Color
    let ink: Color
    var weight: Font.Weight = .medium

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.ui(12, weight)).foregroundStyle(ink)
        }
        .frame(minHeight: 28)
    }
}

private struct AssessmentRow: View {
    let mark: Assessment

    var body: some View {
        let negative = mark.tone < 0
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Circle().fill(mark.tone > 0 ? Palette.goodBar : negative ? Palette.warnBar : Palette.fairBar)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(mark.label).font(.ui(13.5, .semibold)).frame(minWidth: 64, alignment: .leading)
            Text(mark.levelLabel).font(.ui(13.5, .semibold))
                .foregroundStyle(negative ? Palette.rust : Palette.teal)
                .frame(minWidth: 28, alignment: .leading)
            Text(mark.reason).font(.ui(13.5)).lineSpacing(3).foregroundStyle(Palette.sub)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
