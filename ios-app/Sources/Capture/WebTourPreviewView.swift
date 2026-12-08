import SwiftUI
import WebKit

enum WebTourPreview {
    static let failureText = "The tour could not be opened. Check the connection and try again."
    static let crashText = "The tour stopped, probably because the phone ran low on memory. Try again, or open it in Safari."
    static let hintText = "Scroll the page for the plan, photos and 3D. Turn the phone sideways for a wider view."
    static let buildingText = "The 3D model is still being prepared. The plan and photos are ready. Open the preview again when the 3D is done."
    static let builtText = "The 3D model is ready."
    static let slowText = "Still loading. The 3D can take a while on a slow connection."
    static let loadingText = "Loading the tour"
    static let requestTimeout: TimeInterval = 30
    static let slowAfterNanoseconds: UInt64 = 15_000_000_000
    static let hintSeenKey = "webTourPreviewHintSeen"
    static let hintShowCount = 3
    static let hintSeconds: UInt64 = 7

    static func allowsInApp(_ target: URL, tour: URL) -> Bool {
        guard let scheme = target.scheme?.lowercased() else { return false }
        if scheme == "about" || scheme == "blob" || scheme == "data" { return true }
        guard scheme == "http" || scheme == "https" else { return false }
        return target.host?.lowercased() == tour.host?.lowercased() && target.port == tour.port
    }

    static func request(for url: URL) -> URLRequest {
        URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: requestTimeout)
    }

    static func shouldShowHint(seenCount: Int) -> Bool {
        seenCount < hintShowCount
    }
}

struct WebTourPreviewView: View {
    let url: URL
    let onClose: () -> Void

    @ObservedObject private var publisher = WebTourAutoPublisher.shared
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage(WebTourPreview.hintSeenKey) private var hintSeen = 0
    @State private var loading = true
    @State private var slow = false
    @State private var failure: String?
    @State private var reloadToken = 0
    @State private var hintVisible = false
    @State private var sawBuilding = false

    private var building: Bool {
        publisher.status?.isWorking == true
    }

    var body: some View {
        ZStack(alignment: .top) {
            VuuroColor.bgApp.ignoresSafeArea()
            VStack(spacing: 0) {
                if verticalSizeClass != .compact {
                    chrome
                }
                content
            }
            if verticalSizeClass == .compact {
                compactButtons
            }
        }
        .rotationUnlocked()
        .task(id: reloadToken) {
            slow = false
            do {
                try await Task.sleep(nanoseconds: WebTourPreview.slowAfterNanoseconds)
            } catch {
                return
            }
            if loading && failure == nil {
                slow = true
            }
        }
        .task {
            guard WebTourPreview.shouldShowHint(seenCount: hintSeen) else { return }
            hintSeen += 1
            hintVisible = true
            do {
                try await Task.sleep(nanoseconds: WebTourPreview.hintSeconds * 1_000_000_000)
            } catch {
                return
            }
            hintVisible = false
        }
        .onChange(of: building) { _, isBuilding in
            if isBuilding { sawBuilding = true }
        }
        .onAppear {
            if building { sawBuilding = true }
        }
    }

    private var chrome: some View {
        VuuroNavBar(
            title: "Tour preview",
            leading: {
                VuuroNavButton("Done", icon: "xmark", action: onClose)
                    .accessibilityIdentifier("webTourPreview.done")
            },
            trailing: {
                VuuroNavButton("Safari", icon: "safari") {
                    UIApplication.shared.open(url)
                }
                .accessibilityIdentifier("webTourPreview.safari")
            }
        )
    }

    private var compactButtons: some View {
        HStack {
            floatingButton("xmark", label: "Done", id: "webTourPreview.done", action: onClose)
            Spacer()
            floatingButton("safari", label: "Safari", id: "webTourPreview.safari") {
                UIApplication.shared.open(url)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func floatingButton(_ icon: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .padding(10)
                .background(VuuroColor.overlayInk, in: Circle())
                .foregroundStyle(.white)
        }
        .accessibilityLabel(vuuroLocalized(label))
        .accessibilityIdentifier(id)
    }

    private var content: some View {
        ZStack {
            WebTourWebView(url: url, reloadToken: reloadToken, loading: $loading, failure: $failure)
                .opacity(failure == nil ? 1 : 0)
            if loading && failure == nil {
                loadingView
            }
            if let failure {
                failureView(failure)
            }
        }
        .overlay(alignment: .bottom) {
            notes
        }
    }

    private var loadingView: some View {
        VStack(spacing: 10) {
            ProgressView()
                .accessibilityIdentifier("webTourPreview.loading")
            Text(vuuroLocalized(WebTourPreview.loadingText))
                .font(.system(size: 14))
                .foregroundStyle(VuuroColor.textSecondary)
            if slow {
                Text(vuuroLocalized(WebTourPreview.slowText))
                    .font(.system(size: 13))
                    .foregroundStyle(VuuroColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("webTourPreview.slow")
                Button("Try again") { retry() }
                    .accessibilityIdentifier("webTourPreview.slowRetry")
                    .buttonStyle(.vuuroOutline)
            }
        }
        .padding(.horizontal, 32)
    }

    private func failureView(_ text: String) -> some View {
        VStack(spacing: 12) {
            Text(vuuroLocalized(text))
                .font(.system(size: 15))
                .foregroundStyle(VuuroColor.textSecondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("webTourPreview.failure")
            Button("Try again") { retry() }
                .accessibilityIdentifier("webTourPreview.retry")
                .buttonStyle(.vuuroOutline)
        }
        .padding(.horizontal, 32)
    }

    @ViewBuilder
    private var notes: some View {
        VStack(spacing: 8) {
            if building {
                note(WebTourPreview.buildingText, id: "webTourPreview.building")
            } else if sawBuilding {
                HStack(spacing: 10) {
                    Text(vuuroLocalized(WebTourPreview.builtText))
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                    Button("Reload") {
                        sawBuilding = false
                        retry()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VuuroColor.lime)
                    .accessibilityIdentifier("webTourPreview.reload")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(VuuroColor.overlayInk, in: Capsule())
                .accessibilityIdentifier("webTourPreview.built")
            }
            if hintVisible && failure == nil {
                note(WebTourPreview.hintText, id: "webTourPreview.hint")
                    .onTapGesture { hintVisible = false }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private func note(_ text: String, id: String) -> some View {
        Text(vuuroLocalized(text))
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(VuuroColor.overlayInk, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier(id)
    }

    private func retry() {
        failure = nil
        loading = true
        reloadToken += 1
    }
}

private struct WebTourWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    @Binding var loading: Bool
    @Binding var failure: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, loading: $loading, failure: $failure)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.loadedToken = reloadToken
        view.load(WebTourPreview.request(for: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.loadedToken != reloadToken else { return }
        context.coordinator.loadedToken = reloadToken
        view.load(WebTourPreview.request(for: url))
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let url: URL
        var loadedToken = 0
        private let loading: Binding<Bool>
        private let failure: Binding<String?>

        init(url: URL, loading: Binding<Bool>, failure: Binding<String?>) {
            self.url = url
            self.loading = loading
            self.failure = failure
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            if WebTourPreview.allowsInApp(target, tour: url) {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            if navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(target)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loading.wrappedValue = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            DiagnosticsLog.shared.record("The tour preview stopped: the web content process ended, probably for memory", category: .error)
            loading.wrappedValue = false
            failure.wrappedValue = WebTourPreview.crashText
        }

        private func report(_ error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            DiagnosticsLog.shared.record("The tour preview could not load: \(error.localizedDescription)", category: .error)
            loading.wrappedValue = false
            failure.wrappedValue = WebTourPreview.failureText
        }
    }
}
