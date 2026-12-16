import UIKit

enum ShareSheetPresenter {
    @MainActor
    @discardableResult
    static func present(items: [Any], failureToast: Bool = true) -> Bool {
        let kind = itemKind(items)
        guard let presenter = TopViewController.find() else {
            DiagnosticsLog.shared.record("Share sheet for \(kind) could not open: no screen to show it on", category: .error)
            if failureToast {
                VuuroToast.shared.show(vuuroLocalized("The share sheet could not open. Try again."))
            }
            return false
        }
        show(items: items, kind: kind, on: presenter, attempt: 1)
        return true
    }

    @MainActor
    private static func show(items: [Any], kind: String, on presenter: UIViewController, attempt: Int) {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        let opened = OpenedFlag()
        DiagnosticsLog.shared.record("Share sheet for \(kind) asked on \(String(describing: type(of: presenter))), try \(attempt)", category: .info)
        presenter.present(controller, animated: true) {
            opened.value = true
            DiagnosticsLog.shared.record("Share sheet for \(kind) opened", category: .info)
        }
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 1_500_000_000)
            } catch {
                return
            }
            guard !opened.value, controller.presentingViewController == nil else { return }
            if attempt == 1, let retry = TopViewController.find() {
                DiagnosticsLog.shared.record("Share sheet for \(kind) did not appear, trying once more", category: .error)
                show(items: items, kind: kind, on: retry, attempt: 2)
                return
            }
            DiagnosticsLog.shared.record("Share sheet for \(kind) did not appear after \(attempt) tries", category: .error)
            VuuroToast.shared.show(vuuroLocalized("The share sheet could not open. Try again."))
        }
    }

    private static func itemKind(_ items: [Any]) -> String {
        let kinds = items.map { item -> String in
            if let url = item as? URL {
                return url.pathExtension.isEmpty ? "file" : url.pathExtension.lowercased()
            }
            return String(describing: type(of: item))
        }
        return kinds.isEmpty ? "nothing" : kinds.joined(separator: ", ")
    }

    private final class OpenedFlag {
        var value = false
    }
}
