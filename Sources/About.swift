import SwiftUI

enum AppInfo {
    /// Имя приложения с домашнего экрана (берётся из настроек сборки).
    static var name: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "24chan"
    }
}

/// Лицензии и пояснения. Показывается из Настроек → О приложении.
struct LicensesView: View {
    @Environment(\.readerAppearance) private var appearance

    var body: some View {
        List {
            Section("О приложении") {
                Text("Неофициальный клиент для чтения имиджборд. Приложение не связано с администрацией сайтов и не размещает и не модерирует их содержимое. Все тексты, изображения и видео принадлежат их авторам и владельцам сайтов. Приложение только показывает то, что отдают сами сайты.")
                    .font(.callout)
                Text("Приложение не собирает и не передаёт личные данные. Избранное, история и настройки хранятся только на вашем устройстве.")
                    .font(.callout)
            }

            Section("MobileVLCKit (VLC)") {
                Text("Для воспроизведения webm, mkv и других форматов используется библиотека MobileVLCKit проекта VideoLAN.")
                    .font(.callout)
                Text("Лицензия: GNU Lesser General Public License, версия 2.1 или новее (LGPL).")
                    .font(.callout)
                Text("Библиотека входит в приложение отдельным динамическим фреймворком (VLCKit), и её можно заменить своей сборкой. Исходный код библиотеки открыт и доступен на сайте проекта.")
                    .font(.callout)
                if let url = URL(string: "https://code.videolan.org/videolan/VLCKit") {
                    Link("Исходный код VLCKit", destination: url)
                }
                if let url = URL(string: "https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html") {
                    Link("Текст лицензии LGPL 2.1", destination: url)
                }
                Text("VLC и конус VLC являются торговыми знаками VideoLAN. Это приложение не создано и не одобрено VideoLAN.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .listRowBackground(appearance.palette.surface)
        .foregroundStyle(appearance.palette.primaryText)
        .background(appearance.palette.canvas)
        // Дополнительный запас прокрутки, чтобы последняя строка и ссылки
        // не оказывались вплотную к нижней панели вкладок.
        .safeAreaPadding(.bottom, 16)
        .navigationTitle("Лицензии")
        .navigationBarTitleDisplayMode(.inline)
    }
}
