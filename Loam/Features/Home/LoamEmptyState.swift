import SwiftUI

/// A list's empty state: says what belongs here, how it gets there, and offers the first step.
struct LoamEmptyState<Action: View>: View {
    let title: String
    let message: String
    private let art: Art
    private let action: Action

    private enum Art {
        case symbol(String)
        case illustration(ImageResource)
    }

    /// The usual empty state, led by one of the drawings in the asset catalog.
    init(title: String, message: String, illustration: ImageResource, @ViewBuilder action: () -> Action) {
        self.title = title
        self.message = message
        art = .illustration(illustration)
        self.action = action()
    }

    /// For states that are not about an empty list, such as a failed load.
    init(title: String, message: String, systemImage: String, @ViewBuilder action: () -> Action) {
        self.title = title
        self.message = message
        art = .symbol(systemImage)
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 14) {
            switch art {
            case .symbol(let systemImage):
                CategoryIconTile(systemImage: systemImage, size: 64)
            case .illustration(let image):
                Image(image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 110)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(HomeTheme.text)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(HomeTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            action
                .labelStyle(.prominentButton)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(HomeTheme.accentFill)
                .controlSize(.large)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 8)
    }
}

extension LoamEmptyState where Action == EmptyView {
    init(title: String, message: String, illustration: ImageResource) {
        self.init(title: title, message: message, illustration: illustration) { EmptyView() }
    }
}

extension View {
    /// An empty state sits on the screen itself, not on a card. Goes on its row or `Section`.
    func emptyStateRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    /// Centres an empty state in the space its list has left, so it goes on the state itself.
    /// `listHeight` comes from `readsHeight` on the list; `above` is the height of whatever sits over the state.
    func centeredEmptyState(listHeight: CGFloat, above: CGFloat = 0) -> some View {
        // The list's own margin and the row's insets; without them the list would scroll by that much.
        let listMargins: CGFloat = 56
        return frame(minHeight: max(listHeight - above - listMargins, 0))
    }

    /// The height a list shows between the bars, taken from its scroll view so a searchable list
    /// measures like any other. iOS 17 has only the list's frame.
    @ViewBuilder
    func readsVisibleHeight(_ height: Binding<CGFloat>) -> some View {
        if #available(iOS 18, *) {
            onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
            } action: { _, visible in height.wrappedValue = visible }
        } else {
            readsHeight(height)
        }
    }

    func readsHeight(_ height: Binding<CGFloat>) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height.wrappedValue = $0 }
    }
}
