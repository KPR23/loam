import SwiftUI
import UIKit

/// Shows a photo picked from the library and uploads it only when the person taps Save, like the
/// emoji and Memoji composer, so the profile screen behind it never shows a Save for a photo.
struct AvatarPhotoPreviewSheet: View {
    let jpeg: Data
    let onSave: (Data) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack {
                if let image = UIImage(data: jpeg) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 160, height: 160)
                        .clipShape(.circle)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HomeTheme.background.ignoresSafeArea())
            .navigationTitle("Profile picture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .tint(HomeTheme.text)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if isSaving { ProgressView() } else { Text("Save") }
                    }
                    .disabled(isSaving)
                }
            }
            .errorToast($error)
        }
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
        .presentationDetents([.medium])
    }

    private func save() {
        isSaving = true
        Task {
            do {
                try await onSave(jpeg)
                dismiss()
            } catch {
                self.error = UserFacingError.message(for: error)
            }
            isSaving = false
        }
    }
}
