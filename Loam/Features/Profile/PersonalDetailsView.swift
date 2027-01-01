import PhotosUI
import SwiftUI
import UIKit

struct PersonalDetailsView: View {
    @EnvironmentObject private var authSession: AuthSession
    @EnvironmentObject private var appLock: AppLock
    @State private var name = ""
    @State private var isSaving = false
    @State private var isDeletingAccount = false
    @State private var showsDeleteConfirmation = false
    @State private var showsDiscardConfirmation = false
    @State private var hasLoadedName = false
    @State private var error: String?
    @State private var deletionAuthorization = AppleDeletionAuthorization()
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var pendingPhoto: PendingAvatarPhoto?
    @State private var showsPhotoLibrary = false
    @State private var showsAvatarComposer = false
    @State private var photoError: String?
    @Environment(\.dismiss) private var dismiss

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !isSaving && !trimmedName.isEmpty && trimmedName != authSession.displayName
    }

    /// A new photo is saved or cancelled in its own sheet, so only the name can be left unsaved.
    private var hasUnsavedChanges: Bool {
        hasLoadedName && !isSaving && trimmedName != (authSession.displayName ?? "")
    }

    var body: some View {
        Form {
            photoHeader

            Section {
                FieldTileStack {
                    FloatingLabelField(title: "Name", text: $name)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { if canSave { save() } }
                        .fieldNote("Friends see it on shared expenses.")
                    ReadOnlyFieldTile(title: "E-mail", value: authSession.email ?? String(localized: "Not provided"))
                        .fieldNote(authSession.usesDemoMode
                            ? "You’re using a local demo account."
                            : "Comes from your Apple Account and may be a private relay address.")
                }
            }
            Section {
                Button(role: .destructive) {
                    showsDeleteConfirmation = true
                } label: {
                    ListRow("Delete account", symbol: "trash", destructive: true) {
                        if isDeletingAccount { ProgressView() }
                    }
                }
                // On the button, so the dialog points at it.
                .confirmationDialog("Delete your account?", isPresented: $showsDeleteConfirmation, titleVisibility: .visible) {
                    Button("Delete account", role: .destructive) {
                        isDeletingAccount = true
                        error = nil
                        Task {
                            do {
                                // Cancelling this system prompt exits without touching the account.
                                let credential = try await deletionAuthorization.request()
                                try await authSession.deleteAccount(credential: credential)
                                // Whoever signs up next on this device starts without the lock.
                                appLock.reset()
                            } catch {
                                self.error = UserFacingError.message(for: error)
                            }
                            isDeletingAccount = false
                        }
                    }
                } message: {
                    Text(authSession.usesDemoMode
                         ? "This permanently removes your on-device demo data. This can’t be undone."
                         : "Your sign-in, profile photo, private expenses and usage analytics will be removed. Shared expenses and balances remain for other participants under the name Deleted user. This can’t be undone.")
                }
            }
            .listRowCard()
        }
        .readableContentWidth()
        .scrollContentBackground(.hidden)
        .background(HomeTheme.background.ignoresSafeArea())
        .keepsFieldsClearOfKeyboardButton()
        .navigationTitle("Personal details")
        .navigationBarTitleDisplayMode(.inline)
        // A custom back button lets us ask before throwing away an unsaved name.
        // Hiding the system one also turns off swipe-back, which would skip the prompt.
        .navigationBarBackButtonHidden(hasUnsavedChanges)
        .disabled(isSaving || isDeletingAccount)
        .onAppear {
            name = authSession.displayName ?? ""
            hasLoadedName = true
        }
        .onChange(of: selectedPhoto) { _, photo in
            guard let photo else { return }
            isLoadingPhoto = true
            photoError = nil
            Task {
                defer { isLoadingPhoto = false; selectedPhoto = nil }
                do {
                    guard let data = try await photo.loadTransferable(type: Data.self),
                          let image = UIImage(data: data),
                          let jpeg = Self.avatarJPEG(from: image) else {
                        throw NSError(domain: "LoamAvatar", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "Couldn't read that photo. Try another one.")])
                    }
                    pendingPhoto = PendingAvatarPhoto(jpeg: jpeg)
                } catch { photoError = UserFacingError.message(for: error) }
            }
        }
        .photosPicker(isPresented: $showsPhotoLibrary, selection: $selectedPhoto, matching: .images)
        .sheet(isPresented: $showsAvatarComposer) {
            AvatarComposerSheet(onSave: uploadAvatar)
        }
        .sheet(item: $pendingPhoto) { photo in
            AvatarPhotoPreviewSheet(jpeg: photo.jpeg, onSave: uploadAvatar)
        }
        .errorToast($photoError)
        .errorToast($error)
        .toolbar {
            if hasUnsavedChanges {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Keyboard.dismiss()
                        showsDiscardConfirmation = true
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .tint(HomeTheme.text)
                    .accessibilityLabel("Back")
                    .confirmationDialog("You have unsaved changes", isPresented: $showsDiscardConfirmation, titleVisibility: .visible) {
                        if canSave {
                            Button("Save") { save() }
                        }
                        Button("Discard changes", role: .destructive) { dismiss() }
                    } message: {
                        Text("Your new name hasn’t been saved yet.")
                    }
                }
            }
            // Only while the name is being edited, so a saved photo never leaves a greyed-out Save behind.
            if hasUnsavedChanges || isSaving {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if isSaving { ProgressView() } else { Text("Save") }
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    private func uploadAvatar(_ data: Data) async throws {
        guard let userId = authSession.userId else {
            throw NSError(domain: "LoamAvatar", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Sign in to add a profile photo.")])
        }
        try await AvatarStore.shared.upload(data, for: userId)
    }

    private func save() {
        Keyboard.dismiss()
        isSaving = true
        error = nil
        Task {
            do {
                try await authSession.updateDisplayName(trimmedName)
                dismiss()
            } catch { self.error = UserFacingError.message(for: error) }
            isSaving = false
        }
    }
}

private extension PersonalDetailsView {
    /// A large, centred photo with an "Edit photo" link under it, as in Instagram, Beli and Gentler Streak.
    /// Photo and link form one button, so either one opens the picker.
    var photoHeader: some View {
        Section {
            Group {
                if authSession.usesDemoMode {
                    avatar
                } else {
                    Menu {
                        Button("Choose from library", systemImage: "photo.on.rectangle") {
                            if let sample = Self.samplePhoto { pendingPhoto = PendingAvatarPhoto(jpeg: sample) } else { showsPhotoLibrary = true }
                        }
                        Button("Emoji, symbol or Memoji", systemImage: "face.smiling") { showsAvatarComposer = true }
                    } label: {
                        VStack(spacing: 12) {
                            avatar
                            Text("Edit photo")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.tint)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingPhoto)
                    .accessibilityLabel("Edit photo")
                }
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
        }
    }

    var avatar: some View {
        AvatarView(userId: authSession.userId, size: 104, name: trimmedName.isEmpty ? authSession.displayName : trimmedName)
            .overlay {
                if isLoadingPhoto {
                    Circle()
                        .fill(.black.opacity(0.35))
                        .overlay { ProgressView().tint(.white) }
                }
            }
    }

    /// Screenshot runs can't drive the system photo picker, so `-avatarPhotoSample` skips it and opens
    /// the preview with this built-in picture instead.
    static var samplePhoto: Data? {
        guard LaunchEnvironment.isUITesting, ProcessInfo.processInfo.arguments.contains("-avatarPhotoSample") else { return nil }
        return AvatarRenderer.jpeg(symbol: "leaf.fill", background: AvatarRenderer.backgrounds[7])
    }

    static func avatarJPEG(from image: UIImage) -> Data? {
        let targetSize: CGFloat = 256
        let scale = targetSize / min(image.size.width, image.size.height)
        let scaled = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        // At the screen's scale a 3x phone would upload 768 pixels a side.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetSize, height: targetSize), format: format)
        let cropped = renderer.image { _ in
            image.draw(in: CGRect(x: (targetSize - scaled.width) / 2,
                                  y: (targetSize - scaled.height) / 2,
                                  width: scaled.width, height: scaled.height))
        }
        return cropped.jpegData(compressionQuality: 0.8)
    }
}

private struct PendingAvatarPhoto: Identifiable {
    let id = UUID()
    let jpeg: Data
}
