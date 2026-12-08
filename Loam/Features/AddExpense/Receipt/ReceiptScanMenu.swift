import PhotosUI
import SwiftUI
import VisionKit

/// "Scan receipt": the document camera, or a photo of a receipt from the library. Reads it on the
/// device, also asks the server's model when the member agreed to that, and hands back the better
/// reading.
struct ReceiptScanMenu<MenuLabel: View>: View {
    let onScanned: (ParsedReceipt) -> Void
    let onFailure: (String) -> Void
    /// True from the moment a photo is picked until its items are handed back, so the form can
    /// hold off saving.
    @Binding var isReading: Bool
    /// The reading in progress, so that the form can cancel it when it is closed.
    @Binding var task: Task<Void, Never>?
    var startsScanning: Binding<Bool> = .constant(false)
    @ViewBuilder let label: () -> MenuLabel

    private enum Source { case camera, library }

    @EnvironmentObject private var authSession: AuthSession
    /// What to open once the member has said whether a model may read the photo.
    @State private var sourceAwaitingChoice: Source?
    @State private var asksAboutAI = false
    @State private var showsCamera = false
    @State private var showsLibrary = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        Menu {
            if canScanWithCamera {
                Button { open(.camera) } label: {
                    Label("Scan with camera", systemImage: "camera")
                }
            }
            Button { open(.library) } label: {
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
        .task {
            guard startsScanning.wrappedValue else { return }
            // Let the expense sheet finish presenting before opening the camera or photo picker.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, startsScanning.wrappedValue else { return }
            open(canScanWithCamera ? .camera : .library)
        }
        .alert("Read receipts with AI?", isPresented: $asksAboutAI) {
            Button("Use AI") { choose(allowsAI: true) }
            Button("Keep on device") { choose(allowsAI: false) }
        } message: {
            Text("The photo of the receipt is sent securely to Loam's server and read by Google's Gemini model. Loam doesn't keep it; Google may keep it for a limited time to detect abuse. You can change this in Settings.")
        }
        .photosPicker(isPresented: $showsLibrary, selection: $photo, matching: .images)
        .fullScreenCover(isPresented: $showsCamera) {
            DocumentCameraView { images in
                showsCamera = false
                guard !images.isEmpty, !isReading else { return }
                isReading = true
                let account = remoteUserId
                task = Task {
                    defer { isReading = false }
                    await read(images, account: account)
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
            let account = remoteUserId
            task = Task {
                defer { isReading = false }
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    onFailure(String(localized: "Couldn't open that photo."))
                    return
                }
                await read([image], account: account)
            }
        }
    }

    private var canScanWithCamera: Bool {
        #if targetEnvironment(simulator)
        // VisionKit can report support on simulators where the shutter is disabled.
        false
        #else
        VNDocumentCameraViewController.isSupported
        #endif
    }

    /// The account that can use the server's model, or nil when only the device can read.
    private var remoteUserId: UUID? {
        guard SupabaseClientProvider.shared != nil, !authSession.usesDemoMode else { return nil }
        return authSession.userId
    }

    /// Asks once, before the first photo could leave the phone.
    private func open(_ source: Source) {
        startsScanning.wrappedValue = false
        if let userId = remoteUserId, AppPreferences.receiptAIChoice(for: userId) == nil {
            sourceAwaitingChoice = source
            asksAboutAI = true
            return
        }
        switch source {
        case .camera: showsCamera = true
        case .library: showsLibrary = true
        }
    }

    private func choose(allowsAI: Bool) {
        guard let userId = remoteUserId, let source = sourceAwaitingChoice else { return }
        AppPreferences.setReceiptAIChoice(allowsAI, for: userId)
        sourceAwaitingChoice = nil
        open(source)
    }

    /// Pages are read in order and their items joined, for a receipt that took more than one shot.
    private func read(_ images: [UIImage], account: UUID?) async {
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
        var combined = ReceiptParser.parse(layout: rows, calendar: AppPreferences.calendar)
        var limitReached = false
        var setAside: String?
        // The photo only leaves the phone for the account that scanned it and agreed to that.
        if let account, account == remoteUserId {
            if AppPreferences.receiptAIChoice(for: account) == true {
                switch await ReceiptRemoteReader.read(images) {
                case .read(let remote):
                    setAside = ReceiptRemoteReader.rejection(local: combined, remote: remote)
                    combined = ReceiptRemoteReader.preferred(local: combined, remote: remote)
                case .limitReached:
                    limitReached = true
                    setAside = "AI failed: daily limit"
                case .unavailable(let reason):
                    setAside = "AI failed: \(reason)"
                }
                guard !Task.isCancelled else { return }
            } else {
                setAside = "AI declined"
            }
        } else {
            setAside = account == nil ? "not signed in" : "account changed"
        }
        combined.readBy = setAside.map { "Scan: on-device (\($0))" } ?? "Scan: Gemini"
        guard !combined.isEmpty else {
            onFailure(unreadPages == images.count
                ? String(localized: "Couldn't read that receipt.")
                : String(localized: "No items found on that receipt. Try again with the whole receipt in view."))
            return
        }
        LoamFeedback.success()
        onScanned(combined)
        if unreadPages > 0, setAside != nil {
            onFailure(String(localized: "Part of the receipt couldn't be read. Check the items."))
        } else if limitReached {
            onFailure(String(localized: "You've used all of today's AI scans, so this receipt was read on your phone."))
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
