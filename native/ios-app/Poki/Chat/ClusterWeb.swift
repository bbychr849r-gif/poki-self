import SwiftUI
import WebKit

/// 集群 · 手机端 —— 页面住在服务端（https://cafe.zhiyincafe.com/app/），
/// 改版不用重打 App 包。三个入口：聊（和主脑说话）/ 台（明堂 · Harness）/ 干（操控）。
struct ClusterWebScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ClusterWebView(onPokiLink: { dismiss() })
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("集群")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭") { dismiss() }
                    }
                }
        }
    }
}

struct ClusterWebView: UIViewRepresentable {
    var onPokiLink: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(onPokiLink: onPokiLink) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.navigationDelegate = context.coordinator
        // 2027-01-02：集群页要能语音输入（WkWebView 里 getUserMedia 需显式放行麦克风）
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        if let url = URL(string: "https://cafe.zhiyincafe.com/app/?t=kc7_VbcKSzEIIsP1itjTcw") {
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        /// 网页里点语音按钮时，iOS 会问「是否允许『振华分身』使用麦克风」——不实现就默认拒绝。
        @available(iOS 15.0, *)
        func webView(_ webView: WKWebView,
                     requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo,
                     type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.grant)
        }

        let onPokiLink: () -> Void
        init(onPokiLink: @escaping () -> Void) { self.onPokiLink = onPokiLink }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let scheme = navigationAction.request.url?.scheme?.lowercased(), scheme == "poki" {
                onPokiLink()
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
