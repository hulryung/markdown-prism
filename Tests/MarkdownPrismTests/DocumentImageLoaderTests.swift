import WebKit
import XCTest
@testable import MarkdownPrism

@MainActor
final class DocumentImageLoaderTests: XCTestCase {
    private final class NoGrants: FolderGranting {
        func activateGrant(containing fileURL: URL) -> Bool { false }
        func requestGrant(containing fileURL: URL, purpose: FolderAccess.Purpose) -> Bool { false }
    }

    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("my images"), withIntermediateDirectories: true
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func writeImage(_ path: String) throws -> URL {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let url = folder.appendingPathComponent(path)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    /// Renders in the real preview page and reports each image's natural width,
    /// which is 0 for one that did not load.
    private func imageWidths(_ markdown: String, loader: DocumentImageLoader) async throws -> [Int] {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(loader, forURLScheme: DocumentImageLoader.scheme)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        let page = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MarkdownPrism/Resources/preview.html")
        let delegate = LoadWaiter()
        webView.navigationDelegate = delegate
        await withCheckedContinuation { continuation in
            delegate.onLoad = { continuation.resume() }
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        // renderForPrint waits for the images, or for them to fail.
        let widths = try await webView.callAsyncJavaScript("""
            window.setDocumentImages('test');
            await window.renderForPrint(markdown, '', 16);
            return Array.from(document.images, function (image) { return image.naturalWidth; });
            """, arguments: ["markdown": markdown], in: nil, contentWorld: .page)
        return try XCTUnwrap(widths as? [Int])
    }

    private final class LoadWaiter: NSObject, WKNavigationDelegate {
        var onLoad: (() -> Void)?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoad?()
            onLoad = nil
        }
    }

    func test_imagesBesideTheDocument_load() async throws {
        _ = try writeImage("plain.png")
        _ = try writeImage("my images/한글 그림.png")
        let loader = DocumentImageLoader(access: NoGrants())
        loader.documentURL = folder.appendingPathComponent("Notes.md")

        let widths = try await imageWidths("""
            ![](plain.png) ![](./my%20images/한글%20그림.png?raw=true) ![](<my images/한글 그림.png>)

            <p><img src="plain.png" width="40"></p>

            ![](missing.png)
            """, loader: loader)

        XCTAssertEqual(widths, [3, 3, 3, 3, 0])
    }

    func test_otherFiles_areNotServed() async throws {
        try Data("secret".utf8).write(to: folder.appendingPathComponent("secret.txt"))
        let loader = DocumentImageLoader(access: NoGrants())
        loader.documentURL = folder.appendingPathComponent("Notes.md")

        let widths = try await imageWidths("![](secret.txt)", loader: loader)

        XCTAssertEqual(widths, [0])
    }

    func test_anUnreadableImage_isReported() async throws {
        let image = try writeImage("locked.png")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: image.path)
        let loader = DocumentImageLoader(access: NoGrants())
        loader.documentURL = folder.appendingPathComponent("Notes.md")
        var blocked: [String] = []
        loader.onBlocked = { blocked.append($0.lastPathComponent) }

        _ = try await imageWidths("![](locked.png) ![](missing.png)", loader: loader)

        XCTAssertEqual(blocked, ["locked.png"], "a missing file is not something a grant would fix")
    }

    func test_paths_resolveAgainstTheDocument() {
        let document = URL(fileURLWithPath: "/notes/project/Start.md")
        func path(_ source: String) -> String? {
            DocumentImageLoader.fileURL(for: source, relativeTo: document)?.path
        }
        XCTAssertEqual(path("a.png"), "/notes/project/a.png")
        XCTAssertEqual(path("../img/a%20b.png"), "/notes/img/a b.png")
        XCTAssertEqual(path("/tmp/a.png"), "/tmp/a.png")
        XCTAssertNil(path("https://example.com/a.png"))
        XCTAssertNil(DocumentImageLoader.fileURL(for: "a.png", relativeTo: nil))
    }
}
