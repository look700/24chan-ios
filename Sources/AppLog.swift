import SwiftUI
import UIKit

/// Журнал событий: последние сетевые ошибки, ошибки разбора и отправки.
/// Токены, пасскоды и тексты постов сюда не пишутся. В режиме паранойи журнал не ведётся.
final class AppLog: ObservableObject {
    static let shared = AppLog()

    struct Entry: Identifiable, Codable {
        var id = UUID()
        let date: Date
        let tag: String
        let text: String
    }

    @Published private(set) var entries: [Entry] = []
    private let maxEntries = 150
    private let storageKey = "appLogEntries"

    private init() {
        if let d = UserDefaults.standard.data(forKey: storageKey),
           let v = try? JSONDecoder().decode([Entry].self, from: d) {
            entries = v
        }
    }

    /// Можно вызывать из любого потока.
    static func add(_ tag: String, _ text: String) {
        if UserDefaults.standard.bool(forKey: "paranoia") { return }
        let clipped = String(text.prefix(500))
        DispatchQueue.main.async { shared.append(tag, clipped) }
    }

    private func append(_ tag: String, _ text: String) {
        // одинаковая подряд идущая запись не дублируется
        if let last = entries.last, last.tag == tag, last.text == text { return }
        entries.append(Entry(date: Date(), tag: tag, text: text))
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
        persist()
    }

    func clear() {
        entries = []
        persist()
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(d, forKey: storageKey)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "dd.MM HH:mm:ss"
        return f
    }()

    static func timeText(_ d: Date) -> String { timeFormatter.string(from: d) }

    /// Текст, который удобно отправить разработчику.
    var report: String {
        var lines: [String] = []
        lines.append("\(AppInfo.name) · сборка \(BuildStamp.run) · \(BuildStamp.commit) · \(BuildStamp.date)")
        lines.append("iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)")
        lines.append("Сайт: \(API.shared.host) · источник: \(UserDefaults.standard.string(forKey: "source") ?? "2ch")")
        lines.append("")
        if entries.isEmpty { lines.append("(журнал пуст)") }
        for e in entries {
            lines.append("\(Self.timeText(e.date)) [\(e.tag)] \(e.text)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Экран журнала в настройках.
struct LogView: View {
    @Environment(\.readerAppearance) private var appearance
    @ObservedObject private var log = AppLog.shared
    @State private var copied = false

    var body: some View {
        List {
            Section {
                if log.entries.isEmpty {
                    Text("Журнал пуст. Здесь появятся сетевые ошибки, ошибки разбора и ответы сайта при отправке постов.")
                        .font(.footnote)
                        .foregroundStyle(appearance.palette.secondaryText)
                }
                ForEach(log.entries.reversed()) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(AppLog.timeText(e.date)) · \(e.tag)")
                            .font(.caption2)
                            .foregroundStyle(appearance.palette.secondaryText)
                        Text(e.text)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("Токены, пасскоды и тексты ваших постов в журнал не попадают. В режиме паранойи журнал не ведётся.")
            }
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .tint(appearance.palette.accent)
        .background(appearance.palette.canvas)
        .toolbarBackground(appearance.palette.barSurface, for: .navigationBar)
        .toolbarColorScheme(appearance.colorScheme, for: .navigationBar)
        .navigationTitle("Журнал")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = log.report
                        copied = true
                    } label: {
                        Label("Скопировать всё", systemImage: "doc.on.doc")
                    }
                    Button(role: .destructive) {
                        log.clear()
                    } label: {
                        Label("Очистить", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("Скопировано", isPresented: $copied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Отчёт в буфере обмена. Вставьте его в сообщение.")
        }
    }
}
