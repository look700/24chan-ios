import SwiftUI
import UIKit

// MARK: - Поле ввода с форматированием

final class TextController: ObservableObject {
    weak var textView: UITextView?

    func wrap(_ open: String, _ close: String) {
        guard let tv = textView else { return }
        let ns = (tv.text ?? "") as NSString
        let range = tv.selectedRange
        let sel = ns.substring(with: range)
        tv.text = ns.replacingCharacters(in: range, with: open + sel + close)
        tv.selectedRange = NSRange(location: range.location + open.utf16.count, length: sel.utf16.count)
        tv.delegate?.textViewDidChange?(tv)
        tv.becomeFirstResponder()
    }

    /// Цитирует все строки выделенного фрагмента; при пустом выделении —
    /// текущую строку. Диапазоны считаются в UTF-16, как требует UITextView.
    func quoteLine() {
        guard let tv = textView else { return }
        let ns = (tv.text ?? "") as NSString
        let selection = tv.selectedRange
        let start = min(max(0, selection.location), ns.length)
        let end = min(ns.length, start + selection.length)
        let firstLine = ns.lineRange(for: NSRange(location: start, length: 0))
        let lastPosition = end > start ? end - 1 : start
        let lastLine = ns.lineRange(for: NSRange(location: lastPosition, length: 0))
        let range = NSRange(
            location: firstLine.location,
            length: NSMaxRange(lastLine) - firstLine.location
        )
        let original = ns.substring(with: range)
        let hasTrailingNewline = original.hasSuffix("\n")
        var lines = original.components(separatedBy: "\n")
        if hasTrailingNewline { lines.removeLast() }
        let quoted = lines.map { ">" + $0 }.joined(separator: "\n")
            + (hasTrailingNewline ? "\n" : "")
        tv.text = ns.replacingCharacters(in: range, with: quoted)
        tv.selectedRange = NSRange(location: firstLine.location, length: quoted.utf16.count)
        tv.delegate?.textViewDidChange?(tv)
        tv.becomeFirstResponder()
    }
}

struct FormatTextView: UIViewRepresentable {
    @Binding var text: String
    let controller: TextController

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.font = UIFont.preferredFont(forTextStyle: .body)
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        tv.delegate = context.coordinator
        tv.text = text
        controller.textView = tv
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        controller.textView = tv
        if tv.text != text { tv.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: FormatTextView
        init(_ p: FormatTextView) { parent = p }
        func textViewDidChange(_ tv: UITextView) {
            parent.text = tv.text
        }
    }
}
