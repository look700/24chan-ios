import SwiftUI

struct AppearanceSettingsView: View {
    @AppStorage("appearanceStyle") private var styleRaw = ReaderStyle.modern.rawValue
    @AppStorage("theme") private var theme = 0
    @AppStorage("appearanceFontFamily") private var fontFamilyRaw = ReaderFontFamily.styleDefault.rawValue
    @AppStorage("appearanceLayoutDensity") private var layoutDensityRaw = ReaderLayoutDensity.styleDefault.rawValue
    @AppStorage("fontStep") private var fontStep = 2
    @AppStorage("postFontSize") private var postFontSize = 17.0
    @AppStorage("postMetadataFontSize") private var postMetadataFontSize = 12.0
    @AppStorage("lightFont") private var lightFont = false
    @AppStorage("relativeTime") private var relativeTime = false
    @AppStorage("dateUS") private var dateUS = false
    @AppStorage("thumbSize") private var thumbSize = 110.0
    @AppStorage("blurThumbs") private var blurThumbs = false
    @AppStorage("showReactions") private var showReactions = true
    @ScaledMetric(relativeTo: .body) private var bodyScale = 17.0
    @Environment(\.colorScheme) private var systemColorScheme

    private var selectedStyle: ReaderStyle {
        ReaderStyle(rawValue: styleRaw) ?? .modern
    }

    private var selectedFontFamily: ReaderFontFamily {
        ReaderFontFamily(rawValue: fontFamilyRaw) ?? .styleDefault
    }

    private var selectedLayoutDensity: ReaderLayoutDensity {
        ReaderLayoutDensity(rawValue: layoutDensityRaw) ?? .styleDefault
    }

    private var previewMetrics: ReaderLayoutMetrics {
        ReaderLayoutMetrics(style: selectedStyle, density: selectedLayoutDensity)
    }

    private var previewFontDesign: Font.Design {
        selectedFontFamily == .styleDefault ? selectedStyle.defaultFontFamily.fontDesign : selectedFontFamily.fontDesign
    }

    private var previewColorScheme: ColorScheme {
        switch theme {
        case 1: return .light
        case 2: return .dark
        default: return systemColorScheme
        }
    }

    private var palette: ReaderPalette {
        ReaderPalette(style: selectedStyle, colorScheme: previewColorScheme)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("ГОТОВЫЕ СТИЛИ")
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(ReaderStyle.allCases) { style in
                            AppearanceStyleOption(
                                style: style,
                                palette: ReaderPalette(style: style, colorScheme: previewColorScheme),
                                isSelected: selectedStyle == style
                            ) {
                                styleRaw = style.rawValue
                            }
                        }
                    }
                    Text("Стили меняют визуальное оформление, но не функции, навигацию и поведение приложения.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                }
                .appearanceCard(palette: palette)

                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("ЦВЕТОВАЯ СХЕМА")
                    Picker("Цветовая схема", selection: $theme) {
                        Text("Системная").tag(0)
                        Text("Светлая").tag(1)
                        Text("Тёмная").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                .appearanceCard(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("ПЛОТНОСТЬ И КОМПОНОВКА")
                    Picker("Плотность интерфейса", selection: $layoutDensityRaw) {
                        ForEach(ReaderLayoutDensity.allCases) { density in
                            Text(density.title).tag(density.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                    Text(selectedLayoutDensity == .styleDefault
                         ? "Используется компоновка, предусмотренная выбранным стилем."
                         : "Переопределяет плотность карточек и расстояния между элементами, не меняя функции экранов.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                }
                .appearanceCard(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("ТИПОГРАФИКА")
                    HStack {
                        Text("Шрифт интерфейса")
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                        Picker("Шрифт интерфейса", selection: $fontFamilyRaw) {
                            ForEach(ReaderFontFamily.allCases) { family in
                                Text(family.title).tag(family.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    Text("Пример текста поста: >>123456 — это цитата, а обычный текст остаётся читаемым и на русском языке.")
                        .font(.system(size: 16, design: selectedFontFamily == .styleDefault ? selectedStyle.defaultFontFamily.fontDesign : selectedFontFamily.fontDesign))
                        .foregroundStyle(palette.primaryText)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.opPostSurface, in: RoundedRectangle(cornerRadius: palette.cardCornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: palette.cardCornerRadius)
                                .stroke(palette.separator, lineWidth: palette.borderWidth)
                        }
                }
                .appearanceCard(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("РАЗМЕРЫ И НАСЫЩЕННОСТЬ ТЕКСТА")
                    Stepper("Размер интерфейса: \(fontStep + 1) из 7", value: $fontStep, in: 0...6)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Размер текста постов")
                            Spacer()
                            Text("\(Int(postFontSize)) pt")
                                .monospacedDigit()
                                .foregroundStyle(palette.secondaryText)
                        }
                        Slider(value: $postFontSize, in: 12...26, step: 1)
                        HStack {
                            Text("Размер метаданных постов")
                            Spacer()
                            Text("\(Int(postMetadataFontSize)) pt")
                                .monospacedDigit()
                                .foregroundStyle(palette.secondaryText)
                        }
                        Slider(value: $postMetadataFontSize, in: 9...16, step: 1)
                        Text("Пример текста поста с выбранным размером и насыщенностью.")
                            .font(.system(
                                size: CGFloat(postFontSize) * bodyScale / 17,
                                weight: lightFont ? .light : .regular,
                                design: selectedFontFamily == .styleDefault ? selectedStyle.defaultFontFamily.fontDesign : selectedFontFamily.fontDesign
                            ))
                            .foregroundStyle(palette.primaryText)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.opPostSurface, in: RoundedRectangle(cornerRadius: palette.cardCornerRadius))
                            .overlay {
                                RoundedRectangle(cornerRadius: palette.cardCornerRadius)
                                    .stroke(palette.separator, lineWidth: palette.borderWidth)
                            }
                    }
                    Toggle("Тонкий шрифт в постах", isOn: $lightFont)
                }
                .appearanceCard(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("ДЕТАЛИ ОТОБРАЖЕНИЯ")
                    Toggle("Время «5 мин. назад» вместо даты", isOn: $relativeTime)
                    Toggle("Дата в американском формате", isOn: $dateUS)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Размер миниатюр")
                            Spacer()
                            Text("\(Int(thumbSize)) pt")
                                .monospacedDigit()
                                .foregroundStyle(palette.secondaryText)
                        }
                        Slider(value: $thumbSize, in: 80...180, step: 10)
                    }
                    Toggle("Размывать миниатюры", isOn: $blurThumbs)
                    Toggle("Показывать реакции", isOn: $showReactions)
                }
                .appearanceCard(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("ПРЕДПРОСМОТР")
                    VStack(alignment: .leading, spacing: previewMetrics.postElementSpacing) {
                        HStack {
                            Text("№ 123456 · Аноним")
                                .font(.system(size: postMetadataFontSize, design: previewFontDesign).monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                            Spacer()
                            Text("OP")
                                .font(.system(size: postMetadataFontSize * 0.85, weight: .bold, design: previewFontDesign))
                                .foregroundStyle(palette.accent)
                        }
                        Text("Пример первого поста в треде. Здесь будет виден выбранный стиль оформления.")
                            .font(.system(size: CGFloat(postFontSize) * bodyScale / 17, weight: lightFont ? .light : .regular, design: previewFontDesign))
                            .foregroundStyle(palette.primaryText)
                        Text("> Цитата из другого поста")
                            .font(.system(size: CGFloat(postFontSize) * bodyScale / 17, weight: lightFont ? .light : .regular, design: previewFontDesign))
                            .foregroundStyle(palette.quote)
                    }
                    .padding(previewMetrics.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.opPostSurface, in: RoundedRectangle(cornerRadius: palette.cardCornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: palette.cardCornerRadius)
                            .stroke(palette.separator, lineWidth: palette.borderWidth)
                    }

                    VStack(alignment: .leading, spacing: previewMetrics.postElementSpacing) {
                        Text("№ 123457 · Аноним")
                            .font(.system(size: postMetadataFontSize, design: previewFontDesign).monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                        Text("Пример ответа. Ссылки и цитаты будут оформляться в цветах выбранной темы.")
                            .font(.system(size: CGFloat(postFontSize) * bodyScale / 17, weight: lightFont ? .light : .regular, design: previewFontDesign))
                            .foregroundStyle(palette.primaryText)
                        Text(">>123456")
                            .font(.system(size: CGFloat(postFontSize) * bodyScale / 17, weight: lightFont ? .light : .regular, design: previewFontDesign))
                            .foregroundStyle(palette.link)
                    }
                    .padding(previewMetrics.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.replyPostSurface, in: RoundedRectangle(cornerRadius: palette.cardCornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: palette.cardCornerRadius)
                            .stroke(palette.separator, lineWidth: palette.borderWidth)
                    }
                }
                .appearanceCard(palette: palette)
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(palette.canvas.ignoresSafeArea())
        .tint(palette.accent)
        .foregroundStyle(palette.primaryText)
        .readerFontDesign(previewFontDesign)
        .navigationTitle("Темы и оформление")
        .navigationBarTitleDisplayMode(.inline)
        .readerAutoHidesTabBar()
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .tracking(0.7)
            .foregroundStyle(palette.secondaryText)
    }
}

private struct AppearanceStyleOption: View {
    let style: ReaderStyle
    let palette: ReaderPalette
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("№ 123456")
                            .font(.system(size: 9, weight: .semibold, design: style.defaultFontFamily.fontDesign))
                        Spacer()
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 7, height: 7)
                    }
                    Text("Пример поста")
                        .font(.system(size: 11, weight: .medium, design: style.defaultFontFamily.fontDesign))
                    Text("> цитата")
                        .font(.system(size: 9, design: style.defaultFontFamily.fontDesign))
                        .foregroundStyle(palette.quote)
                }
                .foregroundStyle(palette.primaryText)
                .padding(9)
                .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
                .background(palette.opPostSurface, in: RoundedRectangle(cornerRadius: palette.cardCornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: palette.cardCornerRadius)
                        .stroke(palette.separator, lineWidth: palette.borderWidth)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(style.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(style.subtitle)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: palette.cardCornerRadius + 3))
            .overlay {
                RoundedRectangle(cornerRadius: palette.cardCornerRadius + 3)
                    .stroke(isSelected ? palette.accent : palette.separator, lineWidth: isSelected ? 2 : max(palette.borderWidth, 0.5))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension View {
    func appearanceCard(palette: ReaderPalette) -> some View {
        self
            .padding(.vertical, 14)
            .padding(.horizontal, palette.usesMaterialBar ? 14 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if palette.usesMaterialBar {
                    RoundedRectangle(cornerRadius: palette.cardCornerRadius + 4)
                        .fill(palette.surface)
                } else {
                    Color.clear
                }
            }
            .overlay(alignment: .bottom) {
                if !palette.usesMaterialBar {
                    Rectangle()
                        .fill(palette.separator)
                        .frame(height: 1)
                }
            }
    }
}
