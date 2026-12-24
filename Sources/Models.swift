import Foundation

// MARK: - Гибкое декодирование (Makaba иногда отдаёт числа строками)

extension KeyedDecodingContainer {
    func flexInt(_ key: Key) -> Int? {
        if let v = try? decode(Int.self, forKey: key) { return v }
        if let s = try? decode(String.self, forKey: key) { return Int(s) }
        if let d = try? decode(Double.self, forKey: key) { return Int(d) }
        return nil
    }

    func str(_ key: Key) -> String? {
        if let s = try? decode(String.self, forKey: key) { return s }
        if let i = try? decode(Int.self, forKey: key) { return String(i) }
        return nil
    }
}

private let postIconImageSourceRegex = try? NSRegularExpression(
    pattern: #"(?i)<img[^>]*src\s*=\s*["']([^"']+)["']"#
)

private let postDateFormatterUS: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US")
    f.dateFormat = "MM/dd/yy EEE h:mm a"
    return f
}()

private let relativeFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "ru_RU")
    f.unitsStyle = .short
    return f
}()

private let postDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "ru_RU")
    f.dateFormat = "dd.MM.yy EEE HH:mm"
    return f
}()

// MARK: - Доска

struct Board: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let category: String
    let info: String
    let enableLikes: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, category, info
        case enableLikes = "enable_likes"
    }

    init(id: String, name: String, category: String, info: String = "", enableLikes: Bool = false) {
        self.id = id
        self.name = name
        self.category = category
        self.info = info
        self.enableLikes = enableLikes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id) ?? ""
        name = c.str(.name) ?? ""
        let cat = c.str(.category) ?? ""
        category = cat.isEmpty ? "Прочее" : cat
        info = cleanHTML(c.str(.info) ?? "")
        enableLikes = (try? c.decode(Bool.self, forKey: .enableLikes))
            ?? ((c.flexInt(.enableLikes) ?? 0) != 0)
    }

    /// Список на случай, если API досок недоступен (по главной странице сайта).
    static let fallback: [Board] = {
        let table = """
Тематика|au:Автомобили,bi:Велосипеды,biz:Бизнес,bo:Книги,c:Комиксы,cc:Криптовалюты,em:Другие страны,fa:Мода и стиль,fiz:Физкультура,fl:Ин.языки,ftb:Футбол,hi:История,me:Медицина,mg:Магия,mlp:Пони,mo:Мотоциклы,mov:Фильмы,mu:Музыка,ne:Животные,psy:Психология,re:Религия,sci:Наука,sf:Науч. фантастика,kpop:K-Pop,sn:Паранормальное,sp:Спорт,spc:Космос,tv:Сериалы,un:Образование,w:Оружие,wh:Warhammer,wm:Военная техника,wp:Обои и хайрез,zog:Теории заговора
Творчество|de:Дизайн,di:Столовая,diy:Хобби,izd:Графомания,mus:Музыканты,pa:Живопись,p:Фотография,wrk:Работа
Политика и новости|po:Политика,news:Новости,int:International,hry:Х Р Ю
Техника и софт|ai:Искусственный интеллект,gd:Gamedev,hw:Комп. железо,mobi:Моб. устройства,pr:Программирование,ra:Радиотехника,s:Программы,t:Техника
Игры|bg:Настольные игры,cg:Консоли,es:Бесконечное лето,gacha:Гача-игры,gsg:Grand Strategy Games,ruvn:RU виз.новеллы,tes:The Elder Scrolls,v:Video Games,vg:Video Games General,wr:Текстовые РПГ
Взрослым (18+)|gg:Красивые девушки,sex:Секс и отношения,fag:Фагготрия
Японская культура|a:Аниме,fd:Фэндом,ja:Японская культура,ma:Манга,vn:Виз-ые новеллы
Разное (18+)|d:Дискуссии о Два.ч,b:Бред,soc:Общение,media:Анимация,r:Реквесты,rf:Убежище,o:Рисовач,man:Мужикач,nf:NeuroFap
"""
        var result: [Board] = []
        var seen = Set<String>()
        for line in table.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let cat = String(parts[0])
            for item in parts[1].split(separator: ",") {
                let kv = item.split(separator: ":", maxSplits: 1)
                guard kv.count == 2 else { continue }
                let id = String(kv[0])
                if seen.insert(id).inserted {
                    result.append(Board(id: id, name: String(kv[1]), category: cat))
                }
            }
        }
        return result
    }()
}

// MARK: - Медиафайл

enum MediaKind: Sendable {
    case image, gif, video, vlc, audio, other
}

struct MediaFile: Identifiable, Hashable, Decodable, Sendable {
    let path: String
    let thumbnail: String
    let name: String
    let size: Int        // в КБ (так отдаёт API)
    let width: Int
    let height: Int
    let duration: String

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case path, thumbnail, name, fullname, size, width, height, duration
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = c.str(.path) ?? ""
        thumbnail = c.str(.thumbnail) ?? ""
        let n = c.str(.fullname) ?? c.str(.name) ?? ""
        name = n.isEmpty ? (path as NSString).lastPathComponent : n
        size = c.flexInt(.size) ?? 0
        width = c.flexInt(.width) ?? 0
        height = c.flexInt(.height) ?? 0
        duration = c.str(.duration) ?? ""
    }

    init(path: String, thumbnail: String = "", name: String, size: Int, width: Int = 0, height: Int = 0, duration: String = "") {
        self.path = path
        self.thumbnail = thumbnail
        self.name = name
        self.size = size
        self.width = width
        self.height = height
        self.duration = duration
    }

    var ext: String { (path as NSString).pathExtension.lowercased() }

    var kind: MediaKind {
        switch ext {
        case "jpg", "jpeg", "png", "webp", "bmp", "heic", "heif", "avif", "tif", "tiff": return .image
        case "gif": return .gif
        case "mp4", "mov", "m4v": return .video
        case "webm", "mkv", "avi", "flv", "wmv", "ogv",
             "3gp", "3g2", "mpeg", "mpg", "m2v", "ts", "mts", "m2ts", "vob": return .vlc
        case "mp3", "m4a", "wav", "aac", "aiff", "aif", "caf", "wma", "mka", "opus", "flac", "ogg", "oga", "amr", "ac3", "dts", "ape", "wv": return .audio
        default: return .other
        }
    }

    var sizeText: String {
        size >= 1024 ? String(format: "%.1f МБ", Double(size) / 1024) : "\(size) КБ"
    }
}

// MARK: - Пост

struct Post: Identifiable, Hashable, Decodable, Sendable {
    let num: Int
    let subject: String
    let name: String
    let date: String
    let timestamp: Int
    let plain: String
    let html: String
    let isOP: Bool
    let refs: [Int]
    let files: [MediaFile]
    let likes: Int?
    let dislikes: Int?
    let trip: String?
    let posterID: String?
    let countryCode: String?
    let countryName: String?
    let boardFlagCode: String?
    let boardFlagName: String?
    let capcode: String?
    let iconPath: String?
    let flagPath: String?

    var id: Int { num }

    /// Показываем только заданное имя: стандартное «Аноним» не засоряет ленту.
    var displayName: String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              value.caseInsensitiveCompare("anonymous") != .orderedSame,
              value.caseInsensitiveCompare("аноним") != .orderedSame else { return nil }
        return value
    }

    enum CodingKeys: String, CodingKey {
        case num, subject, name, date, timestamp, comment, files, op, likes, dislikes
        case trip, id, posterID = "poster_id", userID = "user_id"
        case country, countryName = "country_name", flag, flagName = "flag_name", boardFlag = "board_flag", capcode, icon
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        num = c.flexInt(.num) ?? 0
        subject = cleanHTML(c.str(.subject) ?? "")
        let rawName = c.str(.name) ?? ""
        let cleanedName = cleanHTML(rawName).trimmingCharacters(in: .whitespacesAndNewlines)
        var embeddedPosterID: String?
        let idMarker = cleanedName.range(of: "ID:", options: .caseInsensitive)
        let nameBeforeID = idMarker.map { String(cleanedName[..<$0.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let hasGeneratedID = rawName.contains("id_tag_")
            || nameBeforeID.caseInsensitiveCompare("Аноним") == .orderedSame
            || nameBeforeID.caseInsensitiveCompare("Anonymous") == .orderedSame
        if hasGeneratedID, let range = idMarker {
            let value = String(cleanedName[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            embeddedPosterID = value.isEmpty ? nil : value
            name = nameBeforeID
        } else {
            name = cleanedName
        }
        date = c.str(.date) ?? ""
        timestamp = c.flexInt(.timestamp) ?? 0
        let rawComment = c.str(.comment) ?? ""
        plain = cleanHTML(rawComment)
        html = rawComment
        isOP = (c.flexInt(.op) ?? 0) == 1
        refs = extractRefs(html: rawComment, plain: plain)
        files = (try? c.decode([MediaFile].self, forKey: .files)) ?? []
        likes = c.flexInt(.likes)
        dislikes = c.flexInt(.dislikes)
        let tripValue = c.str(.trip)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        trip = tripValue.isEmpty ? nil : tripValue
        let idValue = (c.str(.posterID) ?? c.str(.id) ?? c.str(.userID) ?? embeddedPosterID ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        posterID = idValue.isEmpty ? nil : idValue
        let iconHTML = c.str(.icon) ?? ""
        let iconPathValue = Self.imagePath(from: iconHTML)
        iconPath = iconPathValue
        flagPath = iconPathValue?.lowercased().contains("/flags/") == true ? iconPathValue : nil
        let iconCountry = flagPath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        let countryValue = (c.str(.country) ?? c.str(.flag) ?? iconCountry ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        countryCode = countryValue.isEmpty ? nil : countryValue
        let countryLabel = c.str(.countryName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        countryName = countryLabel.isEmpty ? nil : countryLabel
        let boardFlagValue = c.str(.boardFlag)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        boardFlagCode = boardFlagValue.isEmpty ? nil : boardFlagValue
        let boardFlagLabel = c.str(.flagName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        boardFlagName = boardFlagLabel.isEmpty ? nil : boardFlagLabel
        let capcodeValue = c.str(.capcode)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        capcode = capcodeValue.isEmpty ? nil : capcodeValue
    }

    private static func imagePath(from html: String) -> String? {
        guard !html.isEmpty, let regex = postIconImageSourceRegex,
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { return nil }
        let value = String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.lowercased().hasPrefix("javascript:") else { return nil }
        return value
    }

    var countryFlagEmoji: String? {
        guard let countryCode, countryCode.uppercased() != "XX", countryCode.count == 2,
              countryCode.unicodeScalars.allSatisfy({ (65...90).contains(Int($0.value)) || (97...122).contains(Int($0.value)) }) else { return nil }
        let scalars = countryCode.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + Int($0.value)) }
        guard scalars.count == 2 else { return nil }
        return String(String.UnicodeScalarView(scalars))
    }

    var dateText: String {
        guard timestamp > 0 else { return date }
        let d = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let ud = UserDefaults.standard
        if ud.bool(forKey: "relativeTime") {
            return relativeFormatter.localizedString(for: d, relativeTo: Date())
        }
        return (ud.bool(forKey: "dateUS") ? postDateFormatterUS : postDateFormatter).string(from: d)
    }
}

// MARK: - Тред в каталоге

struct CatalogThread: Identifiable, Hashable, Decodable, Sendable {
    let num: Int
    let subject: String
    let plain: String
    let files: [MediaFile]
    let postsCount: Int
    let filesCount: Int
    let views: Int
    let timestamp: Int

    var id: Int { num }

    enum CodingKeys: String, CodingKey {
        case num, subject, comment, files
        case postsCount = "posts_count"
        case filesCount = "files_count"
        case views, timestamp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        num = c.flexInt(.num) ?? 0
        subject = cleanHTML(c.str(.subject) ?? "")
        plain = cleanHTML(c.str(.comment) ?? "")
        files = (try? c.decode([MediaFile].self, forKey: .files)) ?? []
        postsCount = c.flexInt(.postsCount) ?? 0
        filesCount = c.flexInt(.filesCount) ?? 0
        views = c.flexInt(.views) ?? 0
        timestamp = c.flexInt(.timestamp) ?? 0
    }

    var title: String {
        if !subject.isEmpty { return subject }
        let firstLine = plain.components(separatedBy: "\n").first ?? ""
        return firstLine.isEmpty ? "Тред №\(num)" : String(firstLine.prefix(60))
    }
}

/// Ссылка на тред для навигации.
struct ThreadRef: Hashable {
    let board: String
    let num: Int
    let title: String
    /// Необязательная точка входа в тред, например собственный пост из раздела «Мои посты».
    var targetPost: Int? = nil
    /// Открывать только постоянную локальную копию, не обращаясь к сайту.
    var isOffline: Bool = false
}
