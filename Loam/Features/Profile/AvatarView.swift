import SwiftUI

struct AvatarView: View {
    let userId: UUID?
    let size: CGFloat
    /// Without a photo, shows this name's initials on a tint picked from the user ID.
    var name: String? = nil

    @ObservedObject private var avatars = AvatarStore.shared

    var body: some View {
        Group {
            if let userId, let image = avatars.image(for: userId) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                AvatarInitials(userId: userId, size: size, name: name)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: userId) {
            if let userId { await avatars.load(userId) }
        }
    }
}
