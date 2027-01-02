import WebKit
import UniformTypeIdentifiers

/// A separate light-mode page keeps printing independent of the editor's
/// debounce, scroll position, zoom, find highlights and comparison state.
@MainActor
final class DocumentOutput: NSObject, WKNavigationDelegate {
    private let page: WKWebView
    private let images = DocumentImageLoader()
    private var loading: CheckedContinuation<Void, Error>?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(images, forURLScheme: DocumentImageLoader.scheme)
        page = WKWebView(frame: NSRect(x: 0, y: 0, width: 760, height: 1000), configuration: configuration)
        super.init()
    }

    func present(markdown: String, documentURL: URL?, title: String, font: String, size: CGFloat, exportPDF: Bool) async throws {
        guard let window = NSApp.keyWindow else { return }
        var destination: URL?
        if exportPDF {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = title + ".pdf"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        }
        try await prepare(markdown: markdown, documentURL: documentURL, font: font, size: size)
        try await run(title: title, destination: destination, window: window)
    }

    func prepare(markdown: String, documentURL: URL? = nil, font: String, size: CGFloat) async throws {
        guard let url = PreviewView.templateURL else { throw CocoaError(.fileNoSuchFile) }
        page.appearance = NSAppearance(named: .aqua)
        page.navigationDelegate = self
        images.documentURL = documentURL
        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            page.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        _ = try await page.callAsyncJavaScript(
            "window.setDocumentImages(images); return await window.renderForPrint(markdown, font, size);",
            arguments: ["images": documentURL == nil ? "" : "print", "markdown": markdown, "font": font, "size": size],
            in: nil, contentWorld: .page
        )
    }

    private var completion: CheckedContinuation<Bool, Never>?

    @objc private func printed(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        completion?.resume(returning: success)
        completion = nil
    }

    func run(title: String, destination: URL?, window: NSWindow) async throws {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        // Stage the PDF so a failed print job cannot truncate an existing file.
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        if destination != nil {
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = temporary
        }
        let operation = page.printOperation(with: info)
        // WebKit needs the main event loop to finish pagination. Synchronous
        // run() can start emitting pages before WebKit reports the page count.
        operation.canSpawnSeparateThread = true
        operation.jobTitle = title
        operation.showsPrintPanel = destination == nil
        operation.showsProgressPanel = destination == nil
        let completed = await withCheckedContinuation { continuation in
            completion = continuation
            operation.runModal(for: window, delegate: self, didRun: #selector(printed(_:success:context:)), contextInfo: nil)
        }
        if let destination {
            guard completed else { throw CocoaError(.fileWriteUnknown) }
            try Data(contentsOf: temporary).write(to: destination, options: .atomic)
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        loading?.resume(with: result)
        loading = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(CocoaError(.coderInvalidValue)))
    }
}
