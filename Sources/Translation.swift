import SwiftUI
import Translation

/// Кусочки поста для перевода: текст переводится, а ссылки и номера постов остаются как есть.
enum TPiece {
    case text(lead: String, core: String, trail: String)
    case fixed(String)
    case markup(String)
    case link(href: String, label: String)
    case newline
}

enum TranslationPlan {
    private static let anchorRegex = try? NSRegularExpression(
        pattern: "<a\\b((?:[^>\"']|\"[^\"]*\"|'[^']*')*)>(.*?)</a\\s*>",
        options: [.dotMatchesLineSeparators, .caseInsensitive]
    )
    private static let hrefRegex = try? NSRegularExpression(
        pattern: "href\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))",
        options: .caseInsensitive
    )
    private static let keepRegex = try? NSRegularExpression(pattern: "\u{E000}[0-9A-F]+\u{E001}|https?://[^\\s<>\"']+|>>\\d+")

    private static func plainFragment(_ html: String, preserveFormatting: Bool = true) -> String {
        var s = html
        s = s.replacingOccurrences(
            of: "<(script|style)\\b[^>]*>[\\s\\S]*?</\\1\\s*>",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(
            of: "</(p|div|li|blockquote|h[1-6])\\s*>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        if preserveFormatting,
           let formatting = try? NSRegularExpression(
                pattern: "</?(b|strong|i|em|u|s|strike|del)\\s*>|<span\\b[^>]*>|</span\\s*>",
                options: .caseInsensitive
           ) {
            let ns = s as NSString
            let classRegex = try? NSRegularExpression(
                pattern: "class\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')",
                options: .caseInsensitive
            )
            for match in formatting.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let rawTag = ns.substring(with: match.range)
                let lower = rawTag.lowercased()
                let markup: String
                if lower.hasPrefix("</span") {
                    markup = "</span>"
                } else if lower.hasPrefix("<span") {
                    var classes: [String] = []
                    if let classRegex,
                       let classMatch = classRegex.firstMatch(in: rawTag, range: NSRange(location: 0, length: (rawTag as NSString).length)) {
                        let attrs = rawTag as NSString
                        for group in 1...2 where classMatch.range(at: group).location != NSNotFound {
                            classes = attrs.substring(with: classMatch.range(at: group))
                                .split(whereSeparator: { $0.isWhitespace })
                                .map(String.init)
                            break
                        }
                    }
                    let safeClasses = classes.filter { ["spoiler", "unkfunc", "u", "s"].contains($0) }
                    markup = safeClasses.isEmpty
                        ? "<span>"
                        : "<span class=\"\(safeClasses.joined(separator: " "))\">"
                } else {
                    markup = lower
                }
                guard let range = Range(match.range, in: s) else { continue }
                // Не помещаем HTML внутрь маркера: следующий этап удаляет все теги.
                // Кодируем разметку в hex, чтобы она пережила очистку HTML.
                let encoded = markup.utf8.map { String(format: "%02X", $0) }.joined()
                s.replaceSubrange(range, with: "\u{E000}" + encoded + "\u{E001}")
            }
        }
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
                    let preserved = lns.substring(with: m.range)
                    if preserved.hasPrefix("\u{E000}"), preserved.hasSuffix("\u{E001}") {
                        let hex = String(preserved.dropFirst().dropLast())
                        var bytes: [UInt8] = []
                        var cursor = hex.startIndex
                        while cursor < hex.endIndex {
                            let next = hex.index(cursor, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
                            guard next > cursor, let byte = UInt8(hex[cursor..<next], radix: 16) else {
                                bytes.removeAll()
                                break
                            }
                            bytes.append(byte)
                            cursor = next
                        }
                        if let markup = String(bytes: bytes, encoding: .utf8), !markup.isEmpty {
                            result.append(.markup(markup))
                        }
                    } else {
                        result.append(.fixed(preserved))
                    }
                    pos = m.range.location + m.range.length
                }
            }
            if pos < lns.length { addChunk(lns.substring(from: pos)) }
        }

        func addChunk(_ chunk: String) {
            let core = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !core.isEmpty, core.rangeOfCharacter(from: .letters) != nil else {
                result.append(.fixed(chunk))
                return
            }
            // Сохраняем пробелы по краям, включая NBSP и табуляцию.
            let lead = String(chunk.prefix { $0.isWhitespace })
            let trail = String(chunk.reversed().prefix { $0.isWhitespace }.reversed())
            result.append(.text(lead: lead, core: core, trail: trail))
        }

        if let re = anchorRegex {
            for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                if m.range.location > cursor {
                    addText(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
                }
                cursor = m.range.location + m.range.length
                let attrs = ns.substring(with: m.range(at: 1))
                let label = plainFragment(ns.substring(with: m.range(at: 2)), preserveFormatting: false)
                var href = ""
                if let hr = hrefRegex,
                   let hm = hr.firstMatch(in: attrs, range: NSRange(location: 0, length: (attrs as NSString).length)) {
                    let attrString = attrs as NSString
                    for group in 1...3 where hm.range(at: group).location != NSNotFound {
                        href = decodeEntities(attrString.substring(with: hm.range(at: group)))
                        break
                    }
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
            case .markup(let tag):
                out += tag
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

/// Невидимый помощник: переводит текст на русский встроенным переводчиком iOS, автоматически определяя исходный язык.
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
                        source: nil,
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
                        // Стабильный порядок и небольшие пачки: длинные треды не
                        // отправляют тысячи сегментов в одну операцию.
                        let batch = items.keys.sorted().compactMap { key in
                            items[key].map {
                                TranslationSession.Request(sourceText: $0, clientIdentifier: key)
                            }
                        }
                        let batchSize = 40
                        for start in stride(from: 0, to: batch.count, by: batchSize) {
                            try Task.checkCancellation()
                            let end = min(start + batchSize, batch.count)
                            let responses = try await session.translations(from: Array(batch[start..<end]))
                            for response in responses {
                                if let id = response.clientIdentifier {
                                    result[id] = response.targetText
                                }
                            }
                        }
                    }
                    await MainActor.run { onResult(result) }
                } catch is CancellationError {
                    return
                } catch {
                    let text = error.localizedDescription
                    await MainActor.run { onFail(text) }
                }
            }
    }
}
