import Foundation
import SwiftUI
import UIKit

/// The identity of a completed temporary export presented in a share sheet.
struct ExportShareItem: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
}

/// A system activity view controller sharing the encoded file URL, not an
/// in-memory image. Receiving apps therefore see the real JPEG/HEIC/TIFF type,
/// metadata, filename and extension. No Photos authorization is involved.
struct ExportShareSheet: UIViewControllerRepresentable {
    let fileURL: URL
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: [fileURL], applicationActivities: nil
        )
        controller.view.accessibilityIdentifier = "export.share.sheet"
        controller.completionWithItemsHandler = { _, _, _, _ in
            // UIKit can call this from an arbitrary queue. Clearing the item on
            // the main queue also dismisses SwiftUI's sheet presentation.
            DispatchQueue.main.async {
                onComplete()
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {
        uiViewController.view.accessibilityIdentifier = "export.share.sheet"
    }
}
