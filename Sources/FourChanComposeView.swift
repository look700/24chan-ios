import SwiftUI
import WebKit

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

    private var pageURL: URL? {
        let path = thread == 0
            ? "https://boards.4chan.org/\(board)/"
            : "https://boards.4chan.org/\(board)/thread/\(thread)"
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
                    Label("Опубликовано: №\(postedNumber)", systemImage: "checkmark.circle.fill")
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
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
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
            guard submissionInProgress, !didReportSuccess,
                  let url = webView.url,
                  url.host?.lowercased() == "boards.4chan.org" else { return }

            let parts = url.path.split(separator: "/")
            guard parts.count >= 3, parts[0] == Substring(parent.board), parts[1] == "thread",
                  let number = Int(parts[2]) else { return }

            didReportSuccess = true
            submissionInProgress = false
            parent.onPosted(number)
        }

        private func prefillInitialText(in webView: WKWebView) {
            guard !parent.initialText.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: [parent.initialText]),
                  let encoded = String(data: data, encoding: .utf8) else { return }
            let script = """
            (() => {
              const values = \(encoded);
              const field = document.querySelector('textarea[name="com"], textarea#com');
              if (!field) return;
              field.value = values[0];
              field.dispatchEvent(new Event('input', { bubbles: true }));
              field.focus();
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
            parent.loadError = error.localizedDescription
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url,
               url.host?.lowercased() == "sys.4chan.org",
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
