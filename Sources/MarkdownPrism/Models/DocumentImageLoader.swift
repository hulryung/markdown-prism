import UniformTypeIdentifiers
import WebKit

/// Serves the images a document refers to by a path of its own, such as
/// `![](images/diagram.png)`.
///
/// The preview page is loaded from the app bundle and may read nothing outside
/// it, so a relative path used to be looked up beside the page rather than
/// beside the document. The page hands such paths over under this scheme
/// instead, and they are resolved and read here, within whatever the sandbox
/// has been granted.
@MainActor
final class DocumentImageLoader: NSObject, WKURLSchemeHandler {
    /// `preview.js` builds its URLs with the same name.
    nonisolated static let scheme = "markdown-image"

    /// The document paths are relative to. An unsaved one has no folder, so
    /// its images have nowhere to come from.
    var documentURL: URL?
    /// An image could not be read until the reader grants its folder.
    var onBlocked: ((URL) -> Void)?

    private let access: FolderGranting
    /// WebKit raises an exception when a task it has stopped is answered.
    private var active: Set<ObjectIdentifier> = []

    init(access: FolderGranting? = nil) {
        self.access = access ?? FolderAccess.shared
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let requestURL = task.request.url,
              let source = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "src" })?.value,
              let file = Self.fileURL(for: source, relativeTo: documentURL),
              // Only images: this is not a way to read arbitrary files.
              let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image)
        else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }

        let id = ObjectIdentifier(task)
        active.insert(id)
        let isGranted = access.activateGrant(containing: file)

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Data(contentsOf: file) }
            }.value
            guard active.remove(id) != nil else { return }

            switch result {
            case .success(let data):
                task.didReceive(URLResponse(
                    url: requestURL,
                    mimeType: type.preferredMIMEType ?? "application/octet-stream",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                ))
                task.didReceive(data)
                task.didFinish()
            case .failure(let error):
                task.didFailWithError(error)
                // With the folder already granted, asking again cannot help.
                if !isGranted, DocumentOpener.isPermissionFailure(error) {
                    onBlocked?(file)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }

    /// The file an image's `src` names, or nil when it is not a local path.
    nonisolated static func fileURL(for source: String, relativeTo documentURL: URL?) -> URL? {
        guard let folder = documentURL?.deletingLastPathComponent(),
              let resolved = URL(string: source, relativeTo: folder)?.absoluteURL,
              resolved.isFileURL,
              resolved.host == nil || resolved.host == ""
        else { return nil }
        // Going through the path drops a query such as GitHub's `?raw=true`.
        return URL(fileURLWithPath: resolved.path).standardizedFileURL
    }
}
