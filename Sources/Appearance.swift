import SwiftUI

enum ReaderStyle: String, CaseIterable, Identifiable {
    case dvach
    case fourChan
    case modern
    case amoled
    case terminal
    case paper

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dvach: return "Двач — классический"
        case .fourChan: return "4chan — классический"
        case .modern: return "Modern iOS"
        case .amoled: return "AMOLED / Midnight"
        case .terminal: return "Terminal / Retro"
        case .paper: return "Paper / Editorial"
        }
    }

    var subtitle: String {
        switch self {
        case .dvach: return "Знакомое оформление 2ch.su"
        case .fourChan: return "Классическая палитра 4chan"
        case .modern: return "Современный нативный интерфейс"
        case .amoled: return "Минимализм и глубокий чёрный"
        case .terminal: return "Моноширинная ретро-эстетика"
        case .paper: return "Тёплая бумага и спокойная типографика"
        }
    }

    var usesFullBleedThreadLayout: Bool { self != .modern }

    var isClassicBoardTheme: Bool { self == .dvach || self == .fourChan }

    var usesRoundedPostSurfaces: Bool { self != .modern && !isClassicBoardTheme }

    var defaultFontFamily: ReaderFontFamily {
        switch self {
        case .terminal: return .monospaced
        case .paper: return .serif
        default: return .system
        }
    }

    var defaultLayoutDensity: ReaderLayoutDensity {
        switch self {
        case .dvach, .fourChan, .amoled, .terminal: return .compact
        case .modern: return .standard
        case .paper: return .spacious
        }
    }
}

enum ReaderFontFamily: String, CaseIterable, Identifiable {
    case styleDefault
    case system
    case rounded
    case serif
    case monospaced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .styleDefault: return "Как задумано в стиле"
        case .system: return "Системный"
        case .rounded: return "Округлый"
        case .serif: return "С засечками"
        case .monospaced: return "Моноширинный"
        }
    }

    var fontDesign: Font.Design {
        switch self {
        case .styleDefault, .system: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }
}

enum ReaderLayoutDensity: String, CaseIterable, Identifiable {
    case styleDefault
    case compact
    case standard
    case spacious

    var id: String { rawValue }

    var title: String {
        switch self {
        case .styleDefault: return "Как задумано в стиле"
        case .compact: return "Компактная"
        case .standard: return "Стандартная"
        case .spacious: return "Свободная"
        }
    }
}

struct ReaderAppearance: Equatable {
    let style: ReaderStyle
    let colorScheme: ColorScheme
    let fontFamily: ReaderFontFamily
    let layoutDensity: ReaderLayoutDensity

    init(
        style: ReaderStyle = .modern,
        colorScheme: ColorScheme = .light,
        fontFamily: ReaderFontFamily = .styleDefault,
        layoutDensity: ReaderLayoutDensity = .styleDefault
    ) {
        self.style = style
        self.colorScheme = colorScheme
        self.fontFamily = fontFamily
        self.layoutDensity = layoutDensity
    }

    var palette: ReaderPalette {
        ReaderPalette(style: style, colorScheme: colorScheme)
    }

    var metrics: ReaderLayoutMetrics {
        ReaderLayoutMetrics(style: style, density: layoutDensity)
    }

    var resolvedFontFamily: ReaderFontFamily {
        fontFamily == .styleDefault ? style.defaultFontFamily : fontFamily
    }

    var cacheKey: String {
        "\(style.rawValue)|\(colorScheme == .dark ? "dark" : "light")|\(resolvedFontFamily.rawValue)|\(layoutDensity.rawValue)"
    }
}

struct ReaderLayoutMetrics {
    let cardPadding: CGFloat
    let postElementSpacing: CGFloat
    let threadPostSpacing: CGFloat
    let catalogContentSpacing: CGFloat
    let catalogGridSpacing: CGFloat
    let tabBarHeight: CGFloat
    let tabIconSize: CGFloat
    let tabLabelSize: CGFloat
    let tabItemSpacing: CGFloat
    let tabBarHorizontalInset: CGFloat

    init(style: ReaderStyle, density: ReaderLayoutDensity) {
        let resolved = density == .styleDefault ? style.defaultLayoutDensity : density
        switch resolved {
        case .styleDefault, .standard:
            cardPadding = 10
            postElementSpacing = 8
            threadPostSpacing = 10
            catalogContentSpacing = 7
            catalogGridSpacing = 10
            tabBarHeight = 54
            tabIconSize = 18
            tabLabelSize = 10
            tabItemSpacing = 4
            tabBarHorizontalInset = 3
        case .compact:
            cardPadding = 7
            postElementSpacing = 5
            threadPostSpacing = 6
            catalogContentSpacing = 4
            catalogGridSpacing = 7
            tabBarHeight = 54
            tabIconSize = 17
            tabLabelSize = 9
            tabItemSpacing = 3
            tabBarHorizontalInset = 3
        case .spacious:
            cardPadding = 14
            postElementSpacing = 11
            threadPostSpacing = 14
            catalogContentSpacing = 10
            catalogGridSpacing = 14
            tabBarHeight = 54
            tabIconSize = 19
            tabLabelSize = 11
            tabItemSpacing = 5
            tabBarHorizontalInset = 6
        }
    }

    func postPadding(readingDensity: Int) -> CGFloat {
        max(5, cardPadding + (readingDensity == 0 ? -2 : readingDensity == 2 ? 3 : 0))
    }

    func postSpacing(readingDensity: Int) -> CGFloat {
        max(3, postElementSpacing + (readingDensity == 0 ? -2 : readingDensity == 2 ? 3 : 0))
    }

    func threadSpacing(readingDensity: Int) -> CGFloat {
        max(4, threadPostSpacing + (readingDensity == 0 ? -3 : readingDensity == 2 ? 4 : 0))
    }
}

struct ReaderPalette {
    let canvas: Color
    let surface: Color
    let opPostSurface: Color
    let replyPostSurface: Color
    let primaryText: Color
    let secondaryText: Color
    let separator: Color
    let accent: Color
    let link: Color
    let quote: Color
    let spoilerMask: Color
    let barSurface: Color
    let cardCornerRadius: CGFloat
    let borderWidth: CGFloat
    let usesMaterialBar: Bool

    static var fallback: ReaderPalette {
        ReaderPalette(style: .modern, colorScheme: .light)
    }

    init(style: ReaderStyle, colorScheme: ColorScheme) {
        let dark = colorScheme == .dark

        switch style {
        case .modern:
            canvas = Color(uiColor: .systemGroupedBackground)
            surface = Color(uiColor: .secondarySystemGroupedBackground)
            opPostSurface = Color(uiColor: .secondarySystemBackground)
            replyPostSurface = Color(uiColor: .secondarySystemBackground)
            primaryText = .primary
            secondaryText = .secondary
            separator = Color(uiColor: .separator)
            accent = Color.accentColor
            link = .blue
            quote = .green
            spoilerMask = dark ? Color(hex: 0x48484C) : Color(hex: 0xC8C8CE)
            barSurface = Color(uiColor: .systemBackground)
            cardCornerRadius = 14
            borderWidth = 0
            usesMaterialBar = true

        case .dvach:
            // Классическая Makaba-палитра: нейтральный серый фон,
            // оранжевый акцент и зелёные цитаты. Она намеренно отличается
            // от лавандовой Yotsuba-палитры 4chan.
            if dark {
                canvas = Color(hex: 0x1D1D1D)
                surface = Color(hex: 0x1D1D1D)
                opPostSurface = Color(hex: 0x1D1D1D)
                replyPostSurface = Color(hex: 0x1D1D1D)
                primaryText = Color(hex: 0xC8C8C8)
                secondaryText = Color(hex: 0x8C8C8C)
                separator = Color(hex: 0x5D5D5D)
                accent = Color(hex: 0xFF6600)
                link = Color(hex: 0x0077A6)
                quote = Color(hex: 0x769070)
                spoilerMask = Color(hex: 0x555555)
                barSurface = Color(hex: 0x232323)
            } else {
                canvas = Color(hex: 0xEEEEEE)
                surface = Color(hex: 0xEEEEEE)
                opPostSurface = Color(hex: 0xEEEEEE)
                replyPostSurface = Color(hex: 0xEEEEEE)
                primaryText = Color(hex: 0x333333)
                secondaryText = Color(hex: 0x4F4F4F)
                separator = Color(hex: 0xB5B5B5)
                accent = Color(hex: 0xFF6600)
                link = Color(hex: 0x0077A6)
                quote = Color(hex: 0x789A22)
                spoilerMask = Color(hex: 0xBDBDBD)
                barSurface = Color(hex: 0xCCCCCC)
            }
            cardCornerRadius = 0
            borderWidth = 1
            usesMaterialBar = false

        case .fourChan:
            if dark {
                canvas = Color(hex: 0x171820)
                surface = Color(hex: 0x171820)
                opPostSurface = Color(hex: 0x171820)
                replyPostSurface = Color(hex: 0x171820)
                primaryText = Color(hex: 0xE9E9F0)
                secondaryText = Color(hex: 0xB0B0C0)
                separator = Color(hex: 0x45465A)
                accent = Color(hex: 0xB5B7E8)
                link = Color(hex: 0xB5B7E8)
                quote = Color(hex: 0x9CCB78)
                spoilerMask = Color(hex: 0x55566A)
                barSurface = Color(hex: 0x252633)
            } else {
                canvas = Color(hex: 0xEEF2FF)
                surface = Color(hex: 0xEEF2FF)
                opPostSurface = Color(hex: 0xEEF2FF)
                replyPostSurface = Color(hex: 0xEEF2FF)
                primaryText = Color(hex: 0x000000)
                secondaryText = Color(hex: 0x55556A)
                separator = Color(hex: 0xB7C5D9)
                accent = Color(hex: 0x34345C)
                link = Color(hex: 0x34345C)
                quote = Color(hex: 0x789922)
                spoilerMask = Color(hex: 0xA6B6CE)
                barSurface = Color(hex: 0xD6DAF0)
            }
            cardCornerRadius = 0
            borderWidth = 1
            usesMaterialBar = false

        case .amoled:
            if dark {
                canvas = Color(hex: 0x000000)
                surface = Color(hex: 0x101010)
                opPostSurface = Color(hex: 0x111111)
                replyPostSurface = Color(hex: 0x090909)
                primaryText = Color(hex: 0xF2F2F2)
                secondaryText = Color(hex: 0xA5A5A5)
                separator = Color(hex: 0x292929)
                accent = Color(hex: 0x83A9FF)
                link = Color(hex: 0x83A9FF)
                quote = Color(hex: 0x8ACB7A)
                spoilerMask = Color(hex: 0x3A3A3A)
                barSurface = Color(hex: 0x050505)
            } else {
                canvas = Color(hex: 0xF4F4F4)
                surface = Color(hex: 0xFFFFFF)
                opPostSurface = Color(hex: 0xFFFFFF)
                replyPostSurface = Color(hex: 0xFAFAFA)
                primaryText = Color(hex: 0x151515)
                secondaryText = Color(hex: 0x686868)
                separator = Color(hex: 0xDDDDDD)
                accent = Color(hex: 0x315FB5)
                link = Color(hex: 0x315FB5)
                quote = Color(hex: 0x397A36)
                spoilerMask = Color(hex: 0xD2D2D2)
                barSurface = Color(hex: 0xFFFFFF)
            }
            cardCornerRadius = 16
            borderWidth = 0
            usesMaterialBar = false

        case .terminal:
            if dark {
                canvas = Color(hex: 0x06100B)
                surface = Color(hex: 0x0D1C13)
                opPostSurface = Color(hex: 0x102117)
                replyPostSurface = Color(hex: 0x0B1810)
                primaryText = Color(hex: 0xD3F2DA)
                secondaryText = Color(hex: 0x8BB79A)
                separator = Color(hex: 0x285039)
                accent = Color(hex: 0x5FE08B)
                link = Color(hex: 0x76E6A1)
                quote = Color(hex: 0xA0D77E)
                spoilerMask = Color(hex: 0x31563D)
                barSurface = Color(hex: 0x0D1C13)
            } else {
                canvas = Color(hex: 0xE7F1E9)
                surface = Color(hex: 0xF3FAF4)
                opPostSurface = Color(hex: 0xF3FAF4)
                replyPostSurface = Color(hex: 0xEAF5EC)
                primaryText = Color(hex: 0x183323)
                secondaryText = Color(hex: 0x52725C)
                separator = Color(hex: 0xB7D0BE)
                accent = Color(hex: 0x236A3C)
                link = Color(hex: 0x1F7040)
                quote = Color(hex: 0x527F3A)
                spoilerMask = Color(hex: 0xC5D9C9)
                barSurface = Color(hex: 0xF3FAF4)
            }
            cardCornerRadius = 16
            borderWidth = 0
            usesMaterialBar = false

        case .paper:
            if dark {
                canvas = Color(hex: 0x211F1A)
                surface = Color(hex: 0x2B2822)
                opPostSurface = Color(hex: 0x302C25)
                replyPostSurface = Color(hex: 0x28251F)
                primaryText = Color(hex: 0xEFE6D6)
                secondaryText = Color(hex: 0xB9AD99)
                separator = Color(hex: 0x51483A)
                accent = Color(hex: 0xD0A57D)
                link = Color(hex: 0xDAB28A)
                quote = Color(hex: 0xA9C27E)
                spoilerMask = Color(hex: 0x655A49)
                barSurface = Color(hex: 0x2B2822)
            } else {
                canvas = Color(hex: 0xF1EBDD)
                surface = Color(hex: 0xF7F2E8)
                opPostSurface = Color(hex: 0xE9E0CE)
                replyPostSurface = Color(hex: 0xF5F0E6)
                primaryText = Color(hex: 0x332D24)
                secondaryText = Color(hex: 0x756B5D)
                separator = Color(hex: 0xD8CDBA)
                accent = Color(hex: 0x805B3B)
                link = Color(hex: 0x805B3B)
                quote = Color(hex: 0x647C4A)
                spoilerMask = Color(hex: 0xD5C9B5)
                barSurface = Color(hex: 0xFBF8F0)
            }
            cardCornerRadius = 16
            borderWidth = 0
            usesMaterialBar = false
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

private struct ReaderAppearanceEnvironmentKey: EnvironmentKey {
    static let defaultValue = ReaderAppearance()
}

extension EnvironmentValues {
    var readerAppearance: ReaderAppearance {
        get { self[ReaderAppearanceEnvironmentKey.self] }
        set { self[ReaderAppearanceEnvironmentKey.self] = newValue }
    }
}


/// Keeps custom font families available on the app's iOS 16.0 deployment target.
/// SwiftUI's dedicated fontDesign modifier was introduced in iOS 16.1.
private struct ReaderFontDesignModifier: ViewModifier {
    let design: Font.Design

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.1, *) {
            content.fontDesign(design)
        } else {
            content.environment(\.font, .system(.body, design: design))
        }
    }
}

extension View {
    func readerFontDesign(_ design: Font.Design) -> some View {
        modifier(ReaderFontDesignModifier(design: design))
    }
}
