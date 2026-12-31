// Experimental covers buying a subscription for several people.
@_spi(Experimental) import RevenueCat
import SwiftUI

/// Opens Apple's invitation sheet for a group subscription this Apple Account bought.
@available(iOS 27.3, *)
struct GroupInviteButton: View {
    let product: StoreProduct
    @State private var invitationProduct: StoreProduct?

    var body: some View {
        Button { invitationProduct = product } label: {
            ListRow("Invite to your group", symbol: "person.badge.plus")
        }
        .multiSeatInvitationSheet(storeProduct: $invitationProduct) { result in
            guard case .failure = result else { return }
            LoamErrorCapture.capture("subscriptions.group_invite_failed")
            ToastCenter.shared.showError(String(localized: "Couldn't open invitations. Try again."))
        }
    }
}
