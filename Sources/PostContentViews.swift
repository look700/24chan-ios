import SwiftUI
import UIKit

struct PostView: View {
    let post: Post
    var replyCount: Int = 0
    var lookup: PostLookup? = nil
    var mediaOnly = false
    var expand = false
    var density = 1
    var hideMedia = false
    var isOffline = false
    let onOpen: (Int) -> Void
    var onReplies: () -> Void = {}
    var onLink: (Int) -> Void = { _ in }
    var onReply: (() -> Void)? = nil
    var translated: String? = nil
    var mine = false
    var toMine = false
    var filtered = false
    var onAllowPost: (() -> Void)? = nil
    var onHideAuthor: (() -> Void)? = nil

    @AppStorage("thumbSize") private var thumbSize = 110.0
    @AppStorage("postFontSize") private var postFontSize = 17.0
    @AppStorage("lightFont") private var lightFont = false
    @AppStorage("disableMedia") private var disableMedia = false
    @AppStorage("videoInline") private var videoInline = false
    @AppStorage("playerMuted") private var muted = false
    @AppStorage("muteVideosByDefault") private var muteVideosByDefault = false
    @State private var inlineMuted = false
    // читаются, чтобы дата в посте обновлялась после смены настроек
    @AppStorage("relativeTime") private var relativeTime = false
    @AppStorage("dateUS") private var dateUS = false
    @ScaledMetric(relativeTo: .body) private var bodyScale = 17.0
    @State private var revealed = false
    @State private var inlineIdx: Int?

    private func openFile(_ idx: Int, _ f: MediaFile) {
        if videoInline && f.kind == .video {
            inlineMuted = muteVideosByDefault || muted
            inlineIdx = idx
        } else {
            onOpen(idx)
        }
    }

    private var isOP: Bool { post.isOP || lookup?.firstNum == post.num }

    private var hasSpoiler: Bool { post.html.contains("spoiler") }

    var body: some View {
        VStack(alignment: .leading, spacing: density == 0 ? 5 : (density == 2 ? 12 : 8)) {
            HStack {
                HStack(spacing: 6) {
                    Text("№ \(String(post.num))")
                        .font(.caption.monospacedDigit())
                    if isOP {
                        Text("# OP")
                            .font(.caption.bold())
                            .foregroundStyle(Color.green)
                    }
                    if mine {
                        Text("# Вы")
                            .font(.caption.bold())
                            .foregroundStyle(Color.blue)
                    }
                    if toMine {
                        Text("→ вам")
                            .font(.caption.bold())
                            .foregroundStyle(Color.purple)
                    }
                    if filtered {
                        Text("Скрыт фильтром")
                            .font(.caption2.bold())
                            .foregroundStyle(Color.orange)
                    }
                }
                Spacer()
                if density != 0 {
                    Text(post.dateText)
                        .font(.caption)
                }
                if let reply = onReply {
                    Button(action: reply) {
                        Image(systemName: "arrowshape.turn.up.left")
                            .font(.caption)
                            .padding(.leading, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(.secondary)

            if !post.subject.isEmpty && !mediaOnly {
                Text(post.subject).font(.headline)
            }

            if videoInline, let i = inlineIdx, post.files.indices.contains(i),
               let url = resolvedMediaURL(for: post.files[i].path, offline: isOffline) {
                ZStack(alignment: .topTrailing) {
                    VideoPage(url: url, isActive: true, muted: inlineMuted)
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    HStack(spacing: 8) {
                        Button { inlineMuted.toggle() } label: {
                            Image(systemName: inlineMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.footnote)
                                .padding(8)
                                .background(Color.black.opacity(0.6), in: Circle())
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel(inlineMuted ? "Включить звук" : "Выключить звук")
                        Button { onOpen(i) } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.footnote)
                                .padding(8)
                                .background(Color.black.opacity(0.6), in: Circle())
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("Открыть видео на весь экран")
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                }
            }

            if !post.files.isEmpty && !hideMedia {
                if expand && !disableMedia {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(post.files.indices, id: \.self) { idx in
                            let f = post.files[idx]
                            ExpandedMedia(file: f, isOffline: isOffline) { openFile(idx, f) }
                        }
                    }
                } else {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(
                                minimum: CGFloat(thumbSize) * (mediaOnly ? 1.6 : 0.9),
                                maximum: CGFloat(thumbSize) * (mediaOnly ? 2.4 : 1.4)
                            ),
                            spacing: 8
                        )],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(post.files.indices, id: \.self) { idx in
                            let f = post.files[idx]
                            Thumb(file: f, isOffline: isOffline)
                                .contentShape(Rectangle())
                                .onTapGesture { openFile(idx, f) }
                        }
                    }
                }
            }

            if !post.plain.isEmpty && !mediaOnly {
                if translated != nil {
                    Text("перевод")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                SelectableText(
                    html: translated ?? post.html,
                    revealed: revealed,
                    hasSpoiler: translated == nil && hasSpoiler,
                    size: CGFloat(postFontSize) * bodyScale / 17,
                    light: lightFont,
                    onReveal: { revealed = true },
                    onLink: onLink
                )
            }

            if replyCount > 0 && !mediaOnly {
                HStack {
                    Spacer()
                    Button(action: onReplies) {
                        Text(repliesText(replyCount))
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(density == 0 ? 7 : (density == 2 ? 14 : 10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button {
                UIPasteboard.general.string = ">>\(post.num)"
            } label: {
                Label("Копировать цитату >>\(post.num)", systemImage: "number")
            }
            Button {
                let content = [post.subject, post.plain].filter { !$0.isEmpty }.joined(separator: "\n")
                UIPasteboard.general.string = content
            } label: {
                Label("Копировать текст поста", systemImage: "doc.on.doc")
            }

            if let hideAuthor = onHideAuthor, !post.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(role: .destructive, action: hideAuthor) {
                    Label("Скрыть автора «\(post.name)»", systemImage: "person.crop.circle.badge.xmark")
                }
            }

            if filtered, let allowPost = onAllowPost {
                Button(action: allowPost) {
                    Label("Не скрывать этот пост", systemImage: "eye")
                }
            }
        }
    }
}

/// Картинка на всю ширину вместо миниатюры (режим «Раскрывать картинки»).
struct ExpandedMedia: View {
    let file: MediaFile
    var isOffline: Bool = false
    let tap: () -> Void
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @AppStorage("blurThumbs") private var blur = false

    private var ratio: CGFloat {
        file.width > 0 && file.height > 0 ? CGFloat(file.width) / CGFloat(file.height) : 1
    }

    var body: some View {
        Group {
            if file.kind == .image, let url = resolvedMediaURL(for: file.path, offline: isOffline) {
                RemoteImage(url: url, contentMode: .fit, maxPixelSize: 3072)
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .blur(radius: blur ? 14 : 0)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Thumb(file: file, size: CGFloat(thumbSize), isOffline: isOffline)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
    }
}

/// «1 ответ», «2 ответа», «5 ответов».
func repliesText(_ n: Int) -> String {
    let last2 = n % 100
    let last = n % 10
    if last2 >= 11 && last2 <= 14 { return "\(n) ответов" }
    if last == 1 { return "\(n) ответ" }
    if last >= 2 && last <= 4 { return "\(n) ответа" }
    return "\(n) ответов"
}
