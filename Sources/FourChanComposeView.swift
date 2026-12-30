import SwiftUI
import WebKit
import UIKit

enum FourChanSubmissionConfirmation {
    static func parse(
        url: URL,
        board: String,
        originalThread: Int
    ) -> (threadNumber: Int, postNumber: Int?)? {
        let allowedHosts: Set<String> = ["boards.4chan.org", "boards.4channel.org"]
        guard originalThread >= 0,
              allowedHosts.contains(url.host?.lowercased() ?? "") else { return nil }

        let parts = url.path.split(separator: "/")
        guard parts.count >= 3,
              parts[0] == Substring(board),
              parts[1] == "thread",
              let threadNumber = Int(parts[2]),
              threadNumber > 0 else { return nil }

        let postNumber = postNumber(from: url.fragment)
        if originalThread > 0 {
            // Для ответа одного возврата на страницу исходного треда недостаточно:
            // нужен якорь нового поста, иначе это может быть страница ошибки.
            guard threadNumber == originalThread, let postNumber else { return nil }
            return (threadNumber, postNumber)
        }

        // Для нового треда сам новый номер в URL является подтверждением.
        return (threadNumber, postNumber ?? threadNumber)
    }

    private static func postNumber(from fragment: String?) -> Int? {
        guard let fragment, !fragment.isEmpty else { return nil }
        let value = (fragment.hasPrefix("p") || fragment.hasPrefix("q"))
            ? String(fragment.dropFirst())
            : fragment
        guard let number = Int(value), number > 0 else { return nil }
        return number
    }
}

/// Встроенная форма 4chan. Используем сам сайт, чтобы не воспроизводить
/// его закрытый механизм CAPTCHA, cookies и антиспам-проверки.
struct FourChanComposeView: View {
    let board: String
    let thread: Int
    let initialText: String
    let onPosted: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerAppearance) private var appearance
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var postedNumber: Int?
    @State private var draft: FourChanComposeDraft
    @State private var attachmentNames: [String] = []
    @State private var characterCount = 0
    @State private var characterLimit: Int?
    @State private var submissionMessage: String?
    @State private var isSubmitting = false
    @State private var submissionNeedsReview: Bool
    @State private var showCloseWarning = false
    @State private var draftSaveTask: Task<Void, Never>?
    @AppStorage("fourChanPostName") private var defaultName = ""

    init(board: String, thread: Int, initialText: String, onPosted: @escaping (Int) -> Void) {
        self.board = board
        self.thread = thread
        self.initialText = initialText
        self.onPosted = onPosted
        let reviewKey = "fourChanPostSubmissionUncertain.\(board).\(thread)"
        let needsReview = UserDefaults.standard.bool(forKey: reviewKey)
        _submissionNeedsReview = State(initialValue: needsReview)
        _submissionMessage = State(initialValue: needsReview
            ? "Предыдущая отправка не получила подтверждения. Проверьте доску или исходный тред перед повтором."
            : nil)

        let saved = FourChanDraftStore.load(board: "4:\(board)", thread: thread)
        let savedText = saved?.text ?? ""
        let savedBoardName = FourChanBoardNameStore.load(board: "4:\(board)")
        let restoredText = savedText.isEmpty
            ? initialText
            : (initialText.isEmpty ? savedText : savedText + "\n" + initialText)
        _draft = State(initialValue: FourChanComposeDraft(
            text: restoredText,
            name: saved?.name ?? savedBoardName ?? "",
            subject: saved?.subject ?? ""
        ))
    }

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
                        thread: thread,
                        draft: $draft,
                        defaultName: defaultName,
                        attachmentNames: $attachmentNames,
                        characterCount: $characterCount,
                        characterLimit: $characterLimit,
                        isSubmitting: $isSubmitting,
                        submissionNeedsReview: $submissionNeedsReview,
                        submissionMessage: $submissionMessage,
                        isLoading: $isLoading,
                        loadError: $loadError,
                        onPosted: { threadNumber, postNumber in
                            postedNumber = threadNumber
                            isSubmitting = false
                            submissionNeedsReview = false
                            UserDefaults.standard.removeObject(forKey: "fourChanPostSubmissionUncertain.\(board).\(thread)")
                            submissionMessage = "Сайт подтвердил публикацию."
                            draft = FourChanComposeDraft(text: "", name: "", subject: "")
                            FourChanDraftStore.clear(board: "4:\(board)", thread: thread)
                            if let postNumber {
                                MyPosts.add(board: "4:\(board)", num: postNumber, threadNum: threadNumber)
                            }
                            Haptics.success()
                            onPosted(threadNumber)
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
                        .background(appearance.palette.surface, in: Capsule())
                        .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                        .padding(.top, 12)
                }

                if let loadError {
                    VStack(spacing: 8) {
                        Text("Не удалось загрузить страницу 4chan")
                            .font(.headline)
                        Text(loadError)
                            .font(.footnote)
                            .foregroundStyle(appearance.palette.secondaryText)
                            .multilineTextAlignment(.center)
                        Button("Повторить") {
                            self.loadError = nil
                            isLoading = true
                            NotificationCenter.default.post(name: .fourChanPostingReload, object: nil)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius).stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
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
                    .background(appearance.palette.surface, in: Capsule())
                        .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                    .padding(.top, isLoading ? 58 : 12)
                    .frame(maxWidth: .infinity, alignment: .center)
                } else if isSubmitting {
                    Label("Отправляю на 4chan…", systemImage: "paperplane")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(appearance.palette.surface, in: Capsule())
                        .overlay(Capsule().stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                        .padding(.top, isLoading ? 58 : 12)
                } else if let submissionMessage {
                    Text(submissionMessage)
                        .font(.footnote.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(appearance.palette.surface, in: RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius))
                        .overlay(RoundedRectangle(cornerRadius: appearance.palette.cardCornerRadius).stroke(appearance.palette.separator, lineWidth: appearance.palette.borderWidth))
                        .padding(.top, isLoading ? 58 : 12)
                        .padding(.horizontal)
                }
            }
            .background(appearance.palette.canvas.ignoresSafeArea())
            .toolbarBackground(appearance.palette.barSurface, for: .navigationBar)
            .toolbarColorScheme(appearance.colorScheme, for: .navigationBar)
            .tint(appearance.palette.accent)
            .navigationTitle(thread == 0 ? "Новый тред /\(board)/" : "Ответ в /\(board)/")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Закрыть") {
                        if attachmentNames.isEmpty {
                            dismiss()
                        } else {
                            showCloseWarning = true
                        }
                    }
                    .disabled(isSubmitting)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Text("Текст: \(characterCount)\(characterLimit.map { " / \($0)" } ?? "")")
                        if attachmentNames.isEmpty {
                            Text("Вложения не выбраны")
                        } else {
                            Section("Выбранные вложения") {
                                ForEach(attachmentNames.indices, id: \.self) { index in
                                    Text(attachmentNames[index])
                                }
                            }
                        }
                        if thread > 0 {
                            Button {
                                NotificationCenter.default.post(name: .fourChanPostingOpenOriginalThread, object: nil)
                            } label: {
                                Label("Проверить исходный тред", systemImage: "arrow.uturn.backward")
                            }
                            .disabled(isSubmitting)
                        } else {
                            Button {
                                NotificationCenter.default.post(name: .fourChanPostingOpenBoard, object: nil)
                            } label: {
                                Label("Проверить доску", systemImage: "list.bullet")
                            }
                            .disabled(isSubmitting)
                        }
                        if submissionNeedsReview && !isSubmitting {
                            Section("Проверка отправки") {
                                Button("Пост найден — закрыть черновик", role: .destructive) {
                                    UserDefaults.standard.removeObject(forKey: "fourChanPostSubmissionUncertain.\(board).\(thread)")
                                    submissionNeedsReview = false
                                    draft = FourChanComposeDraft(text: "", name: "", subject: "")
                                    FourChanDraftStore.clear(board: "4:\(board)", thread: thread)
                                    dismiss()
                                }
                                .disabled(isLoading)
                                Button("Проверил: поста нет — разрешить повтор") {
                                    UserDefaults.standard.removeObject(forKey: "fourChanPostSubmissionUncertain.\(board).\(thread)")
                                    submissionNeedsReview = false
                                    submissionMessage = "Проверка завершена. Повторная отправка разблокирована."
                                    NotificationCenter.default.post(name: .fourChanPostingAllowRetry, object: nil)
                                }
                                .disabled(isLoading)
                            }
                        }
                        Button {
                            NotificationCenter.default.post(name: .fourChanPostingQuoteSelection, object: nil)
                        } label: {
                            Label("Оформить выделение как гринтекст", systemImage: "text.quote")
                        }
                        .disabled(isSubmitting)
                        if let postedNumber,
                           let url = FourChan.webURL(board: "4:\(board)", num: postedNumber) {
                            Button {
                                UIPasteboard.general.string = url.absoluteString
                            } label: {
                                Label("Копировать ссылку на тред", systemImage: "link")
                            }
                        }
                        Button {
                            NotificationCenter.default.post(name: .fourChanPostingReload, object: nil)
                        } label: {
                            Label("Обновить страницу", systemImage: "arrow.clockwise")
                        }
                        .disabled(isSubmitting)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Действия публикации")
                }
            }
        }
        .interactiveDismissDisabled(isSubmitting || !attachmentNames.isEmpty)
        .confirmationDialog(
            "Выбранные файлы не сохраняются в черновике",
            isPresented: $showCloseWarning,
            titleVisibility: .visible
        ) {
            Button("Закрыть и убрать вложения", role: .destructive) { dismiss() }
            Button("Продолжить редактирование", role: .cancel) {}
        } message: {
            Text("Текст, имя и тема сохранятся. После повторного открытия файлы нужно будет выбрать заново.")
        }
        .onChange(of: draft) { updatedDraft in
            draftSaveTask?.cancel()
            draftSaveTask = Task {
                do {
                    try await Task.sleep(nanoseconds: 400_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                FourChanDraftStore.save(updatedDraft, board: "4:\(board)", thread: thread)
            }
        }
        .onDisappear {
            draftSaveTask?.cancel()
            FourChanDraftStore.save(draft, board: "4:\(board)", thread: thread)
        }
    }
}

private extension Notification.Name {
    static let fourChanPostingReload = Notification.Name("FourChanPostingReload")
    static let fourChanPostingQuoteSelection = Notification.Name("FourChanPostingQuoteSelection")
    static let fourChanPostingOpenOriginalThread = Notification.Name("FourChanPostingOpenOriginalThread")
    static let fourChanPostingOpenBoard = Notification.Name("FourChanPostingOpenBoard")
    static let fourChanPostingAllowRetry = Notification.Name("FourChanPostingAllowRetry")
}

private struct FourChanPostingWebView: UIViewRepresentable {
    let url: URL
    let board: String
    let thread: Int
    @Binding var draft: FourChanComposeDraft
    let defaultName: String
    @Binding var attachmentNames: [String]
    @Binding var characterCount: Int
    @Binding var characterLimit: Int?
    @Binding var isSubmitting: Bool
    @Binding var submissionNeedsReview: Bool
    @Binding var submissionMessage: String?
    @Binding var isLoading: Bool
    @Binding var loadError: String?
    let onPosted: (Int, Int?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // .default() — постоянное хранилище WebKit: cookies и данные сайта
        // сохраняются между открытиями формы и повторными созданиями WKWebView.
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "chan24FourChan")
        contentController.addUserScript(WKUserScript(
            source: Coordinator.draftObserverScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        configuration.userContentController = contentController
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
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "chan24FourChan")
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        static let draftObserverScript = #"""
        (() => {
          if (window.__chan24FourChanObserver) return;
          window.__chan24FourChanObserver = true;
          const selectors = 'textarea[name="com"], textarea#com, input[name="name"], input[name="sub"]';
          const report = () => {
            const comment = document.querySelector('textarea[name="com"], textarea#com');
            const name = document.querySelector('input[name="name"]');
            const subject = document.querySelector('input[name="sub"]');
            const files = Array.from(document.querySelectorAll('input[type="file"]'))
              .flatMap(input => Array.from(input.files || []).map(file => ({
                name: file.name,
                size: file.size
              })));
            const maxLength = comment && comment.maxLength > 0 ? comment.maxLength : null;
            window.webkit.messageHandlers.chan24FourChan.postMessage({
              text: comment ? comment.value : '',
              name: name ? name.value : '',
              subject: subject ? subject.value : '',
              files,
              count: comment ? comment.value.length : 0,
              maxLength
            });
          };
          document.addEventListener('input', event => {
            if (event.target && event.target.matches(selectors)) report();
          }, true);
          document.addEventListener('change', event => {
            if (event.target && (event.target.matches(selectors) || event.target.matches('input[type="file"]'))) report();
          }, true);
        })();
        """#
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
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(quoteSelection),
                name: .fourChanPostingQuoteSelection,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(openOriginalThread),
                name: .fourChanPostingOpenOriginalThread,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(openBoard),
                name: .fourChanPostingOpenBoard,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(allowRetryAfterReview),
                name: .fourChanPostingAllowRetry,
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

        @objc private func openOriginalThread() {
            guard parent.thread > 0,
                  let url = URL(string: "https://boards.4chan.org/\(parent.board)/thread/\(parent.thread)") else { return }
            submissionInProgress = false
            parent.isSubmitting = false
            parent.isLoading = true
            parent.submissionMessage = nil
            webView?.isUserInteractionEnabled = true
            webView?.load(URLRequest(url: url))
        }

        @objc private func openBoard() {
            guard let url = URL(string: "https://boards.4chan.org/\(parent.board)/") else { return }
            submissionInProgress = false
            parent.isSubmitting = false
            parent.isLoading = true
            parent.submissionMessage = nil
            webView?.isUserInteractionEnabled = true
            webView?.load(URLRequest(url: url))
        }

        @objc private func allowRetryAfterReview() {
            submissionInProgress = false
            didReportSuccess = false
            didPrefill = false
            parent.isSubmitting = false
            parent.isLoading = true
            webView?.isUserInteractionEnabled = true
            webView?.load(URLRequest(url: parent.url))
        }

        @objc private func quoteSelection() {
            let script = #"""
            (() => {
              const field = document.querySelector('textarea[name="com"], textarea#com');
              if (!field) return;
              const start = field.selectionStart ?? field.value.length;
              const end = field.selectionEnd ?? start;
              const selected = field.value.slice(start, end);
              const quoted = selected
                ? selected.split(/\r?\n/).map(line => line.startsWith('>') ? line : '>' + line).join('\n')
                : '>';
              field.setRangeText(quoted, start, end, 'select');
              field.dispatchEvent(new Event('input', { bubbles: true }));
              field.focus();
            })();
            """#
            webView?.evaluateJavaScript(script)
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard Self.boardHosts.contains(message.frameInfo.securityOrigin.host.lowercased()),
                  let payload = message.body as? [String: Any] else { return }

            let text = payload["text"] as? String ?? ""
            let name = payload["name"] as? String ?? ""
            let subject = payload["subject"] as? String ?? ""
            let nextDraft = FourChanComposeDraft(text: text, name: name, subject: subject)
            parent.draft = nextDraft
            FourChanDraftStore.save(nextDraft, board: "4:\(parent.board)", thread: parent.thread)
            FourChanBoardNameStore.save(name, board: "4:\(parent.board)")

            let files = payload["files"] as? [[String: Any]] ?? []
            parent.attachmentNames = files.map { file in
                let name = file["name"] as? String ?? "Файл"
                let size = file["size"] as? Int ?? 0
                let sizeText = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
                return size > 0 ? "\(name) · \(sizeText)" : name
            }
            parent.characterCount = payload["count"] as? Int ?? text.count
            parent.characterLimit = payload["maxLength"] as? Int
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
            // Открываем штатную форму сайта автоматически при первом показе
            // доски/треда. После POST этого не делаем: сервер может перенаправить
            // на опубликованный тред, и повторное открытие формы было бы ошибкой.
            if !submissionInProgress {
                openComposerIfNeeded(in: webView)
            }
            guard submissionInProgress, !didReportSuccess, let url = webView.url else { return }
            if let confirmation = FourChanSubmissionConfirmation.parse(
                url: url,
                board: parent.board,
                originalThread: parent.thread
            ) {
                didReportSuccess = true
                submissionInProgress = false
                parent.isSubmitting = false
                parent.submissionMessage = "Публикация подтверждена сайтом."
                webView.isUserInteractionEnabled = true
                parent.onPosted(confirmation.threadNumber, confirmation.postNumber)
                return
            }

            webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] value, _ in
                guard let self, self.submissionInProgress else { return }
                self.finishSubmissionFailure(value as? String ?? "")
            }
        }

        /// Показывает штатную форму 4chan без ручного нажатия «Reply» /
        /// «Start a New Thread». Сами поля, CAPTCHA и отправка остаются сайта.
        private func openComposerIfNeeded(in webView: WKWebView) {
            let actionTitle = parent.thread == 0 ? "Start a New Thread" : "Reply"
            let encodedTitle = (try? JSONSerialization.data(withJSONObject: [actionTitle]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\(actionTitle)\"]"
            let script = """
            (() => {
              if (window.__chan24ComposerOpened) return;
              const visible = element => {
                if (!element || !element.getClientRects().length) return false;
                const style = window.getComputedStyle(element);
                return style.display !== 'none' && style.visibility !== 'hidden';
              };
              const comment = document.querySelector('textarea[name="com"], textarea#com');
              if (visible(comment)) {
                window.__chan24ComposerOpened = true;
                return;
              }
              const title = \(encodedTitle)[0];
              const normalize = value => (value || '').replace(/[\\[\\]]/g, '').replace(/\\s+/g, ' ').trim();
              const findButton = () => {
                const direct = document.querySelector('#togglePostFormLink');
                if (direct && normalize(direct.textContent) === title) return direct;
                return Array.from(document.querySelectorAll('a, button, input[type="button"]'))
                  .find(element => normalize(element.textContent || element.value) === title);
              };
              const open = () => {
                if (window.__chan24ComposerOpened) return true;
                const field = document.querySelector('textarea[name="com"], textarea#com');
                if (visible(field)) {
                  window.__chan24ComposerOpened = true;
                  return true;
                }
                const button = findButton();
                if (!button) return false;
                button.click();
                window.__chan24ComposerOpened = true;
                return true;
              };
              if (open()) return;
              const observer = new MutationObserver(() => {
                if (open()) observer.disconnect();
              });
              observer.observe(document.documentElement, { childList: true, subtree: true, attributes: true });
              window.setTimeout(() => observer.disconnect(), 15000);
            })();
            """
            webView.evaluateJavaScript(script)
        }

        private func prefillInitialText(in webView: WKWebView) {
            let name = parent.draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let subject = parent.draft.subject
            let text = parent.draft.text
            let fallbackName = name.isEmpty
                ? parent.defaultName.trimmingCharacters(in: .whitespacesAndNewlines)
                : name
            guard !text.isEmpty || !fallbackName.isEmpty || !subject.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: [text, fallbackName, subject]),
                  let encoded = String(data: data, encoding: .utf8) else { return }
            let script = """
            (() => {
              const values = \(encoded);
              const initialText = values[0];
              const defaultName = values[1];
              const initialSubject = values[2];
              const apply = () => {
                let complete = true;
                const field = document.querySelector('textarea[name="com"], textarea#com');
                if (!field) {
                  complete = false;
                } else if (field.dataset.chan24Prefilled !== '1') {
                  if (!field.value.trim() && initialText) field.value = initialText;
                  field.dataset.chan24Prefilled = '1';
                  field.dispatchEvent(new Event('input', { bubbles: true }));
                  field.dispatchEvent(new Event('change', { bubbles: true }));
                  if (initialText) field.focus();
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
                if (initialSubject) {
                  const subjectField = document.querySelector('input[name="sub"]');
                  if (!subjectField) {
                    complete = false;
                  } else if (!subjectField.value.trim()) {
                    subjectField.value = initialSubject;
                    subjectField.dispatchEvent(new Event('input', { bubbles: true }));
                    subjectField.dispatchEvent(new Event('change', { bubbles: true }));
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

        private func finishSubmissionFailure(_ responseText: String) {
            submissionInProgress = false
            parent.submissionNeedsReview = true
            UserDefaults.standard.set(
                true,
                forKey: "fourChanPostSubmissionUncertain.\(parent.board).\(parent.thread)"
            )
            parent.isSubmitting = false
            webView?.isUserInteractionEnabled = true
            let lines = responseText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let summary = String(lines.suffix(4).joined(separator: " · ").prefix(400))
            parent.submissionMessage = summary.isEmpty
                ? "4chan не подтвердил публикацию. Не отправляйте пост повторно, пока не проверите исходный тред."
                : "Ответ сайта: \(summary)"
            AppLog.add("4chan-post", "Сайт не подтвердил отправку; повторная отправка не выполнялась.")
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
            if nsError.code == NSURLErrorCancelled {
                if submissionInProgress {
                    submissionInProgress = false
                    parent.isSubmitting = false
                    webView?.isUserInteractionEnabled = true
                    parent.submissionMessage = "Отправка была прервана. Результат неизвестен — сначала проверьте тред, не отправляйте повторно."
                    AppLog.add("4chan-post", "Навигация отменена во время отправки; результат неизвестен.")
                }
                return
            }
            let wasSubmitting = submissionInProgress
            submissionInProgress = false
            if wasSubmitting {
                parent.submissionNeedsReview = true
                parent.isSubmitting = false
                webView?.isUserInteractionEnabled = true
                parent.submissionMessage = "Соединение прервалось после отправки. Не нажимайте «Отправить» повторно, пока не проверите тред: сервер мог принять пост."
                AppLog.add("4chan-post", "Сетевое соединение прервалось после начала отправки; результат неизвестен.")
                return
            }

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
            // Переход target=_blank уже перенаправляется в основной WKWebView
            // в decidePolicyFor. Здесь не загружаем его второй раз.
            return nil
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.isLoading = false
            didPrefill = false
            let wasSubmitting = submissionInProgress
            submissionInProgress = false
            if wasSubmitting {
                parent.submissionNeedsReview = true
                parent.isSubmitting = false
                webView.isUserInteractionEnabled = true
                parent.submissionMessage = "Страница перезапустилась во время отправки. Результат неизвестен — сначала проверьте тред, не отправляйте повторно."
            } else {
                parent.loadError = "Встроенная страница 4chan была перезапущена iOS. Обновите её."
            }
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
            if let scheme = navigationAction.request.url?.scheme?.lowercased(),
               scheme != "https" && scheme != "http" {
                decisionHandler(.cancel)
                return
            }

            if let url = navigationAction.request.url,
               Self.postingHosts.contains(url.host?.lowercased() ?? ""),
               url.path == "/\(parent.board)/post",
               navigationAction.request.httpMethod?.uppercased() == "POST" {
                // Повторный POST блокируется после неопределённого результата.
                // Для target=_blank допускаем второй callback того же запроса,
                // пока submissionInProgress уже выставлен первым callback.
                if parent.submissionNeedsReview && !submissionInProgress {
                    parent.submissionMessage = "Сначала проверьте тред или доску. Повторная отправка пока заблокирована."
                    decisionHandler(.cancel)
                    return
                }
                if !submissionInProgress {
                    submissionInProgress = true
                    didReportSuccess = false
                    parent.submissionNeedsReview = true
                    UserDefaults.standard.set(
                        true,
                        forKey: "fourChanPostSubmissionUncertain.\(parent.board).\(parent.thread)"
                    )
                    parent.isSubmitting = true
                    parent.submissionMessage = nil
                    webView.isUserInteractionEnabled = false
                }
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
