import SwiftUI
import WebKit

struct ArtifactPreview: UIViewRepresentable {
    let source: String
    let diagram: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsLinkPreview = false
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.last != source else { return }
        coordinator.last = source
        coordinator.diagram = diagram ? source : nil
        let policy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'"
        let body = diagram ? "<main>Rendering diagram…</main>" : source
        view.loadHTMLString("""
            <!doctype html><meta http-equiv="Content-Security-Policy" content="\(policy)">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>body{font:16px -apple-system;overflow-wrap:anywhere}svg,img{max-width:100%;height:auto}</style>
            \(body)
            """, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var last: String?
        var diagram: String?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.absoluteString == "about:blank" && action.navigationType == .other ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let diagram else { return }
            guard diagram.utf8.count <= 50_000,
                  let file = Bundle.main.url(forResource: "mermaid.min", withExtension: "txt"),
                  let library = try? String(contentsOf: file, encoding: .utf8) else {
                webView.evaluateJavaScript("document.body.innerText='Diagram unavailable. Check the source size.'")
                return
            }
            // Only the bundled renderer runs. Pass model output as data, never script.
            // The pinned UMD bundle expects its namespace on globalThis even in a function.
            let bootstrap = "var __esbuild_esm_mermaid_nm = globalThis.__esbuild_esm_mermaid_nm = {};\n"
            webView.callAsyncJavaScript(bootstrap + library + """
                mermaid.initialize({startOnLoad:false,securityLevel:'strict',flowchart:{htmlLabels:false}});
                const result = await mermaid.render('diagram', source);
                document.body.innerHTML = result.svg;
                """, arguments: ["source": diagram], in: nil, in: .page) { result in
                if case .failure = result {
                    webView.evaluateJavaScript("document.body.innerText='Cannot render diagram. Check the Mermaid source.'")
                }
            }
        }
    }
}
