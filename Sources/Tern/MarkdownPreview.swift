import AppKit
import SwiftUI
import TernCore
import WebKit

/// The Markdown of a document as a page, beside its editor. It follows the text as it is typed.
struct MarkdownPreview: NSViewRepresentable {
    let model: AppModel
    let document: Document
    /// Changes with every edit, which is what makes SwiftUI call `updateNSView`.
    let version: Int

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Markdown may hold HTML from anywhere. Nothing in the page runs; only Tern's own updates do.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = Theme.background
        view.allowsMagnification = true
        context.coordinator.view = view
        Self.current = view
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.show(document) }

    /// The preview on screen, for the smoke test.
    nonisolated(unsafe) static weak var current: WKWebView?

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var view: WKWebView?
        private let model: AppModel
        private var shown: (id: UUID, url: URL?)?
        private var isLoaded = false
        private var pending: Task<Void, Never>?
        private static var images: [String: (date: Date?, data: String)] = [:]

        init(model: AppModel) { self.model = model }

        func show(_ document: Document) {
            let isSame = shown?.id == document.id && shown?.url == document.url
            pending?.cancel()
            // Typing renders once it pauses; another file shows at once.
            pending = Task { [weak self] in
                if isSame { try? await Task.sleep(for: .milliseconds(120)) }
                guard !Task.isCancelled, let self, let view else { return }
                let folder = document.url?.deletingLastPathComponent()
                let body = Self.embedImages(in: Markdown.html(document.editor.text), folder: folder)
                guard isSame, isLoaded else {
                    shown = (document.id, document.url)
                    isLoaded = false
                    view.loadHTMLString(Self.page(body), baseURL: folder)
                    return
                }
                // Replacing only the content keeps the place the reader scrolled to.
                do {
                    _ = try await view.callAsyncJavaScript("document.getElementById('content').innerHTML = html", arguments: ["html": body], in: nil, contentWorld: .page)
                } catch {
                    view.loadHTMLString(Self.page(body), baseURL: folder)
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { isLoaded = true }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let folder = shown?.url?.deletingLastPathComponent()
            guard action.navigationType == .linkActivated, let url = action.request.url else { return Self.policy(for: action, folder: folder) }
            // A link to a heading on this page.
            if url.fragment != nil, url.scheme == "about" || url.standardizedFileURL.path == folder?.standardizedFileURL.path { return .allow }
            if url.isFileURL {
                var plain = URLComponents(url: url, resolvingAgainstBaseURL: false)
                plain?.fragment = nil
                if let file = plain?.url, FileManager.default.fileExists(atPath: file.path) { model.open(file) } else { NSSound.beep() }
            } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
            return .cancel
        }

        /// Without a click only Tern's own text may load. HTML can also ask for another page with a refresh tag or a form,
        /// and that would replace the document with a website.
        static func policy(for action: WKNavigationAction, folder: URL?) -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame != false, let url = action.request.url else { return .allow }
            let isOwn = url.scheme == "about" || (url.isFileURL && url.standardizedFileURL.path == folder?.standardizedFileURL.path)
            return isOwn ? .allow : .cancel
        }

        /// A page loaded from text may not read files, so pictures beside the document travel inside the page.
        static func embedImages(in html: String, folder: URL?) -> String {
            guard let folder, html.contains("<img") else { return html }
            return html.replacing(/(<img\b[^>]*?\bsrc=")([^"]+)"/) { match in
                let source = String(match.2)
                guard !source.contains(":"), !source.hasPrefix("//"), !source.hasPrefix("#"),
                      let path = source.split(separator: "?").first?.split(separator: "#").first.map(String.init)?.removingPercentEncoding else { return String(match.0) }
                let file = URL(fileURLWithPath: path, relativeTo: folder).standardizedFileURL
                let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "svg": "image/svg+xml", "webp": "image/webp"]
                guard let type = types[file.pathExtension.lowercased()] else { return String(match.0) }
                let date = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
                if let known = images[file.path], known.date == date { return "\(match.1)\(known.data)\"" }
                guard let data = try? Data(contentsOf: file), data.count < 8_000_000 else { return String(match.0) }
                let embedded = "data:\(type);base64,\(data.base64EncodedString())"
                images[file.path] = (date, embedded)
                return "\(match.1)\(embedded)\""
            }
        }

        private static func page(_ body: String) -> String {
            "<!doctype html><html><head><meta charset=\"utf-8\"><style>\(style)</style></head><body><main id=\"content\">\(body)</main></body></html>"
        }

        /// The editor's own colors, so the page and the code beside it belong together.
        static let style = """
        :root { color-scheme: light dark; --bg: #FDFDFC; --text: #1D2126; --dim: #6B7280; --line: #E9E9E6; --soft: #F4F5F4; --accent: #0F8B8D;
          --comment: #8A939E; --string: #1A7F4B; --number: #B35900; --keyword: #A0309C; --type: #0B7285; --function: #2358C5; --tag: #B42343; }
        @media (prefers-color-scheme: dark) { :root { --bg: #1A1B1E; --text: #E3E5E8; --dim: #9299A3; --line: #292B30; --soft: #212226; --accent: #5CC8C4;
          --comment: #6F7785; --string: #8FCB9B; --number: #E0A872; --keyword: #D08FDB; --type: #72C7D1; --function: #82AAF5; --tag: #EC8A97; } }
        html { background: var(--bg); }
        body { margin: 0; color: var(--text); font: 14px/1.65 -apple-system, system-ui, sans-serif; -webkit-font-smoothing: antialiased; }
        main { max-width: 720px; margin: 0 auto; padding: 22px 32px 64px; overflow-wrap: break-word; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 0.55em; font-weight: 600; letter-spacing: -0.01em; }
        h1 { font-size: 1.9em; } h2 { font-size: 1.4em; } h3 { font-size: 1.15em; } h4, h5, h6 { font-size: 1em; }
        h1, h2 { padding-bottom: 0.3em; border-bottom: 1px solid var(--line); }
        main > :first-child { margin-top: 0; }
        p, ul, ol, pre, table, blockquote { margin: 0 0 1em; }
        ul, ol { padding-left: 1.6em; } li { margin: 0.2em 0; } li > ul, li > ol { margin-bottom: 0; }
        li.task { list-style: none; margin-left: -1.35em; } input[type=checkbox] { margin: 0 0.35em 0 0; accent-color: var(--accent); }
        a { color: var(--accent); text-decoration: none; } a:hover { text-decoration: underline; }
        code, pre { font: 12.5px/1.55 ui-monospace, "SF Mono", Menlo, monospace; }
        code { background: var(--soft); border: 1px solid var(--line); border-radius: 5px; padding: 0.1em 0.35em; }
        pre { background: var(--soft); border: 1px solid var(--line); border-radius: 8px; padding: 12px 14px; overflow-x: auto; }
        pre code { background: none; border: 0; padding: 0; }
        blockquote { border-left: 3px solid var(--accent); padding: 0.1em 0 0.1em 1em; color: var(--dim); }
        blockquote > :last-child { margin-bottom: 0; }
        table { border-collapse: collapse; display: block; overflow-x: auto; }
        th, td { border: 1px solid var(--line); padding: 6px 12px; text-align: left; } th { background: var(--soft); font-weight: 600; }
        hr { border: 0; border-top: 1px solid var(--line); margin: 2em 0; }
        img, video { max-width: 100%; } del { color: var(--dim); } kbd { font: 12px ui-monospace, monospace; border: 1px solid var(--line); border-bottom-width: 2px; border-radius: 5px; padding: 0.05em 0.4em; }
        .t-comment { color: var(--comment); } .t-string, .t-iri { color: var(--string); } .t-number, .t-decorator, .t-attribute, .t-interpolation { color: var(--number); }
        .t-keyword, .t-emphasis { color: var(--keyword); } .t-type, .t-prefix { color: var(--type); } .t-function, .t-property, .t-heading { color: var(--function); }
        .t-tag, .t-variable { color: var(--tag); }
        """
    }
}
