import QuickLook
import SwiftUI

struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    var onDismiss: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, onDismiss: onDismiss)
    }

    static func fileProblem(at url: URL) -> String? {
        let path = url.path
        guard FileManager.default.fileExists(atPath: path) else { return "the file is missing" }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            return size > 0 ? nil : "the file is empty"
        } catch {
            return "the file could not be read (\(error.localizedDescription))"
        }
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let root: UIViewController
        if let problem = Self.fileProblem(at: url) {
            DiagnosticsLog.shared.record("Preview of \(url.lastPathComponent) not shown: \(problem)", category: .error)
            root = UIHostingController(rootView: QuickLookMissingView())
        } else {
            DiagnosticsLog.shared.record("Preview of \(url.lastPathComponent) opened", category: .info)
            let controller = QLPreviewController()
            controller.dataSource = context.coordinator
            root = controller
        }

        let navController = UINavigationController(rootViewController: root)
        context.coordinator.navigationController = navController

        root.navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: context.coordinator,
            action: #selector(Coordinator.dismiss)
        )

        return navController
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        context.coordinator.url = url
        context.coordinator.onDismiss = onDismiss
        (uiViewController.viewControllers.first as? QLPreviewController)?.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        var onDismiss: () -> Void
        weak var navigationController: UINavigationController?

        init(url: URL, onDismiss: @escaping () -> Void) {
            self.url = url
            self.onDismiss = onDismiss
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as QLPreviewItem
        }

        @objc func dismiss() {
            onDismiss()
        }
    }
}

private struct QuickLookMissingView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(VuuroColor.textSecondary)
            Text("This file could not be opened.")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(VuuroColor.textPrimary)
            Text("Tap Done and try again. If it keeps happening, send the Activity log.")
                .font(.system(size: 13))
                .foregroundStyle(VuuroColor.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VuuroColor.bgApp)
    }
}
