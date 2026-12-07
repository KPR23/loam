import PhotosUI
import SwiftUI
import VisionKit

/// "Scan receipt": the document camera, or a photo of a receipt from the library. Reads it on the
/// device and hands back what it found.
struct ReceiptScanMenu<MenuLabel: View>: View {
    let onScanned: (ParsedReceipt) -> Void
    let onFailure: (String) -> Void
    /// True from the moment a photo is picked until its items are handed back, so the form can
    /// hold off saving.
    @Binding var isReading: Bool
    /// The reading in progress, so that the form can cancel it when it is closed.
    @Binding var task: Task<Void, Never>?
    @ViewBuilder let label: () -> MenuLabel

    @State private var showsCamera = false
    @State private var showsLibrary = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        Menu {
            if VNDocumentCameraViewController.isSupported {
                Button { showsCamera = true } label: {
                    Label("Scan with camera", systemImage: "camera")
                }
            }
            Button { showsLibrary = true } label: {
                Label("Choose from photos", systemImage: "photo")
            }
        } label: {
            if isReading {
                ProgressView()
            } else {
                label()
            }
        }
        .disabled(isReading)
        .photosPicker(isPresented: $showsLibrary, selection: $photo, matching: .images)
        .fullScreenCover(isPresented: $showsCamera) {
            DocumentCameraView { images in
                showsCamera = false
                guard !images.isEmpty, !isReading else { return }
                isReading = true
                task = Task {
                    defer { isReading = false }
                    await read(images)
                }
            } onError: {
                showsCamera = false
                onFailure(String(localized: "Couldn't scan with the camera."))
            }
            .ignoresSafeArea()
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            guard !isReading else { return }
            isReading = true
            task = Task {
                defer { isReading = false }
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    onFailure(String(localized: "Couldn't open that photo."))
                    return
                }
                await read([image])
            }
        }
    }

    /// Pages are read in order and their items joined, for a receipt that took more than one shot.
    private func read(_ images: [UIImage]) async {
        var rows: [ReceiptRow] = []
        var unreadPages = 0
        for image in images {
            do {
                rows += ReceiptParser.layout(of: try await ReceiptTextRecognizer.lines(in: image))
            } catch {
                unreadPages += 1
            }
        }
        guard !Task.isCancelled else { return }
        let combined = ReceiptParser.parse(layout: rows, calendar: AppPreferences.calendar)
        guard !combined.isEmpty else {
            onFailure(unreadPages == images.count
                ? String(localized: "Couldn't read that receipt.")
                : String(localized: "No items found on that receipt. Try again with the whole receipt in view."))
            return
        }
        LoamFeedback.success()
        onScanned(combined)
        if unreadPages > 0 {
            onFailure(String(localized: "Part of the receipt couldn't be read. Check the items."))
        }
    }
}

/// VisionKit's document camera, which finds the edges and flattens the page.
private struct DocumentCameraView: UIViewControllerRepresentable {
    let onFinish: ([UIImage]) -> Void
    let onError: () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish, onError: onError) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: ([UIImage]) -> Void

        let onError: () -> Void

        init(onFinish: @escaping ([UIImage]) -> Void, onError: @escaping () -> Void) {
            self.onFinish = onFinish
            self.onError = onError
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            onFinish((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onFinish([]) }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { onError() }
    }
}
