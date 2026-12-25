import SwiftUI
import UIKit

/// Предпросмотр: как пост будет выглядеть с разметкой (жирный, курсив, спойлеры, цитаты).
struct PostPreviewView: View {
    @Environment(\.readerAppearance) private var appearance
    let subject: String
    let text: String
    let files: [Attachment]

    @Environment(\.dismiss) private var dismiss
    @AppStorage("postFontSize") private var postFontSize = 17.0
    @AppStorage("postMetadataFontSize") private var postMetadataFontSize = 12.0
    @AppStorage("lightFont") private var lightFont = false
    @ScaledMetric(relativeTo: .body) private var bodyScale = 17.0
    @State private var revealed = false
    @State private var selectionRequested = false

    private var hasSpoiler: Bool { text.lowercased().contains("[spoiler]") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("№ — ")
                            .font(.system(size: postMetadataFontSize, design: appearance.resolvedFontFamily.fontDesign).monospacedDigit())
                        Text("# Вы")
                            .font(.system(size: postMetadataFontSize, weight: .bold, design: appearance.resolvedFontFamily.fontDesign))
                            .foregroundStyle(appearance.palette.accent)
                        Spacer()
                        Text("сейчас").font(.system(size: postMetadataFontSize, design: appearance.resolvedFontFamily.fontDesign))
                    }
                    .foregroundStyle(appearance.palette.secondaryText)

                    if !subject.isEmpty {
                        Text(subject).font(.headline)
                    }

                    if !files.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(files) { file in
                                    AttachmentPreviewThumb(attachment: file)
                                }
                            }
                        }
                    }

                    if !text.isEmpty {
                        SelectableText(
                            html: Self.html(from: text),
                            revealed: revealed,
                            hasSpoiler: hasSpoiler,
                            size: CGFloat(postFontSize) * bodyScale / 17,
                            light: lightFont,
                            fontFamily: appearance.resolvedFontFamily,
                            palette: appearance.palette,
                            appearanceKey: appearance.cacheKey,
                            onReveal: { revealed = true },
                            onLink: { _ in },
                            requestSelection: $selectionRequested
                        )
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.palette.opPostSurface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                .overlay(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius).stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                .padding()

                if hasSpoiler {
                    Text("Спойлеры скрыты, нажмите на них, чтобы увидеть, как их откроет читатель.")
                        .font(.footnote)
                        .foregroundStyle(appearance.palette.secondaryText)
                        .padding(.horizontal)
                }
            }
            .background(appearance.palette.canvas.ignoresSafeArea())
            .toolbarBackground(appearance.palette.barSurface, for: .navigationBar)
            .toolbarColorScheme(appearance.colorScheme, for: .navigationBar)
            .navigationTitle("Предпросмотр")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }

    /// Разметка формы (`[b]`, `[i]`, …) в HTML того же вида, что отдаёт сайт.
    static func html(from raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let pairs: [(String, String)] = [
            ("[b]", "<strong>"), ("[/b]", "</strong>"),
            ("[i]", "<em>"), ("[/i]", "</em>"),
            ("[u]", "<span class=\"u\">"), ("[/u]", "</span>"),
            ("[s]", "<span class=\"s\">"), ("[/s]", "</span>"),
            ("[spoiler]", "<span class=\"spoiler\">"), ("[/spoiler]", "</span>"),
            ("[sup]", ""), ("[/sup]", ""), ("[sub]", ""), ("[/sub]", "")
        ]
        for (k, v) in pairs {
            s = s.replacingOccurrences(of: k, with: v, options: .caseInsensitive)
        }
        return s.replacingOccurrences(of: "\n", with: "<br>")
    }
}


/// Миниатюра вложения декодируется асинхронно и в небольшом разрешении:
/// повторные пересчёты body не декодируют исходный файл заново на главном потоке.
private struct AttachmentPreviewThumb: View {
    @Environment(\.readerAppearance) private var appearance
    let attachment: Attachment
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: attachment.isVideo ? "film" : "doc")
                    .font(.title2)
                    .foregroundStyle(appearance.palette.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(appearance.palette.surface)
            }
        }
        .frame(width: 100, height: 100)
        .clipShape(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
        .task(id: attachment.id) {
            guard !attachment.isVideo else { return }
            let data = attachment.data
            let worker = Task.detached(priority: .utility) { () -> UIImage? in
                guard !Task.isCancelled else { return nil }
                return ImageCache.decode(data, maxPixelSize: 512)
            }
            let decoded = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            image = decoded
        }
    }
}
