import SwiftUI
import UIKit

struct PostView: View {
    @Environment(\.readerAppearance) private var appearance
    let post: Post
    var board: String = ""
    var threadNum: Int = 0
    var showsReactions = false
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
    var onReplyWithQuote: (() -> Void)? = nil
    var translated: String? = nil
    var mine = false
    var toMine = false
    var filtered = false
    var onAllowPost: (() -> Void)? = nil
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @AppStorage("postFontSize") private var postFontSize = 17.0
    @AppStorage("postMetadataFontSize") private var postMetadataFontSize = 12.0
    @AppStorage("lightFont") private var lightFont = false
    @AppStorage("disableMedia") private var disableMedia = false
    @AppStorage("showReactions") private var showReactions = true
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
    @State private var showReplyOptions = false
    @State private var selectionRequested = false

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
        VStack(alignment: .leading, spacing: appearance.style == .modern ? (density == 0 ? 5 : (density == 2 ? 12 : 8)) : appearance.metrics.postSpacing(readingDensity: density)) {
            HStack {
                HStack(spacing: 6) {
                    Text("№ \(String(post.num))")
                        .font(.system(size: postMetadataFontSize, design: appearance.resolvedFontFamily.fontDesign).monospacedDigit())
                    if isOP {
                        Text("# OP")
                            .font(.system(size: postMetadataFontSize, weight: .bold, design: appearance.resolvedFontFamily.fontDesign))
                            .foregroundStyle(appearance.palette.quote)
                    }
                    if mine {
                        Text("# Вы")
                            .font(.system(size: postMetadataFontSize, weight: .bold, design: appearance.resolvedFontFamily.fontDesign))
                            .foregroundStyle(appearance.palette.link)
                    }
                    if toMine {
                        Text("→ вам")
                            .font(.system(size: postMetadataFontSize, weight: .bold, design: appearance.resolvedFontFamily.fontDesign))
                            .foregroundStyle(appearance.style == .modern ? Color.purple : appearance.palette.accent)
                    }
                    if filtered {
                        Text("Скрыт фильтром")
                            .font(.caption2.bold())
                            .foregroundStyle(appearance.palette.secondaryText)
                    }
                }
                Spacer()
                if density != 0 {
                    Text(post.dateText)
                        .font(.system(size: postMetadataFontSize, design: appearance.resolvedFontFamily.fontDesign))
                }
                if appearance.style == .modern, let reply = onReply {
                    Button { showReplyOptions = true } label: {
                        Image(systemName: "arrowshape.turn.up.left")
                            .font(.caption)
                            .padding(.leading, 6)
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog("Ответить на пост №\\(post.num)", isPresented: $showReplyOptions, titleVisibility: .visible) {
                        Button("Ответить") { reply() }
                        if let onReplyWithQuote {
                            Button("Ответить с цитатой") { onReplyWithQuote() }
                        }
                        Button("Отмена", role: .cancel) {}
                    }
                }
            }
            .foregroundStyle(appearance.palette.secondaryText)
            .contextMenu {
                if appearance.style != .modern, let reply = onReply {
                    Button(action: reply) {
                        Label("Ответить", systemImage: "arrowshape.turn.up.left")
                    }
                    if let onReplyWithQuote {
                        Button(action: onReplyWithQuote) {
                            Label("Ответить с цитатой", systemImage: "quote")
                        }
                    }
                }
                Button {
                    let content = [post.subject, post.plain].filter { !$0.isEmpty }.joined(separator: "\n")
                    UIPasteboard.general.string = content
                } label: {
                    Label("Скопировать целиком", systemImage: "doc.on.doc")
                }
                Button { selectionRequested = true } label: {
                    Label("Выбрать часть текста", systemImage: "text.cursor")
                }
                if !isOffline, !board.isEmpty,
                   let url = API.shared.webURL(
                       board: board,
                       threadNum: threadNum > 0 ? threadNum : post.num,
                       postNum: post.num
                   ) {
                    Button {
                        UIPasteboard.general.url = url
                    } label: {
                        Label("Скопировать ссылку на пост", systemImage: "link")
                    }
                }
                if filtered, let allowPost = onAllowPost {
                    Button(action: allowPost) {
                        Label("Не скрывать этот пост", systemImage: "eye")
                    }
                }
            }

            if post.displayName != nil || post.trip != nil || post.posterID != nil || post.countryFlagEmoji != nil || post.countryName != nil || post.boardFlagCode != nil || (!isOffline && !PrivacyMode.isEnabled && post.iconPath != nil) || post.capcode != nil {
                HStack(spacing: 6) {
                    if !isOffline, !PrivacyMode.isEnabled, FourChan.isFour(board), let code = post.countryCode, code.uppercased() != "XX",
                       let flagURL = URL(string: "https://s.4cdn.org/image/country/\(code).gif") {
                        RemoteImage(url: flagURL, contentMode: .fit, showsBackground: false, maxPixelSize: 48, allowsNetwork: true)
                            .frame(width: 18, height: 13)
                            .accessibilityLabel(post.countryName ?? "Флаг страны")
                    } else if !isOffline, !PrivacyMode.isEnabled, let flagPath = post.flagPath, let flagURL = API.shared.url(flagPath) {
                        RemoteImage(url: flagURL, contentMode: .fit, showsBackground: false, maxPixelSize: 48, allowsNetwork: true)
                            .frame(width: 18, height: 13)
                            .accessibilityLabel(post.countryName ?? "Флаг страны")
                    } else if let flag = post.countryFlagEmoji {
                        Text(flag).accessibilityLabel(post.countryName ?? "Флаг страны")
                    } else if let countryName = post.countryName {
                        Text(countryName).font(.caption2)
                    }
                    if let boardFlagCode = post.boardFlagCode {
                        if !isOffline, !PrivacyMode.isEnabled, FourChan.isFour(board),
                           let flagURL = URL(string: "https://s.4cdn.org/image/flags/\(FourChan.raw(board))/\(boardFlagCode).gif") {
                            RemoteImage(url: flagURL, contentMode: .fit, showsBackground: false, maxPixelSize: 48, allowsNetwork: true)
                                .frame(width: 18, height: 13)
                                .accessibilityLabel(post.boardFlagName ?? "Флаг доски")
                        } else {
                            Text(post.boardFlagName ?? boardFlagCode)
                                .font(.system(size: postMetadataFontSize * 0.85, design: appearance.resolvedFontFamily.fontDesign))
                        }
                    }
                    if !isOffline, !PrivacyMode.isEnabled, post.flagPath == nil, let iconPath = post.iconPath, let iconURL = API.shared.url(iconPath) {
                        RemoteImage(url: iconURL, contentMode: .fit, showsBackground: false, maxPixelSize: 48, allowsNetwork: true)
                            .frame(width: 18, height: 18)
                            .accessibilityLabel("Значок автора")
                    }
                    if let author = post.displayName {
                        Text(author).lineLimit(1).truncationMode(.middle)
                    }
                    if let trip = post.trip {
                        Text(trip).lineLimit(1).truncationMode(.middle)
                    }
                    if let posterID = post.posterID {
                        Text("ID: \(posterID)").lineLimit(1).truncationMode(.middle)
                    }
                    if let capcode = post.capcode {
                        Text(capcode.replacingOccurrences(of: "_", with: " ").capitalized).fontWeight(.semibold)
                    }
                }
                .font(.system(size: postMetadataFontSize, weight: .medium, design: appearance.resolvedFontFamily.fontDesign))
                .foregroundStyle(appearance.palette.secondaryText)
            }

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
                            ZStack(alignment: .topTrailing) {
                                Thumb(file: f, isOffline: isOffline)
                                    .contentShape(Rectangle())
                                    .onTapGesture { openFile(idx, f) }
                                if f.kind == .image || f.kind == .gif {
                                    ReverseImageSearchMenu(file: f).padding(4)
                                }
                            }
                        }
                    }
                }
            }

            if !post.plain.isEmpty && !mediaOnly {
                if translated != nil {
                    Text("перевод")
                        .font(.system(size: postMetadataFontSize * 0.85, design: appearance.resolvedFontFamily.fontDesign))
                        .foregroundStyle(appearance.palette.secondaryText)
                }
                SelectableText(
                    html: translated ?? post.html,
                    revealed: revealed,
                    hasSpoiler: translated == nil && hasSpoiler,
                    size: CGFloat(postFontSize) * bodyScale / 17,
                    light: lightFont,
                    fontFamily: appearance.resolvedFontFamily,
                    palette: appearance.palette,
                    appearanceKey: appearance.cacheKey,
                    onReveal: { revealed = true },
                    onLink: onLink,
                    requestSelection: $selectionRequested
                )
            }

            if showsReactions && showReactions && !mediaOnly {
                PostReactions(board: board, post: post)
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
        .padding(appearance.style == .modern ? (density == 0 ? 7 : (density == 2 ? 14 : 10)) : appearance.metrics.postPadding(readingDensity: density))
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(appearance.palette.primaryText)
        .background {
            if appearance.style == .modern {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(uiColor: .secondarySystemBackground))
            } else if appearance.style.isClassicBoardTheme {
                appearance.palette.opPostSurface
            } else {
                RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius)
                    .fill(isOP ? appearance.palette.opPostSurface : appearance.palette.replyPostSurface)
            }
        }
        .overlay(alignment: .bottom) {
            if appearance.style.isClassicBoardTheme {
                Rectangle()
                    .fill(appearance.palette.separator)
                    .frame(height: 1)
            }
        }
        .onChange(of: post.html) { _ in revealed = false }
        .onChange(of: post.files) { _ in inlineIdx = nil }
        .contextMenu {
            if appearance.style != .modern {
                if let reply = onReply {
                    Button(action: reply) {
                        Label("Ответить", systemImage: "arrowshape.turn.up.left")
                    }
                    if let onReplyWithQuote {
                        Button(action: onReplyWithQuote) {
                            Label("Ответить с цитатой", systemImage: "quote")
                        }
                    }
                }
                Button {
                    let content = [post.subject, post.plain].filter { !$0.isEmpty }.joined(separator: "\n")
                    UIPasteboard.general.string = content
                } label: {
                    Label("Копировать", systemImage: "doc.on.doc")
                }
                Button { selectionRequested = true } label: {
                    Label("Выбрать часть текста", systemImage: "text.cursor")
                }
                if !isOffline, !board.isEmpty,
                   let url = API.shared.webURL(
                       board: board,
                       threadNum: threadNum > 0 ? threadNum : post.num,
                       postNum: post.num
                   ) {
                    Button {
                        UIPasteboard.general.url = url
                    } label: {
                        Label("Скопировать ссылку на пост", systemImage: "link")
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
}

/// Реакции доступны только на досках, где сервер явно включил голосование.
/// Выбранная сторона хранится локально лишь как защита от повторного нажатия.
private struct PostReactions: View {
    @Environment(\.readerAppearance) private var appearance
    @AppStorage("postMetadataFontSize") private var postMetadataFontSize = 12.0
    let board: String
    let post: Post
    @State private var likes: Int
    @State private var dislikes: Int
    @State private var pending = false
    @State private var voted: String?
    @State private var notice: String?

    private var storageKey: String { "reaction-vote-\(board)-\(post.num)" }

    init(board: String, post: Post) {
        self.board = board
        self.post = post
        _likes = State(initialValue: max(0, post.likes ?? 0))
        _dislikes = State(initialValue: max(0, post.dislikes ?? 0))
        _voted = State(initialValue: UserDefaults.standard.string(forKey: "reaction-vote-\(board)-\(post.num)"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                reactionButton(count: likes, symbol: "hand.thumbsup", side: "like", tint: .green)
                reactionButton(count: dislikes, symbol: "hand.thumbsdown", side: "dislike", tint: .red)
                if pending { ProgressView().controlSize(.mini) }
            }
            if let notice {
                Text(notice).font(.caption2).foregroundStyle(appearance.palette.secondaryText)
            }
        }
        .padding(.top, 2)
        .onChange(of: post.likes) { value in likes = max(0, value ?? 0) }
        .onChange(of: post.dislikes) { value in dislikes = max(0, value ?? 0) }
    }

    private func reactionButton(count: Int, symbol: String, side: String, tint: Color) -> some View {
        Button { send(side) } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(count.formatted()).monospacedDigit()
            }
            .font(.system(size: postMetadataFontSize, weight: .medium, design: appearance.resolvedFontFamily.fontDesign))
            .foregroundStyle(voted == side ? tint : appearance.palette.secondaryText)
            .contentTransition(.numericText())
        }
        .buttonStyle(.plain)
        .disabled(pending || voted != nil)
        .accessibilityLabel(side == "like" ? "Нравится, \(count)" : "Не нравится, \(count)")
    }

    private func send(_ side: String) {
        guard !pending, voted == nil else { return }
        pending = true
        notice = nil
        Task {
            defer { pending = false }
            do {
                try await API.shared.vote(board: board, post: post.num, dislike: side == "dislike")
                voted = side
                UserDefaults.standard.set(side, forKey: storageKey)
                if side == "like" { likes += 1 } else { dislikes += 1 }
            } catch ReactionVoteError.alreadyVoted {
                voted = "unknown"
                UserDefaults.standard.set("unknown", forKey: storageKey)
                notice = "Голос уже был учтён сервером."
            } catch {
                notice = error.localizedDescription
            }
        }
    }
}

/// Быстрый обратный поиск изображения из карточки поста.
private struct ReverseImageSearchMenu: View {
    let file: MediaFile
    var body: some View {
        Menu {
            Button { open("google") } label: {
                Label("Найти похожее в Google", systemImage: "magnifyingglass")
            }
            Button { open("yandex") } label: {
                Label("Найти похожее в Яндексе", systemImage: "magnifyingglass")
            }
        } label: {
            Image(systemName: "viewfinder")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(Color.black.opacity(0.65), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Поиск изображения")
    }
    private func open(_ provider: String) {
        guard let imageURL = API.shared.url(file.path) else { return }
        var components = URLComponents(string: provider == "google"
            ? "https://lens.google.com/upload" : "https://yandex.com/images/search")
        if provider == "google" {
            components?.queryItems = [URLQueryItem(name: "url", value: imageURL.absoluteString)]
        } else {
            components?.queryItems = [
                URLQueryItem(name: "rpt", value: "imageview"),
                URLQueryItem(name: "url", value: imageURL.absoluteString)
            ]
        }
        guard let url = components?.url else { return }
        UIApplication.shared.open(url)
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
        ZStack(alignment: .topTrailing) {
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
            if file.kind == .image || file.kind == .gif {
                ReverseImageSearchMenu(file: file).padding(6)
            }
        }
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
