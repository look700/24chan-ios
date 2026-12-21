import SwiftUI
import UIKit

/// Предпросмотр: как пост будет выглядеть с разметкой (жирный, курсив, спойлеры, цитаты).
struct PostPreviewView: View {
    let subject: String
    let text: String
    let files: [Attachment]

    @Environment(\.dismiss) private var dismiss
    @AppStorage("postFontSize") private var postFontSize = 17.0
    @AppStorage("lightFont") private var lightFont = false
    @ScaledMetric(relativeTo: .body) private var bodyScale = 17.0
    @State private var revealed = false

    private var hasSpoiler: Bool { text.lowercased().contains("[spoiler]") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("№ — ")
                            .font(.caption.monospacedDigit())
                        Text("# Вы")
                            .font(.caption.bold())
                            .foregroundStyle(Color.blue)
                        Spacer()
                        Text("сейчас").font(.caption)
                    }
                    .foregroundStyle(.secondary)

                    if !subject.isEmpty {
                        Text(subject).font(.headline)
                    }

                    if !files.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(files) { f in
                                    if let img = UIImage(data: f.data), !f.isVideo {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 100, height: 100)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    } else {
                                        Image(systemName: f.isVideo ? "film" : "doc")
                                            .font(.title2)
                                            .frame(width: 100, height: 100)
                                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                                    }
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
                            onReveal: { revealed = true },
                            onLink: { _ in }
                        )
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding()

                if hasSpoiler {
                    Text("Спойлеры скрыты, нажмите на них, чтобы увидеть, как их откроет читатель.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
            }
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
