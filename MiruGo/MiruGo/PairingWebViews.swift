import SwiftUI
import WebKit

private struct LocalHTMLWebView: UIViewRepresentable {
    let html: String
    let handlerName: String
    let onMessage: ([String: Any], WKWebView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onMessage: onMessage)
    }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: handlerName)

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.isOpaque = true
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onMessage = onMessage
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var onMessage: ([String: Any], WKWebView) -> Void

        init(onMessage: @escaping ([String: Any], WKWebView) -> Void) {
            self.onMessage = onMessage
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let webView = message.webView else { return }
            onMessage(body, webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url {
                UIApplication.shared.open(url)
            }
            return nil
        }
    }

    static func sendResult(_ webView: WKWebView, ok: Bool, text: String) {
        let escaped: String
        if let data = try? JSONEncoder().encode(text), let json = String(data: data, encoding: .utf8) {
            escaped = json
        } else {
            escaped = "\"Done\""
        }
        webView.evaluateJavaScript("window.__miruResult && window.__miruResult(\(ok ? "true" : "false"), \(escaped));")
    }
}

struct AniListPairingSheet: View {
    let accounts: Accounts
    @Environment(\.dismiss) private var dismiss
    @AppStorage("anilist.ios.client") private var savedClientID = ""

    var body: some View {
        NavigationStack {
            LocalHTMLWebView(
                html: Self.htmlPage(clientID: savedClientID),
                handlerName: "miruAni"
            ) { payload, webView in
                let raw = (payload["token"] as? String) ?? ""
                let submittedClient = ((payload["clientID"] as? String) ?? "").filter(\.isNumber)
                guard let token = AniTokenParser.extract(from: raw) else {
                    LocalHTMLWebView.sendResult(webView, ok: false, text: AniTokenParser.validationHint(for: raw))
                    return
                }
                Task { @MainActor in
                    do {
                        let name = try await AniList.viewer(token)
                        try Vault.save(token, for: "anilist")
                        if !submittedClient.isEmpty { savedClientID = submittedClient }
                        accounts.aniToken = token
                        accounts.username = name
                        accounts.aniError = ""
                        if let profile = try? await AniList.viewerProfile(token) {
                            accounts.username = profile.name
                            accounts.aniAvatar = profile.avatar
                        }
                        LocalHTMLWebView.sendResult(webView, ok: true, text: "Connected as \(accounts.username)! Closing…")
                        try? await Task.sleep(for: .milliseconds(450))
                        dismiss()
                    } catch {
                        let detail = error.localizedDescription + " " + AniTokenParser.formatDiagnostic(for: token)
                        LocalHTMLWebView.sendResult(webView, ok: false, text: detail)
                    }
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Connect AniList")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(Color.primary)
                }
            }
        }
    }

    private static func htmlPage(clientID: String) -> String {
        let escapedClient = clientID.filter(\.isNumber)
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Connect AniList to Miru</title>
        <style>
          body{margin:0;padding:24px 18px;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Helvetica,Arial,sans-serif;background:#fff;color:#111;line-height:1.5}
          main{max-width:440px;margin:0 auto}
          h1{font-size:20px;font-weight:600;margin:0 0 12px}
          p{font-size:14px;margin:8px 0;color:#222}
          .muted{font-size:12px;color:#555}
          label{display:block;font-size:13px;font-weight:600;margin:18px 0 6px}
          input,textarea{width:100%;box-sizing:border-box;border:1px solid #bbb;border-radius:4px;background:#fff;color:#111;padding:10px;font-size:15px;font-family:inherit}
          button,a.btn{display:block;width:100%;box-sizing:border-box;text-align:center;margin-top:12px;padding:11px;border-radius:4px;border:1px solid #111;font-size:14px;font-weight:600;cursor:pointer;text-decoration:none}
          .primary{background:#111;color:#fff}
          .secondary{background:#fff;color:#111}
          .row{display:flex;gap:8px;align-items:center;margin:6px 0 10px}
          .row code{flex:1;padding:8px;border:1px solid #ddd;border-radius:4px;background:#f7f7f7;font-size:12px;word-break:break-all}
          .row button{width:auto;margin:0;padding:8px 12px;font-size:12px}
          ol{padding-left:20px;margin:8px 0 12px;font-size:14px;color:#222}
          ol li{margin:4px 0}
          code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px}
          a{color:#111}
          .ok{color:#166534;font-weight:600;margin-top:12px;font-size:14px}
          .err{color:#b91c1c;font-weight:600;margin-top:12px;font-size:14px}
          hr{border:0;border-top:1px solid #e5e5e5;margin:18px 0}
        :root { color-scheme: light dark; }
              @media (prefers-color-scheme: dark) {
                body { background:#0b0b0b; color:#fafafa }
                ol,p,a { color:#eee }
                .muted { color:#bbb }
                input,textarea,button,.secondary,.row code { background:#212121; color:#fff; border-color:#666 }
                .primary { background:#fafafa; color:#111 }
                .ok { color:#70dd94 }
                .err { color:#ff8484 }
              }
            </style>
        </head>
        <body>
        <main>
          <h1>Connect AniList to Miru</h1>
          <ol>
            <li>Open <a href="https://anilist.co/settings/developer" target="_blank" rel="noopener">AniList</a> in a web browser.</li>
            <li>Go to <b>Settings → Developer → Create New Client</b>.</li>
            <li>Paste this URL into <b>Redirect URL</b> and save:</li>
          </ol>
          <div class="row">
            <code>https://anilist.co/api/v2/oauth/pin</code>
            <button type="button" class="secondary" onclick="copyPin(this)">Copy</button>
          </div>
          <hr>
          <label for="cid">Client ID (numbers only)</label>
          <input id="cid" inputmode="numeric" placeholder="12345" value="\(escapedClient)">
          <a id="auth" class="btn secondary" href="#" target="_blank" rel="noopener">Authorize on AniList</a>
          <p class="muted">Opens in Safari. Copy the full token (starts with <code>eyJ</code>), return here, and paste it below.</p>
          <label for="tok">Access token</label>
          <textarea id="tok" rows="3" placeholder="Paste token or full #access_token=... URL"></textarea>
          <button class="btn primary" type="button" onclick="sendToken()">Connect Miru Go</button>
          <div id="msg"></div>
        </main>
        <script>
        const cidEl = document.getElementById('cid');
        const authEl = document.getElementById('auth');
        function syncAuthLink() {
          const id = cidEl.value.trim();
          if (/^[0-9]+$/.test(id)) {
            authEl.href = 'https://anilist.co/api/v2/oauth/authorize?client_id=' + encodeURIComponent(id) + '&response_type=token';
            authEl.style.opacity = '1';
          } else {
            authEl.href = '#';
            authEl.style.opacity = '0.5';
          }
        }
        syncAuthLink();
        cidEl.addEventListener('input', syncAuthLink);
        authEl.addEventListener('click', (e) => {
          if (!/^[0-9]+$/.test(cidEl.value.trim())) {
            e.preventDefault();
            const msg = document.getElementById('msg');
            msg.className = 'err';
            msg.textContent = 'Enter a valid numeric Client ID first.';
          }
        });
        function copyPin(btn) {
          const text = 'https://anilist.co/api/v2/oauth/pin';
          if (navigator.clipboard) {
            navigator.clipboard.writeText(text).then(() => { btn.textContent = 'Copied'; setTimeout(() => btn.textContent = 'Copy', 1500); });
          } else {
            const ta = document.createElement('textarea'); ta.value = text; document.body.appendChild(ta); ta.select();
            document.execCommand('copy'); ta.remove(); btn.textContent = 'Copied'; setTimeout(() => btn.textContent = 'Copy', 1500);
          }
        }
        window.__miruResult = (ok, text) => {
          const msg = document.getElementById('msg');
          msg.className = ok ? 'ok' : 'err';
          msg.textContent = text;
        };
        function sendToken() {
          const raw = document.getElementById('tok').value.trim();
          const id = cidEl.value.trim();
          const msg = document.getElementById('msg');
          if (!raw) { msg.className='err'; msg.textContent='Paste your token first.'; return; }
          msg.className=''; msg.textContent='Verifying with AniList…';
          window.webkit.messageHandlers.miruAni.postMessage({ token: raw, clientID: id });
        }
        </script>
        </body>
        </html>
        """
    }
}
