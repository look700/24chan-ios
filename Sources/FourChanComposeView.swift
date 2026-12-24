import SwiftUI
import WebKit
import UIKit

/// Встроенная форма 4chan. Используем сам сайт, чтобы не воспроизводить
/// его закрытый механизм CAPTCHA, cookies и антиспам-проверки.
struct FourChanComposeView: View {
    let board: String
    let thread: Int
    let initialText: String
    let onPosted: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var postedNumber: Int?
    @AppStorage("fourChanPostName") private var defaultName = ""

    private var pageURL: URL? {
        let path = thread == 0
            ? "https://boards.4chan.org/\(board)/"
            : "https://boards.4chan.org/\(board)/thread/\(thread)"
        guard !board.isEmpty,
              board.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              thread >= 0 else { return nil }
        return URL(string: path)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                if let pageURL {
                    FourChanPostingWebView(
                        url: pageURL,
                        board: board,
                        initialText: initialText,
                        defaultName: defaultName,
                        isLoading: $isLoading,
                        loadError: $loadError,
                        onPosted: { number in
                            postedNumber = number
                            onPosted(number)
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                        Text("Не удалось открыть форму")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if isLoading {
                    ProgressView("Загрузка 4chan…")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 12)
                }

                if let loadError {
                    VStack(spacing: 8) {
                        Text("Не удалось загрузить страницу 4chan")
                            .font(.headline)
                        Text(loadError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Повторить") {
                            self.loadError = nil
                            isLoading = true
                            NotificationCenter.default.post(name: .fourChanPostingReload, object: nil)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding()
                }

                if let postedNumber {
                    Label(
                        thread == 0 ? "Тред создан: №\(postedNumber)" : "Ответ отправлен в тред №\(postedNumber)",
                        systemImage: "checkmark.circle.fill"
                    )
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, isLoading ? 58 : 12)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .navigationTitle(thread == 0 ? "Новый тред /\(board)/" : "Ответ в /\(board)/")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        NotificationCenter.default.post(name: .fourChanPostingReload, object: nil)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Обновить страницу")
                }
            }
        }
    }
}

private extension Notification.Name {
    static let fourChanPostingReload = Notification.Name("FourChanPostingReload")
}

private struct FourChanPostingWebView: UIViewRepresentable {
    let url: URL
    let board: String
    let initialText: String
    let defaultName: String
    @Binding var isLoading: Bool
    @Binding var loadError: String?
    let onPosted: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // .default() — постоянное хранилище WebKit: cookies и данные сайта
        // сохраняются между открытиями формы и повторными созданиями WKWebView.
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        // На iOS не переопределяем runOpenPanel: WKWebView сохраняет
        // стандартный системный выбор файлов, как в Safari.
        webView.uiDelegate = context.coordinator
        webView.accessibilityLabel = "Форма публикации 4chan"
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private static let boardHosts: Set<String> = ["boards.4chan.org", "boards.4channel.org"]
        private static let postingHosts: Set<String> = ["sys.4chan.org", "sys.4channel.org"]

        var parent: FourChanPostingWebView
        weak var webView: WKWebView?
        private var didPrefill = false
        private var submissionInProgress = false
        private var didReportSuccess = false

        init(parent: FourChanPostingWebView) {
            self.parent = parent
            super.init()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(reloadPage),
                name: .fourChanPostingReload,
                object: nil
            )
        }

        @objc private func reloadPage() {
            guard let webView else { return }
            didPrefill = false
            parent.loadError = nil
            parent.isLoading = true
            webView.reload()
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
            parent.loadError = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            if !didPrefill {
                didPrefill = true
                prefillInitialText(in: webView)
            }
            guard submissionInProgress, !didReportSuccess, let url = webView.url else { return }
            guard Self.boardHosts.contains(url.host?.lowercased() ?? "") else {
                submissionInProgress = false
                return
            }

            let parts = url.path.split(separator: "/")
            guard parts.count >= 3, parts[0] == Substring(parent.board), parts[1] == "thread",
                  let number = Int(parts[2]) else {
                submissionInProgress = false
                return
            }

            didReportSuccess = true
            submissionInProgress = false
            parent.onPosted(number)
        }

        private func prefillInitialText(in webView: WKWebView) {
            let name = parent.defaultName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !parent.initialText.isEmpty || !name.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: [parent.initialText, name]),
                  let encoded = String(data: data, encoding: .utf8) else { return }
            let script = """
            (() => {
              const values = \(encoded);
              const initialText = values[0];
              const defaultName = values[1];
              const apply = () => {
                let complete = true;
                if (initialText) {
                  const field = document.querySelector('textarea[name="com"], textarea#com');
                  if (!field) {
                    complete = false;
                  } else if (field.dataset.reader2chPrefilled !== '1') {
                    field.value = initialText;
                    field.dataset.reader2chPrefilled = '1';
                    field.dispatchEvent(new Event('input', { bubbles: true }));
                    field.dispatchEvent(new Event('change', { bubbles: true }));
                    field.focus();
                  }
                }
                if (defaultName) {
                  const nameField = document.querySelector('input[name="name"]');
                  if (!nameField) {
                    complete = false;
                  } else {
                    const currentName = nameField.value.trim().toLowerCase();
                    if (!currentName || currentName === 'anonymous') {
                      nameField.value = defaultName;
                      nameField.dispatchEvent(new Event('input', { bubbles: true }));
                      nameField.dispatchEvent(new Event('change', { bubbles: true }));
                    }
                  }
                }
                return complete;
              };
              if (apply()) return;
              const observer = new MutationObserver(() => {
                if (apply()) observer.disconnect();
              });
              observer.observe(document.documentElement, { childList: true, subtree: true });
              window.setTimeout(() => observer.disconnect(), 10000);
            })();
            """
            webView.evaluateJavaScript(script)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finishWith(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finishWith(error)
        }

        private func finishWith(_ error: Error) {
            parent.isLoading = false
            let nsError = error as NSError
            guard nsError.code != NSURLErrorCancelled else { return }
            submissionInProgress = false

            guard let urlError = error as? URLError else {
                parent.loadError = "Не удалось загрузить страницу 4chan: \(error.localizedDescription)"
                return
            }
            switch urlError.code {
            case .notConnectedToInternet:
                parent.loadError = "Нет подключения к интернету. Проверьте сеть и повторите попытку."
            case .timedOut:
                parent.loadError = "4chan не ответил вовремя. Попробуйте обновить страницу."
            case .cannotFindHost, .dnsLookupFailed:
                parent.loadError = "Не удалось найти сервер 4chan. Проверьте подключение или DNS."
            case .cannotConnectToHost, .networkConnectionLost, .cannotLoadFromNetwork:
                parent.loadError = "Не удалось подключиться к 4chan. Проверьте сеть и повторите попытку."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid:
                parent.loadError = "Не удалось установить защищённое соединение с 4chan."
            default:
                parent.loadError = "Ошибка загрузки 4chan: \(urlError.localizedDescription)"
            }
        }

        /// Окна, запрошенные страницей (включая CAPTCHA), открываем в той же сессии.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return nil }
            webView.load(navigationAction.request)
            return nil
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.isLoading = false
            didPrefill = false
            submissionInProgress = false
            parent.loadError = "Встроенная страница 4chan была перезапущена iOS. Обновите её. Если перед сбоем вы нажали «Отправить», сначала проверьте тред, чтобы случайно не опубликовать дубликат."
        }

        private func topPresenter(for webView: WKWebView) -> UIViewController? {
            guard var presenter = webView.window?.rootViewController else { return nil }
            while let presented = presenter.presentedViewController {
                presenter = presented
            }
            return presenter
        }

        private func dialogTitle(for frame: WKFrameInfo) -> String {
            frame.request.url?.host ?? "4chan"
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            guard let presenter = topPresenter(for: webView) else {
                completionHandler()
                return
            }
            let alert = UIAlertController(title: dialogTitle(for: frame), message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
            presenter.present(alert, animated: true)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            guard let presenter = topPresenter(for: webView) else {
                completionHandler(false)
                return
            }
            let alert = UIAlertController(title: dialogTitle(for: frame), message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "Продолжить", style: .default) { _ in completionHandler(true) })
            presenter.present(alert, animated: true)
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (String?) -> Void) {
            guard let presenter = topPresenter(for: webView) else {
                completionHandler(nil)
                return
            }
            let alert = UIAlertController(title: dialogTitle(for: frame), message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                completionHandler(alert.textFields?.first?.text)
            })
            presenter.present(alert, animated: true)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url,
               Self.postingHosts.contains(url.host?.lowercased() ?? ""),
               url.path == "/\(parent.board)/post",
               navigationAction.request.httpMethod?.uppercased() == "POST" {
                submissionInProgress = true
                didReportSuccess = false
            }

            if let scheme = navigationAction.request.url?.scheme?.lowercased(),
               scheme != "https" && scheme != "http" {
                decisionHandler(.cancel)
                return
            }

            if navigationAction.targetFrame == nil, navigationAction.request.url != nil {
                // Сохраняем исходный URLRequest, включая метод и заголовки.
                webView.load(navigationAction.request)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
