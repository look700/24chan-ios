import SwiftUI

// Regex-компиляция выполняется один раз, а не для каждого поста в длинном треде.
private let htmlBreakRegex = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive])
private let htmlParagraphEndRegex = try! NSRegularExpression(pattern: "</p>", options: [.caseInsensitive])
private let htmlTagStripRegex = try! NSRegularExpression(pattern: "<[^>]+>")
private let numericEntityRegex = try! NSRegularExpression(pattern: "&#([xX]?)([0-9a-fA-F]+);")
private let dataNumReferenceRegex = try! NSRegularExpression(pattern: #"data-num="(\d+)""#)
private let replyReferenceRegex = try! NSRegularExpression(pattern: #">>(\d+)"#)

/// Превращает HTML комментария (Makaba) в простой текст.
func cleanHTML(_ html: String) -> String {
    var value = html
    value = htmlBreakRegex.stringByReplacingMatches(
        in: value, range: NSRange(location: 0, length: (value as NSString).length), withTemplate: "\n"
    )
    value = htmlParagraphEndRegex.stringByReplacingMatches(
        in: value, range: NSRange(location: 0, length: (value as NSString).length), withTemplate: "\n"
    )
    value = htmlTagStripRegex.stringByReplacingMatches(
        in: value, range: NSRange(location: 0, length: (value as NSString).length), withTemplate: ""
    )
    return decodeEntities(value).trimmingCharacters(in: .whitespacesAndNewlines)
}

func decodeEntities(_ s: String) -> String {
    guard s.contains("&") else { return s }
    var out = s

    // Числовые: &#39; &#x27;
    do {
        let ns = out as NSString
        let matches = numericEntityRegex.matches(in: out, range: NSRange(location: 0, length: ns.length))
        var result = out
        for m in matches.reversed() {
            let isHex = ns.substring(with: m.range(at: 1)).lowercased() == "x"
            let digits = ns.substring(with: m.range(at: 2))
            if let code = UInt32(digits, radix: isHex ? 16 : 10),
               let scalar = Unicode.Scalar(code),
               let r = Range(m.range, in: result) {
                result.replaceSubrange(r, with: String(Character(scalar)))
            }
        }
        out = result
    }

    let named: [String: String] = [
        "&gt;": ">", "&lt;": "<", "&quot;": "\"", "&apos;": "'",
        "&nbsp;": " ", "&hellip;": "…", "&mdash;": "—", "&ndash;": "–"
    ]
    for (k, v) in named {
        out = out.replacingOccurrences(of: k, with: v)
    }
    return out.replacingOccurrences(of: "&amp;", with: "&")
}

/// Раскрашивает цитаты (>текст — зелёным) и делает ссылки >>123 кликабельными.
func styledComment(_ plain: String, palette: ReaderPalette = .fallback) -> AttributedString {
    var result = AttributedString()
    let lines = plain.components(separatedBy: "\n")
    let re = replyReferenceRegex

    for (i, line) in lines.enumerated() {
        let isQuote = line.hasPrefix(">") && !line.hasPrefix(">>")

        func segment(_ text: String) -> AttributedString {
            var a = AttributedString(text)
            if isQuote { a.foregroundColor = palette.quote }
            return a
        }

        let ns = line as NSString
        var cursor = 0
        for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                result += segment(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            }
            let num = ns.substring(with: m.range(at: 1))
            var link = AttributedString(ns.substring(with: m.range))
            link.foregroundColor = palette.link
            if let url = URL(string: "reply://\(num)") { link.link = url }
            result += link
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            result += segment(ns.substring(from: cursor))
        }
        if i < lines.count - 1 {
            result += AttributedString("\n")
        }
    }
    return result
}

/// Номера постов, на которые ссылается комментарий (по data-num в HTML и по >>123 в тексте).
func extractRefs(html: String, plain: String) -> [Int] {
    var result: [Int] = []
    var seen = Set<Int>()
    func collect(_ re: NSRegularExpression, in text: String) {
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if let n = Int(ns.substring(with: m.range(at: 1))), seen.insert(n).inserted {
                result.append(n)
            }
        }
    }
    collect(dataNumReferenceRegex, in: html)
    collect(replyReferenceRegex, in: plain)
    return result
}

// MARK: - Разметка поста: жирный, курсив, спойлеры, ссылки

private struct MarkupStyle {
    var bold = false
    var italic = false
    var strike = false
    var underline = false
    var spoiler = false
    var quote = false
    var href: URL?
}

private let tagRegex = try! NSRegularExpression(pattern: "<(/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>")
private let replyRegex = try! NSRegularExpression(pattern: ">>(\\d+)")
private let urlRegex = try! NSRegularExpression(pattern: "https?://[^\\s<>\"']+")

private let hrefAttributeRegex = try! NSRegularExpression(
    pattern: #"href\s*=\s*(?:"([^"]*)"|'([^']*)')"#,
    options: [.caseInsensitive]
)
private let classAttributeRegex = try! NSRegularExpression(
    pattern: #"class\s*=\s*(?:"([^"]*)"|'([^']*)')"#,
    options: [.caseInsensitive]
)

private func htmlAttribute(_ name: String, in attrs: String) -> String? {
    let regex: NSRegularExpression
    switch name.lowercased() {
    case "href": regex = hrefAttributeRegex
    case "class": regex = classAttributeRegex
    default: return nil
    }
    let ns = attrs as NSString
    guard let m = regex.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)) else { return nil }
    for i in 1...2 where m.range(at: i).location != NSNotFound {
        return ns.substring(with: m.range(at: i))
    }
    return nil
}

/// Полная разметка поста из HTML. Спойлеры скрыты, пока revealSpoilers = false.
func styledComment(html: String, revealSpoilers: Bool, palette: ReaderPalette = .fallback) -> AttributedString {
    var out = AttributedString()
    var style = MarkupStyle()
    var stack: [(name: String, saved: MarkupStyle)] = []
    var lineStart = true
    var lineQuote = false

    func decorate(_ text: String, _ st: MarkupStyle, quote: Bool) -> AttributedString {
        var a = AttributedString(text)
        var intent: InlinePresentationIntent = []
        if st.bold { intent.insert(.stronglyEmphasized) }
        if st.italic { intent.insert(.emphasized) }
        if !intent.isEmpty { a.inlinePresentationIntent = intent }
        if st.strike { a.strikethroughStyle = .single }
        if st.underline { a.underlineStyle = .single }
        if quote { a.foregroundColor = palette.quote }
        if st.spoiler {
            if revealSpoilers {
                a.backgroundColor = palette.separator.opacity(0.25)
            } else {
                // The mask is an opaque, theme-specific color distinct from the post
                // surface. Matching foreground/background prevents any glyph bleed-through.
                a.foregroundColor = palette.spoilerMask
                a.backgroundColor = palette.spoilerMask
            }
        }
        return a
    }

    func appendPlain(_ text: String, _ st: MarkupStyle, quote: Bool) {
        if let href = st.href {
            var a = decorate(text, st, quote: quote)
            a.link = href
            a.foregroundColor = palette.link
            a.underlineStyle = .single
            out += a
            return
        }
        // голые ссылки в тексте
        let ns = text as NSString
        var cursor = 0
        for m in urlRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var range = m.range
            // отрезаем знаки препинания в конце
            while range.length > 0, ".,;:!?)»".contains(ns.substring(with: NSRange(location: range.location + range.length - 1, length: 1))) {
                range.length -= 1
            }
            guard range.length > 0, let url = URL(string: ns.substring(with: range)) else { continue }
            if range.location > cursor {
                out += decorate(ns.substring(with: NSRange(location: cursor, length: range.location - cursor)), st, quote: quote)
            }
            var a = decorate(ns.substring(with: range), st, quote: quote)
            a.link = url
            a.foregroundColor = palette.link
            a.underlineStyle = .single
            out += a
            cursor = range.location + range.length
        }
        if cursor < ns.length {
            out += decorate(ns.substring(from: cursor), st, quote: quote)
        }
    }

    func appendSegment(_ part: String, _ st: MarkupStyle, quote: Bool) {
        // под скрытым спойлером ссылок не делаем, чтобы не выдать текст цветом
        if st.spoiler && !revealSpoilers {
            out += decorate(part, st, quote: quote)
            return
        }
        let ns = part as NSString
        var cursor = 0
        for m in replyRegex.matches(in: part, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                appendPlain(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), st, quote: quote)
            }
            let num = ns.substring(with: m.range(at: 1))
            var a = decorate(ns.substring(with: m.range), st, quote: quote)
            a.foregroundColor = palette.link
            if let url = URL(string: "reply://\(num)") { a.link = url }
            out += a
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            appendPlain(ns.substring(from: cursor), st, quote: quote)
        }
    }

    func emit(_ raw: String, _ st: MarkupStyle) {
        let text = decodeEntities(raw)
        guard !text.isEmpty else { return }
        let parts = text.components(separatedBy: "\n")
        for (i, part) in parts.enumerated() {
            if i > 0 {
                out += AttributedString("\n")
                lineStart = true
                lineQuote = false
            }
            guard !part.isEmpty else { continue }
            if lineStart {
                if part.hasPrefix(">") && !part.hasPrefix(">>") { lineQuote = true }
                lineStart = false
            }
            appendSegment(part, st, quote: st.quote || lineQuote)
        }
    }

    var source = html.replacingOccurrences(of: "^(\\s|<br\\s*/?>)+", with: "", options: [.regularExpression, .caseInsensitive])
    source = source.replacingOccurrences(of: "(\\s|<br\\s*/?>)+$", with: "", options: [.regularExpression, .caseInsensitive])

    let ns = source as NSString
    var cursor = 0
    for m in tagRegex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
        if m.range.location > cursor {
            emit(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), style)
        }
        cursor = m.range.location + m.range.length

        let closing = ns.substring(with: m.range(at: 1)) == "/"
        let name = ns.substring(with: m.range(at: 2)).lowercased()
        let attrs = ns.substring(with: m.range(at: 3))

        if closing {
            if name == "p" { emit("\n", style) }
            if let idx = stack.lastIndex(where: { $0.name == name }) {
                style = stack[idx].saved
                stack.removeSubrange(idx...)
            }
            continue
        }

        switch name {
        case "br":
            emit("\n", style)
        case "strong", "b":
            stack.append((name, style)); style.bold = true
        case "em", "i":
            stack.append((name, style)); style.italic = true
        case "u":
            stack.append((name, style)); style.underline = true
        case "s", "strike", "del":
            stack.append((name, style)); style.strike = true
        case "span":
            stack.append((name, style))
            let classes = (htmlAttribute("class", in: attrs) ?? "").split(separator: " ").map(String.init)
            if classes.contains("spoiler") { style.spoiler = true }
            if classes.contains("unkfunc") { style.quote = true }
            if classes.contains("u") { style.underline = true }
            if classes.contains("s") { style.strike = true }
        case "a":
            stack.append((name, style))
            if let href = htmlAttribute("href", in: attrs) {
                style.href = API.shared.externalURL(decodeEntities(href))
            }
        default:
            break
        }
    }
    if cursor < ns.length {
        emit(ns.substring(from: cursor), style)
    }
    return out
}
