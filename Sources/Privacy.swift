import UIKit

// MARK: - Закрытие экрана

/// Закрывает содержимое приложения, когда оно уходит в фон (снимок в переключателе приложений)
/// и, по желанию, во время записи экрана или трансляции.
/// Работает на уровне окон UIKit, поэтому закрывает и полноэкранный просмотрщик медиа.
enum PrivacyShield {
    private static let blurTag = 0x5EC12E7
    private static let captureTag = 0x5EC12E8
    private static var installed = false

    private static func flag(_ key: String, _ fallback: Bool) -> Bool {
        (UserDefaults.standard.object(forKey: key) as? Bool) ?? fallback
    }

    static func install() {
        guard !installed else { return }
        installed = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            if flag("privacyBlur", true) { addCover(tag: blurTag, blur: true) }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            removeCover(tag: blurTag)
            refreshCapture()
        }
        nc.addObserver(forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main) { _ in
            refreshCapture()
        }
    }

    private static func refreshCapture() {
        let captured = UIScreen.main.isCaptured
        if captured && flag("hideOnCapture", false) {
            addCover(tag: captureTag, blur: false)
        } else {
            removeCover(tag: captureTag)
        }
    }

    private static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
    }

    private static func addCover(tag: Int, blur: Bool) {
        for w in windows where w.viewWithTag(tag) == nil {
            let cover = UIView(frame: w.bounds)
            cover.tag = tag
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if blur {
                let effect = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
                effect.frame = cover.bounds
                effect.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cover.addSubview(effect)
                cover.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.55)
            } else {
                cover.backgroundColor = .black
            }
            let icon = UIImageView(image: UIImage(systemName: blur ? "lock.fill" : "eye.slash.fill"))
            icon.tintColor = blur ? .secondaryLabel : .white
            icon.contentMode = .scaleAspectFit
            icon.frame = CGRect(x: 0, y: 0, width: 48, height: 48)
            icon.center = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
            icon.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
            cover.addSubview(icon)
            w.addSubview(cover)
        }
    }

    private static func removeCover(tag: Int) {
        for w in windows {
            w.viewWithTag(tag)?.removeFromSuperview()
        }
    }
}

// MARK: - Очистка метаданных у картинок

/// Убирает из картинок EXIF, геотеги, описание камеры и прочие служебные блоки.
/// JPEG и PNG чистятся без перекодирования (качество не меняется).
/// Если у JPEG есть поворот в EXIF, картинка один раз перерисовывается уже повёрнутой.
enum MetadataStripper {
    static var enabled: Bool {
        (UserDefaults.standard.object(forKey: "stripMetadata") as? Bool) ?? true
    }

    static func clean(_ data: Data, ext: String) -> Data {
        switch ext.lowercased() {
        case "jpg", "jpeg":
            if let cleaned = cleanJPEG(data) { return cleaned }
            return redraw(data, png: false) ?? data
        case "png":
            if let cleaned = cleanPNG(data) { return cleaned }
            return redraw(data, png: true) ?? data
        default:
            return data
        }
    }

    // MARK: JPEG

    /// nil — файл нельзя почистить без перекодирования.
    private static func cleanJPEG(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var out = Data([0xFF, 0xD8])
        var i = 2
        var orientation = 1
        var finished = false

        while i + 1 < b.count {
            guard b[i] == 0xFF else { return nil }
            let marker = b[i + 1]
            if marker == 0xFF { i += 1; continue }
            if marker == 0xD9 {
                out.append(contentsOf: b[i...])
                finished = true
                break
            }
            if marker == 0xDA {
                // дальше идут сами данные картинки
                out.append(contentsOf: b[i...])
                finished = true
                break
            }
            if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
                out.append(contentsOf: b[i..<(i + 2)])
                i += 2
                continue
            }
            guard i + 3 < b.count else { return nil }
            let len = Int(b[i + 2]) << 8 | Int(b[i + 3])
            guard len >= 2, i + 2 + len <= b.count else { return nil }
            let segEnd = i + 2 + len

            var drop = false
            switch marker {
            case 0xE1:
                drop = true
                if let o = exifOrientation(Array(b[(i + 4)..<segEnd])) { orientation = o }
            case 0xE3...0xEF, 0xFE:
                // метаданные, IPTC, комментарии. Adobe (0xEE) и ICC (0xE2) оставляем ниже.
                drop = marker != 0xEE
            default:
                drop = false
            }
            if !drop { out.append(contentsOf: b[i..<segEnd]) }
            i = segEnd
        }

        guard finished else { return nil }
        // Если фото повёрнуто через EXIF, без тега оно станет «лёжа». Тогда перерисовываем.
        if orientation != 1 { return nil }
        return out
    }

    /// Читает тег Orientation из блока Exif (данные сегмента без маркера и длины).
    private static func exifOrientation(_ seg: [UInt8]) -> Int? {
        guard seg.count > 14,
              seg[0] == 0x45, seg[1] == 0x78, seg[2] == 0x69, seg[3] == 0x66 else { return nil } // "Exif"
        let t = 6
        let little = seg[t] == 0x49
        func u16(_ o: Int) -> Int? {
            guard o >= 0, o + 2 <= seg.count else { return nil }
            return little ? Int(seg[o]) | Int(seg[o + 1]) << 8 : Int(seg[o]) << 8 | Int(seg[o + 1])
        }
        func u32(_ o: Int) -> Int? {
            guard o >= 0, o + 4 <= seg.count else { return nil }
            if little {
                return Int(seg[o]) | Int(seg[o + 1]) << 8 | Int(seg[o + 2]) << 16 | Int(seg[o + 3]) << 24
            }
            return Int(seg[o]) << 24 | Int(seg[o + 1]) << 16 | Int(seg[o + 2]) << 8 | Int(seg[o + 3])
        }
        guard let ifd = u32(t + 4), let n = u16(t + ifd), n < 200 else { return nil }
        for k in 0..<n {
            let e = t + ifd + 2 + k * 12
            if u16(e) == 0x0112 { return u16(e + 8) }
        }
        return nil
    }

    // MARK: PNG

    private static func cleanPNG(_ data: Data) -> Data? {
        let b = [UInt8](data)
        let sig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard b.count > 12, Array(b[0..<8]) == sig else { return nil }
        let drop: Set<String> = ["tEXt", "iTXt", "zTXt", "eXIf", "tIME"]
        var out = Data(b[0..<8])
        var i = 8
        var sawEnd = false
        while i + 12 <= b.count {
            let len = Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
            let total = 12 + len
            guard len >= 0, i + total <= b.count else { return nil }
            let type = String(bytes: b[(i + 4)..<(i + 8)], encoding: .ascii) ?? ""
            if !drop.contains(type) { out.append(contentsOf: b[i..<(i + total)]) }
            i += total
            if type == "IEND" { sawEnd = true; break }
        }
        return sawEnd ? out : nil
    }

    // MARK: Запасной путь

    /// Перерисовка картинки: в новом файле нет никаких метаданных, поворот применён к пикселям.
    private static func redraw(_ data: Data, png: Bool) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !png
        let renderer = UIGraphicsImageRenderer(size: img.size, format: format)
        let upright = renderer.image { _ in
            img.draw(in: CGRect(origin: .zero, size: img.size))
        }
        return png ? upright.pngData() : upright.jpegData(compressionQuality: 0.93)
    }
}
