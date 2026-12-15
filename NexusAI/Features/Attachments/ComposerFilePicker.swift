import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ComposerFilePicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let didFinish: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(didFinish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Copy into the app's temporary area so we don't depend on a provider URL
        // remaining open after the picker is dismissed.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private var completion: ((URL?) -> Void)?
        init(_ completion: @escaping (URL?) -> Void) { self.completion = completion }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
        private func finish(_ url: URL?) {
            let handler = completion
            completion = nil
            handler?(url)
        }
    }
}
