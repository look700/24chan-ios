import SwiftUI
import Translation

/// Кусочки поста для перевода: текст переводится, а ссылки и номера постов остаются как есть.
enum TPiece {
    case text(lead: String, core: String, trail: String)
    case fixed(String)
    case link(href: String, label: String)
    case newline
}

enum TranslationPlan {
    private static let anchorRegex = try? NSRegularExpression(
        pattern: "<a\\s([^>]*)>(.*?)</a>",
        options: [.dotMatchesLineSeparators, .caseInsensitive]
    )
    private static let hrefRegex = try? NSRegularExpression(pattern: "href=\"([^\"]*)\"", options: .caseInsensitive)
    private static let keepRegex = try? NSRegularExpression(pattern: "https?://[^\\s<>\"]+|>>\\d+")

    private static func plainFragment(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(s)
    }

    /// Разбивает HTML поста на части: текст, ссылки, номера постов, переносы строк.
    static func pieces(html: String) -> [TPiece] {
        var result: [TPiece] = []
        let ns = html as NSString
        var cursor = 0

        func addText(_ fragment: String) {
            let plain = plainFragment(fragment)
            let lines = plain.components(separatedBy: "\n")
            for (i, raw) in lines.enumerated() {
                if i > 0 { result.append(.newline) }
                var line = raw
                if line.hasPrefix(">") && !line.hasPrefix(">>") {
                    result.append(.fixed(">"))
                    line.removeFirst()
                }
                addLine(line)
            }
        }

        func addLine(_ line: String) {
            guard !line.isEmpty else { return }
            let lns = line as NSString
            var pos = 0
            if let re = keepRegex {
                for m in re.matches(in: line, range: NSRange(location: 0, length: lns.length)) {
                    if m.range.location > pos {
                        addChunk(lns.substring(with: NSRange(location: pos, length: m.range.location - pos)))
                    }
                    result.append(.fixed(lns.substring(with: m.range)))
                    pos = m.range.location + m.range.length
                }
            }
            if pos < lns.length { addChunk(lns.substring(from: pos)) }
        }

        func addChunk(_ chunk: String) {
            let core = chunk.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty, core.rangeOfCharacter(from: .letters) != nil else {
                result.append(.fixed(chunk))
                return
            }
            let lead = String(chunk.prefix { $0 == " " || $0 == "\t" })
            let trail = String(chunk.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
            result.append(.text(lead: lead, core: core, trail: trail))
        }

        if let re = anchorRegex {
            for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                if m.range.location > cursor {
                    addText(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
                }
                cursor = m.range.location + m.range.length
                let attrs = ns.substring(with: m.range(at: 1))
                let label = plainFragment(ns.substring(with: m.range(at: 2)))
                var href = ""
                if let hr = hrefRegex,
                   let hm = hr.firstMatch(in: attrs, range: NSRange(location: 0, length: (attrs as NSString).length)) {
                    href = decodeEntities((attrs as NSString).substring(with: hm.range(at: 1)))
                }
                if label.hasPrefix(">>") || href.isEmpty || href.hasPrefix("#") {
                    // ссылка на пост: остаётся текстом «>>123»
                    result.append(.fixed(label))
                } else {
                    result.append(.link(href: href, label: label))
                }
            }
        }
        if cursor < ns.length { addText(ns.substring(from: cursor)) }
        return result
    }

    /// Тексты, которые нужно отдать переводчику: идентификатор «пост#часть» → текст.
    static func requests(num: Int, pieces: [TPiece]) -> [String: String] {
        var out: [String: String] = [:]
        for (i, p) in pieces.enumerated() {
            if case .text(_, let core, _) = p { out["\(num)#\(i)"] = core }
        }
        return out
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Собирает HTML поста из переведённых частей.
    static func assemble(_ pieces: [TPiece], num: Int, results: [String: String]) -> String {
        var out = ""
        for (i, p) in pieces.enumerated() {
            switch p {
            case .newline:
                out += "<br>"
            case .fixed(let s):
                out += esc(s)
            case .link(let href, let label):
                let safe = href.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "\"", with: "&quot;")
                out += "<a href=\"\(safe)\">\(esc(label))</a>"
            case .text(let lead, let core, let trail):
                out += esc(lead + (results["\(num)#\(i)"] ?? core) + trail)
            }
        }
        return out
    }
}

/// Невидимый помощник: переводит тексты встроенным переводчиком iOS (с английского на русский).
/// Работает на устройстве, нужна iOS 18 или новее; языковой пакет система предложит скачать сама.
@available(iOS 18.0, *)
struct TranslateHost: View {
    let requests: [String: String]
    let trigger: Int
    let onResult: ([String: String]) -> Void
    let onFail: (String) -> Void

    @State private var config: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .onChange(of: trigger) { _ in
                if config == nil {
                    config = TranslationSession.Configuration(
                        source: Locale.Language(identifier: "en"),
                        target: Locale.Language(identifier: "ru")
                    )
                } else {
                    config?.invalidate()
                }
            }
            .translationTask(config) { session in
                let items = requests
                do {
                    var result: [String: String] = [:]
                    if !items.isEmpty {
                        let batch = items.map {
                            TranslationSession.Request(sourceText: $0.value, clientIdentifier: $0.key)
                        }
                        let responses = try await session.translations(from: batch)
                        for r in responses {
                            if let id = r.clientIdentifier { result[id] = r.targetText }
                        }
                    }
                    await MainActor.run { onResult(result) }
                } catch {
                    let text = error.localizedDescription
                    await MainActor.run { onFail(text) }
                }
            }
    }
}
