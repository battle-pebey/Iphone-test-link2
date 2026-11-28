import SwiftUI
import WebKit
import CoreMotion
import UIKit

@main
struct PhoneLinkApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
    }
}

/// Strips "http://", ports and paths so "http://192.168.1.20:8080/" becomes "192.168.1.20".
func cleanHost(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    for p in ["https://", "http://"] where t.hasPrefix(p) { t.removeFirst(p.count) }
    if let i = t.firstIndex(where: { $0 == "/" || $0 == ":" }) { t = String(t[..<i]) }
    return t
}

struct RootView: View {
    @AppStorage("pcHost") private var host = ""
    @State private var changing = false

    var body: some View {
        ZStack {
            Color(red: 0.055, green: 0.063, blue: 0.075).ignoresSafeArea()
            if host.isEmpty || changing {
                SetupView(host: $host, changing: $changing)
            } else if let url = URL(string: "https://\(host):8443/") {
                PhoneLinkWeb(url: url, onChangePC: { changing = true })
                    .ignoresSafeArea()
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }   // keep the screen awake while driving
    }
}

struct SetupView: View {
    @Binding var host: String
    @Binding var changing: Bool
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 36) {
            VStack(spacing: 10) {
                Image(systemName: "steeringwheel")
                    .font(.system(size: 56)).foregroundColor(.white)
                Text("PhoneLink").font(.title.bold()).foregroundColor(.white)
                Text("Enter your PC's address.\nIt is shown in the PhoneLink window on your PC under the QR code.")
                    .font(.footnote).foregroundColor(.gray).multilineTextAlignment(.center)
            }
            VStack(spacing: 12) {
                TextField("192.168.1.20", text: $draft)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(14)
                    .background(Color(white: 0.12)).cornerRadius(12)
                    .foregroundColor(.white)
                Button {
                    let h = cleanHost(draft)
                    if !h.isEmpty { host = h; changing = false }
                } label: {
                    Text("Connect").font(.headline).frame(maxWidth: .infinity).padding(14)
                        .background(Color(red: 0.18, green: 0.42, blue: 1)).foregroundColor(.white).cornerRadius(14)
                }
                if changing && !host.isEmpty {
                    Button("Cancel") { changing = false }.foregroundColor(.gray)
                }
            }
            .frame(maxWidth: 300)
        }
        .padding(30)
        .onAppear { draft = host }
    }
}

struct PhoneLinkWeb: UIViewRepresentable {
    let url: URL
    var onChangePC: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let uc = WKUserContentController()
        uc.add(context.coordinator, name: "haptic")
        uc.add(context.coordinator, name: "changePC")
        cfg.userContentController = uc
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        context.coordinator.startMotion()
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.stopMotion()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: PhoneLinkWeb
        weak var web: WKWebView?
        private let motion = CMMotionManager()
        private let light = UIImpactFeedbackGenerator(style: .light)
        private let heavy = UIImpactFeedbackGenerator(style: .heavy)

        init(_ parent: PhoneLinkWeb) {
            self.parent = parent
            light.prepare(); heavy.prepare()
        }

        // Taptic Engine haptics requested by the page
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            switch m.name {
            case "haptic":
                if (m.body as? String) == "heavy" { heavy.impactOccurred(); heavy.prepare() }
                else { light.impactOccurred(); light.prepare() }
            case "changePC":
                DispatchQueue.main.async { self.parent.onChangePC() }
            default: break
            }
        }

        // Gyro / gravity -> page (same maths as the browser version, calibrate + invert still apply)
        func startMotion() {
            guard motion.isDeviceMotionAvailable else { return }
            motion.deviceMotionUpdateInterval = 1.0 / 60.0
            motion.startDeviceMotionUpdates(to: .main) { [weak self] d, _ in
                guard let g = d?.gravity else { return }
                self?.web?.evaluateJavaScript("window.plMotion&&plMotion(\(g.x),\(g.y))", completionHandler: nil)
            }
        }
        func stopMotion() { motion.stopDeviceMotionUpdates() }

        // Your PC makes its own certificate: trust it, but only for the PC address you typed in.
        func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let ps = challenge.protectionSpace
            if ps.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               let trust = ps.serverTrust, ps.host == parent.url.host {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let html = """
            <body style="background:#0e1013;color:#e8eaed;font-family:-apple-system;text-align:center;padding-top:40px">
            <h2>Can't reach your PC</h2><p style="color:#9aa0a6">Check that PhoneLink is running on the PC, both are on the same Wi-Fi, and the address is right.</p>
            <button style="font-size:17px;padding:12px 22px;border-radius:12px;border:0;background:#2f6bff;color:#fff" onclick="location.href='\(parent.url.absoluteString)'">Retry</button>
            <button style="font-size:17px;padding:12px 22px;border-radius:12px;border:0;background:#232932;color:#fff;margin-left:10px" onclick="webkit.messageHandlers.changePC.postMessage(1)">Change PC</button>
            </body>
            """
            webView.loadHTMLString(html, baseURL: nil)
        }
    }
}
