import SwiftUI
import UIKit

/// A system menu opened from code, for a control that can't hold a `Menu` itself. The menu grows out of
/// this view's frame whenever `requests` changes.
@available(iOS 17.4, *)
struct SystemMenuAnchor: UIViewRepresentable {
    struct Item {
        let title: String
        let systemImage: String
        let action: () -> Void
    }

    let items: [Item]
    let requests: Int

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        // Opening upwards would otherwise list the first item last.
        button.preferredMenuElementOrder = .fixed
        // VoiceOver reaches the menu through the control that asks for it.
        button.isAccessibilityElement = false
        context.coordinator.requests = requests
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.menu = UIMenu(children: items.map { item in
            UIAction(title: item.title, image: UIImage(systemName: item.systemImage)) { _ in item.action() }
        })
        guard requests != context.coordinator.requests else { return }
        context.coordinator.requests = requests
        // Presenting during a view update is ignored.
        DispatchQueue.main.async { button.performPrimaryAction() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var requests = 0
    }
}
