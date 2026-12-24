import Foundation

/// Поддержка 4chan. Доски 4chan в приложении имеют идентификатор вида «4:g»,
/// чтобы не путаться с досками 2ch (например, /b/ есть и там и там).
/// Ответы публичного API 4chan превращаются в формат, который уже понимает приложение.
enum FourChan {
    static let prefix = "4:"
    static let apiHost = "https://a.4cdn.org"
    static let imgHost = "https://i.4cdn.org"
    static let webHost = "https://boards.4chan.org"

    static func isFour(_ board: String) -> Bool { board.hasPrefix(prefix) }

    static func raw(_ board: String) -> String {
        isFour(board) ? String(board.dropFirst(prefix.count)) : board
    }

    static func webURL(board: String, num: Int) -> URL? {
        URL(string: "\(webHost)/\(raw(board))/thread/\(num)")
    }

    // MARK: Доски

    private static let categoryOrder = [
        "Японская культура", "Игры", "Интересы", "Творчество", "Разное", "Разное (18+)", "Для взрослых (18+)"
    ]

    private static let categories: [String: String] = {
        let table: [(String, [String])] = [
            ("Японская культура", ["a", "c", "w", "m", "cgl", "cm", "f", "n", "jp", "vt", "vm"]),
            ("Игры", ["v", "vg", "vmg", "vp", "vr", "vrpg", "vst"]),
            ("Интересы", ["co", "g", "tv", "k", "o", "an", "tg", "sp", "xs", "pw", "sci", "his", "int", "out", "toy"]),
            ("Творчество", ["i", "po", "p", "ck", "ic", "wg", "lit", "mu", "fa", "3", "gd", "diy", "wsg", "qst"]),
            ("Разное", ["biz", "trv", "fit", "x", "adv", "lgbt", "mlp", "news", "wsr", "vip"]),
            ("Разное (18+)", ["b", "r9k", "pol", "bant", "soc", "s4s"]),
            ("Для взрослых (18+)", ["s", "hc", "hm", "h", "e", "u", "d", "y", "t", "hr", "gif", "aco", "r"])
        ]
        var map: [String: String] = [:]
        for (cat, ids) in table { for id in ids { map[id] = cat } }
        return map
    }()

    static func parseBoards(_ data: Data) -> [Board]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["boards"] as? [[String: Any]] else { return nil }
        var list: [Board] = []
        for b in arr {
            guard let id = b["board"] as? String else { continue }
            let title = (b["title"] as? String) ?? id
            let worksafe = (b["ws_board"] as? Int ?? 1) == 1
            var cat = categories[id] ?? (worksafe ? "Разное" : "Разное (18+)")
            if !worksafe && !cat.contains("18+") { cat = "Для взрослых (18+)" }
            let info = cleanHTML((b["meta_description"] as? String) ?? "")
            list.append(Board(id: prefix + id, name: cleanHTML(title), category: cat, info: info))
        }
        func order(_ c: String) -> Int { categoryOrder.firstIndex(of: c) ?? 99 }
        list.sort { (order($0.category), $0.id) < (order($1.category), $1.id) }
        return list.isEmpty ? nil : list
    }

    // MARK: Преобразование ответов

    private static func intValue(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func fileDict(_ p: [String: Any], board: String) -> [String: Any]? {
        guard let tim = intValue(p["tim"]), let ext = p["ext"] as? String else { return nil }
        if intValue(p["filedeleted"]) == 1 { return nil }
        let b = raw(board)
        let filename = (p["filename"] as? String) ?? String(tim)
        return [
            "path": "\(imgHost)/\(b)/\(tim)\(ext)",
            "thumbnail": "\(imgHost)/\(b)/\(tim)s.jpg",
            "fullname": cleanHTML(filename) + ext,
            "size": (intValue(p["fsize"]) ?? 0) / 1024,
            "width": intValue(p["w"]) ?? 0,
            "height": intValue(p["h"]) ?? 0
        ]
    }

    private static func convertHTML(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: "<wbr>", with: "")
        t = t.replacingOccurrences(of: "<span class=\"quote\">", with: "<span class=\"unkfunc\">")
        t = t.replacingOccurrences(of: "<span class=\"deadlink\">", with: "<span>")
        t = t.replacingOccurrences(of: "<s>", with: "<span class=\"spoiler\">")
        t = t.replacingOccurrences(of: "</s>", with: "</span>")
        return t
    }

    private static func convertPost(_ p: [String: Any], board: String, isOP: Bool) -> [String: Any] {
        let name = (p["name"] as? String) ?? "Anonymous"
        var out: [String: Any] = [
            "num": intValue(p["no"]) ?? 0,
            "subject": (p["sub"] as? String) ?? "",
            "name": name,
            "date": (p["now"] as? String) ?? "",
            "timestamp": intValue(p["time"]) ?? 0,
            "comment": convertHTML((p["com"] as? String) ?? ""),
            "op": isOP ? 1 : 0
        ]
        for key in ["trip", "id", "country", "country_name", "board_flag", "flag_name", "capcode"] {
            if let value = p[key] as? String, !value.isEmpty { out[key] = value }
        }
        if let f = fileDict(p, board: board) { out["files"] = [f] }
        return out
    }

    static func threadJSON(_ data: Data, board: String) throws -> Data {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let posts = root["posts"] as? [[String: Any]], !posts.isEmpty else {
            throw APIError.empty
        }
        let converted = posts.enumerated().map { convertPost($1, board: board, isOP: $0 == 0) }
        return try JSONSerialization.data(withJSONObject: ["threads": [["posts": converted]]])
    }

    static func catalogJSON(_ data: Data, board: String, byNum: Bool) throws -> Data {
        guard let pages = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw APIError.empty
        }
        var threads: [[String: Any]] = []
        for page in pages {
            for t in (page["threads"] as? [[String: Any]] ?? []) {
                var item = convertPost(t, board: board, isOP: true)
                item["posts_count"] = (intValue(t["replies"]) ?? 0) + 1
                item["files_count"] = (intValue(t["images"]) ?? 0) + (item["files"] != nil ? 1 : 0)
                item["views"] = 0
                threads.append(item)
            }
        }
        if byNum {
            threads.sort { (intValue($0["num"]) ?? 0) > (intValue($1["num"]) ?? 0) }
        }
        return try JSONSerialization.data(withJSONObject: ["threads": threads])
    }
}

/// Подпись доски для списков: «/g/» для 2ch и «4chan /g/» для 4chan.
func displayBoard(_ id: String) -> String {
    FourChan.isFour(id) ? "4chan /\(FourChan.raw(id))/" : "/\(id)/"
}
