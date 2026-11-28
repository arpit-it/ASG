// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
// Fixed developer fixture only. No renderer ownership or execution authority.
import AppKit
import WebKit

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

final class FixedProbe: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var view: WKWebView!
    var entered = false
    let mode: String
    init(mode: String) { self.mode = mode }

    func start(path: String) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Separate WKProcessPool instances do not establish process isolation.
        if mode == "finite-stall" {
            configuration.userContentController.add(self, name: "fixedFixture")
        }
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: configuration)
        view.navigationDelegate = self
        let url = URL(fileURLWithPath: path)
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.body.dataset.fixture || 'none'") { value, error in
            let allowed = ["fixed-assets-ok", "fixed-file-canary", "fetch", "image", "websocket", "navigation"]
            if error == nil, let value = value as? String, allowed.contains(value) {
                print("OBSERVATION=\(value)")
                fflush(stdout)
            }
            if self.mode == "assets" || self.mode == "file-refusal" {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        print("NAV_ERROR_DOMAIN=\(error.domain) CODE=\(error.code)")
        fflush(stdout)
        if mode == "assets" || mode == "file-refusal" {
            NSApplication.shared.terminate(nil)
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard mode == "finite-stall", !entered, message.name == "fixedFixture",
              (message.body as? String) == "fixed-busy-start" else { return }
        entered = true
        print("FINITE_STALL_ENTERED")
        fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            print("PARENT_DEADLINE_DURING_FINITE_STALL")
            fflush(stdout)
            NSApplication.shared.terminate(nil)
        }
    }
}

guard CommandLine.arguments.count == 3,
      ["assets", "file-refusal", "network", "finite-stall"].contains(CommandLine.arguments[1]) else { exit(2) }
let probe = FixedProbe(mode: CommandLine.arguments[1])
probe.start(path: CommandLine.arguments[2])
DispatchQueue.main.asyncAfter(deadline: .now() + (probe.mode == "network" ? 3 : 8)) {
    print(probe.mode == "network" ? "FIXED_PARENT_DEADLINE" : "FALLBACK_DEADLINE")
    fflush(stdout)
    NSApplication.shared.terminate(nil)
}
app.run()
