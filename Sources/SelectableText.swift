import SwiftUI
import UIKit

/// Текст поста с нормальным выделением: ручки, «Копировать», «Выбрать всё».
/// Внутри обычный UITextView, поэтому выделять можно любую часть текста.
struct SelectableText: UIViewRepresentable {
    let html: String
    let revealed: Bool
    let hasSpoiler: Bool
    let size: CGFloat
    let light: Bool
    var fontFamily: ReaderFontFamily = .system
    var palette: ReaderPalette = .fallback
    var appearanceKey: String = "default"
    let onReveal: () -> Void
    let onLink: (Int) -> Void
    @Binding var requestSelection: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.linkTextAttributes = [.foregroundColor: UIColor(palette.link)]
        tv.setContentHuggingPriority(.required, for: .vertical)
        tv.setContentCompressionResistancePriority(.required, for: .vertical)
        tv.delegate = context.coordinator

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        let c = context.coordinator
        c.onLink = onLink
        c.onReveal = onReveal
        tv.linkTextAttributes = [.foregroundColor: UIColor(palette.link)]
        c.needsReveal = hasSpoiler && !revealed
        if requestSelection {
            DispatchQueue.main.async {
                _ = tv.becomeFirstResponder()
                if let start = tv.position(from: tv.beginningOfDocument, offset: 0) {
                    tv.selectedTextRange = tv.textRange(from: start, to: start)
                }
                requestSelection = false
            }
        }

        if c.html != html || c.revealed != revealed || c.size != size || c.light != light
            || c.fontFamily != fontFamily || c.appearanceKey != appearanceKey {
            c.html = html
            c.revealed = revealed
            c.size = size
            c.light = light
            c.fontFamily = fontFamily
            c.appearanceKey = appearanceKey
            tv.attributedText = Self.render(
                html: html,
                revealed: revealed,
                size: size,
                light: light,
                fontFamily: fontFamily,
                palette: palette
            )
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        var width = proposal.width ?? UIScreen.main.bounds.width
        if !width.isFinite || width <= 0 { width = UIScreen.main.bounds.width }
        let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fit.height))
    }

    /// Переводит разметку поста (SwiftUI AttributedString) в NSAttributedString для UITextView.
    static func render(
        html: String,
        revealed: Bool,
        size: CGFloat,
        light: Bool,
        fontFamily: ReaderFontFamily = .system,
        palette: ReaderPalette = .fallback
    ) -> NSAttributedString {
        let source = styledComment(html: html, revealSpoilers: revealed, palette: palette)
        let weight: UIFont.Weight = light ? .light : .regular
        let baseFont: UIFont
        switch fontFamily {
        case .monospaced:
            baseFont = UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        case .rounded:
            let system = UIFont.systemFont(ofSize: size, weight: weight)
            baseFont = UIFont(descriptor: system.fontDescriptor.withDesign(.rounded) ?? system.fontDescriptor, size: size)
        case .serif:
            let system = UIFont.systemFont(ofSize: size, weight: weight)
            baseFont = UIFont(descriptor: system.fontDescriptor.withDesign(.serif) ?? system.fontDescriptor, size: size)
        case .styleDefault, .system:
            baseFont = UIFont.systemFont(ofSize: size, weight: weight)
        }
        let out = NSMutableAttributedString()

        for run in source.runs {
            let text = String(source[run.range].characters)
            var font = baseFont
            if let intent = run.inlinePresentationIntent {
                var traits: UIFontDescriptor.SymbolicTraits = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if !traits.isEmpty, let d = baseFont.fontDescriptor.withSymbolicTraits(traits) {
                    font = UIFont(descriptor: d, size: size)
                }
            }
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor(palette.primaryText)
            ]
            if let c = run.foregroundColor { attrs[.foregroundColor] = UIColor(c) }
            if let bg = run.backgroundColor { attrs[.backgroundColor] = UIColor(bg) }
            if run.strikethroughStyle != nil {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if run.underlineStyle != nil {
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if let link = run.link { attrs[.link] = link }
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        return out
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var html: String?
        var revealed: Bool?
        var size: CGFloat?
        var light: Bool?
        var fontFamily: ReaderFontFamily?
        var appearanceKey: String?
        var needsReveal = false
        var onLink: (Int) -> Void = { _ in }
        var onReveal: () -> Void = {}

        @objc func tapped() {
            if needsReveal { onReveal() }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }

        func textView(
            _ textView: UITextView,
            shouldInteractWith URL: URL,
            in characterRange: NSRange,
            interaction: UITextItemInteraction
        ) -> Bool {
            if URL.scheme == "reply" {
                if interaction == .invokeDefaultAction,
                   let n = Int(URL.absoluteString.replacingOccurrences(of: "reply://", with: "")) {
                    onLink(n)
                }
                return false
            }
            return true
        }
    }
}
