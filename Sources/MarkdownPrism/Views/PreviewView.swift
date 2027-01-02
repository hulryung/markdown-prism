import SwiftUI
import WebKit

struct PreviewView: NSViewRepresentable {
    static var templateURL: URL? {
        #if SWIFT_PACKAGE
        return Bundle.module.url(
            forResource: "preview",
            withExtension: "html",
            subdirectory: "Resources"
        )
        #else
        return Bundle.main.resourceURL?
            .appendingPathComponent("Resources")
            .appendingPathComponent("preview.html")
        #endif
    }

    let markdown: String
    /// The version to mark `markdown`'s changes against, or nil to render it
    /// plainly.
    var baseline: String?
    let zoomScale: Double
    let searchText: String
    let searchRevision: Int
    let isRegex: Bool
    let useFullWidth: Bool
    let fontStack: String
    let fontSize: CGFloat
    let scrollSync: ScrollSyncBus
    /// Raised to step to the next change and lowered to step back, the same way
    /// `searchRevision` drives find.
    var changeRevision: Int = 0
    var fileURL: URL?
    /// Raised when a folder has been granted, to load its images again.
    var imageRevision: Int = 0
    /// An image the sandbox would not let the preview read.
    var onImageBlocked: ((URL) -> Void)?
    var onOpenFile: ((URL) -> Void)?
    var onSearchResults: ((Int, Int) -> Void)?
    var onChangesCounted: ((Int, Int) -> Void)?
    /// A rendered checkbox was clicked: the zero-based source line of its
    /// item and the state it was set to.
    var onTaskToggle: ((Int, Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let handler = WeakScriptMessageHandler(delegate: context.coordinator)
        config.userContentController.add(handler, name: "linkClicked")
        config.userContentController.add(handler, name: "previewScrolled")
        config.userContentController.add(handler, name: "taskToggled")
        config.setURLSchemeHandler(context.coordinator.images, forURLScheme: DocumentImageLoader.scheme)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.pageZoom = zoomScale
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        context.coordinator.currentZoomScale = zoomScale
        context.coordinator.pendingSearchText = searchText
        context.coordinator.pendingSearchRevision = searchRevision
        context.coordinator.pendingIsRegex = isRegex
        context.coordinator.pendingFullWidth = useFullWidth
        context.coordinator.pendingTypography = Typography(stack: fontStack, size: fontSize)
        context.coordinator.fileURL = fileURL
        context.coordinator.pendingImageRevision = imageRevision
        context.coordinator.images.onBlocked = onImageBlocked
        context.coordinator.onOpenFile = onOpenFile
        context.coordinator.onSearchResults = onSearchResults
        context.coordinator.onChangesCounted = onChangesCounted
        context.coordinator.onTaskToggle = onTaskToggle
        context.coordinator.pendingChangeRevision = changeRevision
        context.coordinator.bind(to: scrollSync)

        if let templateURL = Self.templateURL, FileManager.default.fileExists(atPath: templateURL.path) {
            webView.loadFileURL(templateURL, allowingReadAccessTo: templateURL.deletingLastPathComponent())
        } else {
            webView.loadHTMLString("<html><body><pre>Failed to load preview template.</pre></body></html>", baseURL: nil)
        }

        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let c = context.coordinator
        c.currentMarkdown = markdown
        c.currentBaseline = baseline
        c.currentZoomScale = zoomScale
        c.pendingSearchText = searchText
        c.pendingSearchRevision = searchRevision
        c.pendingIsRegex = isRegex
        c.pendingFullWidth = useFullWidth
        c.pendingTypography = Typography(stack: fontStack, size: fontSize)
        c.pendingChangeRevision = changeRevision
        c.fileURL = fileURL
        c.pendingImageRevision = imageRevision
        c.images.onBlocked = onImageBlocked
        c.onOpenFile = onOpenFile
        c.onTaskToggle = onTaskToggle
        c.onSearchResults = onSearchResults
        c.onChangesCounted = onChangesCounted
        c.bind(to: scrollSync)
        if c.isLoaded {
            c.sync()
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var isLoaded = false
        var currentMarkdown = ""
        var currentBaseline: String?
        private var renderedMarkdown: String?
        private var renderedBaseline: String?
        var currentZoomScale = ZoomState.defaultScale
        var pendingSearchText = ""
        var pendingSearchRevision = 0
        var pendingIsRegex = false
        var pendingFullWidth = false
        var pendingTypography = Typography(stack: "", size: 16)
        private var appliedTypography: Typography?
        private var appliedFullWidth: Bool?
        private var appliedSearchText: String?
        private var appliedSearchRevision = 0
        private var appliedIsRegex = false
        var fileURL: URL?
        let images = DocumentImageLoader()
        var pendingImageRevision = 0
        private var appliedImageSource: ImageSource?
        var onOpenFile: ((URL) -> Void)?
        var onSearchResults: ((Int, Int) -> Void)?
        var onTaskToggle: ((Int, Bool) -> Void)?
        var onChangesCounted: ((Int, Int) -> Void)?
        var pendingChangeRevision = 0
        private var appliedChangeRevision = 0
        private weak var scrollSync: ScrollSyncBus?

        func bind(to scrollSync: ScrollSyncBus) {
            self.scrollSync = scrollSync
            scrollSync.scrollPreview = { [weak self] line in
                self?.scrollToSourceLine(line)
            }
        }

        private func scrollToSourceLine(_ line: Int) {
            guard isLoaded, let webView else { return }
            webView.evaluateJavaScript("window.scrollToSourceLine(\(line));") { _, _ in }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            renderedMarkdown = nil
            renderedBaseline = nil
            appliedSearchText = nil
            appliedTypography = nil
            appliedImageSource = nil
            sync()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            switch message.name {
            case "linkClicked":
                guard let href = message.body as? String else { return }
                handleLinkClick(href: href)
            case "previewScrolled":
                guard let line = message.body as? NSNumber else { return }
                scrollSync?.previewDidScroll(toLine: line.intValue)
            case "taskToggled":
                guard let body = message.body as? [String: Any],
                      let line = body["line"] as? NSNumber,
                      let checked = body["checked"] as? Bool else { return }
                onTaskToggle?(line.intValue, checked)
            default:
                break
            }
        }

        func sync() {
            guard isLoaded else { return }
            applyZoomIfNeeded()
            applyFullWidthIfNeeded()
            applyTypographyIfNeeded()
            applyImageSourceIfNeeded()
            let didRender = renderIfNeeded()
            if didRender {
                appliedSearchText = nil
                // A fresh render starts from no current change, so a revision
                // left over from the previous document must not step it.
                appliedChangeRevision = pendingChangeRevision
            }
            searchIfNeeded()
            navigateChangesIfNeeded()
        }

        private func navigateChangesIfNeeded() {
            guard let webView else { return }
            guard pendingChangeRevision != appliedChangeRevision else { return }

            let function = pendingChangeRevision > appliedChangeRevision ? "nextChange" : "previousChange"
            appliedChangeRevision = pendingChangeRevision
            webView.evaluateJavaScript("window.\(function)();") { [weak self] result, _ in
                self?.handleChangeSummary(result)
            }
        }

        /// Renders report how many changes they produced; anything else — a
        /// plain render, or a failure — means there are none to step through.
        private func handleChangeSummary(_ result: Any?) {
            let count = (result as? [String: Any])?["count"] as? Int ?? 0
            let current = (result as? [String: Any])?["current"] as? Int ?? 0
            DispatchQueue.main.async { self.onChangesCounted?(count, current) }
        }

        private func applyFullWidthIfNeeded() {
            guard let webView else { return }
            guard pendingFullWidth != appliedFullWidth else { return }
            appliedFullWidth = pendingFullWidth
            webView.evaluateJavaScript("window.setFullWidth(\(pendingFullWidth));") { _, _ in }
        }

        private func applyTypographyIfNeeded() {
            guard let webView else { return }
            guard pendingTypography != appliedTypography else { return }
            appliedTypography = pendingTypography

            guard let encoded = try? JSONEncoder().encode(pendingTypography.stack),
                  let stack = String(data: encoded, encoding: .utf8) else { return }
            webView.evaluateJavaScript(
                "window.setTypography(\(stack), \(pendingTypography.size));"
            ) { _, _ in }
        }

        private struct ImageSource: Equatable {
            let fileURL: URL?
            let revision: Int
        }

        /// Image addresses are written into the page as it renders, so a new
        /// document folder or a new grant needs a fresh render to show.
        private func applyImageSourceIfNeeded() {
            guard let webView else { return }
            let source = ImageSource(fileURL: fileURL, revision: pendingImageRevision)
            guard source != appliedImageSource else { return }
            appliedImageSource = source
            images.documentURL = fileURL
            let token = fileURL == nil ? "" : UUID().uuidString
            webView.evaluateJavaScript("window.setDocumentImages('\(token)');") { _, _ in }
            renderedMarkdown = nil
        }

        private func applyZoomIfNeeded() {
            guard let webView else { return }
            if webView.pageZoom != currentZoomScale {
                webView.pageZoom = currentZoomScale
            }
        }

        private func renderIfNeeded() -> Bool {
            guard let webView else { return false }
            guard renderedMarkdown != currentMarkdown || renderedBaseline != currentBaseline else {
                return false
            }
            guard let markdown = Self.jsonString(currentMarkdown) else { return false }

            let script: String
            if let baseline = currentBaseline {
                guard let encodedBaseline = Self.jsonString(baseline) else { return false }
                script = "window.renderDiff(\(encodedBaseline), \(markdown));"
            } else {
                script = "window.renderMarkdown(\(markdown));"
            }

            webView.evaluateJavaScript(script) { [weak self] result, error in
                if let error { print("render error: \(error.localizedDescription)") }
                self?.handleChangeSummary(result)
            }
            renderedMarkdown = currentMarkdown
            renderedBaseline = currentBaseline
            return true
        }

        private static func jsonString(_ value: String) -> String? {
            guard let encoded = try? JSONEncoder().encode(value) else { return nil }
            return String(data: encoded, encoding: .utf8)
        }

        private func searchIfNeeded() {
            guard let webView else { return }

            if pendingSearchText != appliedSearchText || pendingIsRegex != appliedIsRegex {
                appliedSearchText = pendingSearchText
                appliedSearchRevision = pendingSearchRevision
                appliedIsRegex = pendingIsRegex

                if pendingSearchText.isEmpty {
                    webView.evaluateJavaScript("window.clearFindHighlights();") { _, _ in }
                    DispatchQueue.main.async { self.onSearchResults?(0, 0) }
                } else {
                    guard let encoded = try? JSONEncoder().encode(pendingSearchText),
                          let jsonString = String(data: encoded, encoding: .utf8) else { return }
                    let regexFlag = pendingIsRegex ? "true" : "false"
                    webView.evaluateJavaScript("window.findInPreview(\(jsonString), \(regexFlag));") { [weak self] result, _ in
                        self?.handleSearchResult(result)
                    }
                }
            } else if pendingSearchRevision != appliedSearchRevision {
                let fn = pendingSearchRevision > appliedSearchRevision ? "findNextMatch" : "findPreviousMatch"
                appliedSearchRevision = pendingSearchRevision
                webView.evaluateJavaScript("window.\(fn)();") { [weak self] result, _ in
                    self?.handleSearchResult(result)
                }
            }
        }

        private func handleSearchResult(_ result: Any?) {
            guard let dict = result as? [String: Any],
                  let count = dict["count"] as? Int,
                  let current = dict["current"] as? Int else { return }
            DispatchQueue.main.async { self.onSearchResults?(count, current) }
        }

        func handleLinkClick(href: String) {
            switch MarkdownLink.destination(for: href, relativeTo: fileURL) {
            case .external(let url):
                NSWorkspace.shared.open(url)
            case .document(let url):
                // An existence check can fail solely because access has not
                // been granted. Let the document opener report and recover it.
                DispatchQueue.main.async { self.onOpenFile?(url) }
            case nil:
                break
            }
        }
    }
}

/// The preview's body face and base size, as chosen in Settings.
struct Typography: Equatable {
    var stack: String
    var size: CGFloat
}

/// Weak wrapper to avoid retain cycle between WKUserContentController and Coordinator.
private class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}
