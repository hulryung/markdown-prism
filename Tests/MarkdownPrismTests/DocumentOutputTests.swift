import PDFKit
import XCTest
@testable import MarkdownPrism

final class DocumentOutputTests: XCTestCase {
    @MainActor
    func test_exportPDF_paginatesRenderedMarkdown() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = NSApplication.shared
        let output = DocumentOutput()
        let markdown = """
        # FirstTitle

        ```mermaid
        graph LR
        A --> B
        ```

        $x^2$

        ```
        \(String(repeating: "a", count: 250))CodeEnd
        ```

        \(String(repeating: "Paragraph\n\n", count: 100))
        **LastWord**
        """
        try await output.prepare(markdown: markdown, font: "", size: 16)
        let window = NSWindow()
        try await output.run(title: "Example", destination: url, window: window)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        let text = try XCTUnwrap(pdf.string)
        XCTAssertTrue(text.contains("FirstTitle"))
        XCTAssertTrue(text.filter { !$0.isWhitespace }.contains(String(repeating: "a", count: 250) + "CodeEnd"))
        XCTAssertTrue(text.contains("LastWord"))
        XCTAssertFalse(text.contains("**"))
        XCTAssertFalse(text.contains("graph LR"))
    }
}
