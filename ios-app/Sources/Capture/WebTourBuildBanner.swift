import SwiftUI

struct WebTourBuildBannerHost: ViewModifier {
    @ObservedObject private var publisher = WebTourAutoPublisher.shared

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let status = publisher.status, !(status.isWorking && publisher.workingHidden) {
                    banner(status)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .task(id: publisher.status) {
                guard case .sent = publisher.status?.phase else { return }
                do {
                    try await Task.sleep(nanoseconds: 8_000_000_000)
                } catch {
                    return
                }
                publisher.dismiss()
            }
    }

    @ViewBuilder
    private func banner(_ status: WebTourAutoPublisher.Status) -> some View {
        switch status.phase {
        case .working(let text):
            VuuroOfflineBanner(message: text, retryLabel: "Hide", onRetry: { publisher.dismiss() })
                .accessibilityIdentifier("webTourBuild.working")
        case .sent(let text):
            VuuroOfflineBanner(message: text, retryLabel: "Hide", onRetry: { publisher.dismiss() })
                .accessibilityIdentifier("webTourBuild.sent")
        case .kept(let text):
            VuuroOfflineBanner(message: text, retryLabel: "Hide", onRetry: { publisher.dismiss() })
                .accessibilityIdentifier("webTourBuild.kept")
        case .failed(let text):
            HStack(spacing: 8) {
                VuuroOfflineBanner(message: text, retryLabel: "Retry", onRetry: { publisher.retry() })
                Button {
                    publisher.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .padding(10)
                        .background(VuuroColor.overlayInk, in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Hide")
                .accessibilityIdentifier("webTourBuild.hide")
            }
            .accessibilityIdentifier("webTourBuild.failed")
        }
    }
}

extension View {
    func webTourBuildBannerHost() -> some View {
        modifier(WebTourBuildBannerHost())
    }
}
