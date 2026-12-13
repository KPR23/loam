import SwiftUI

/// Shown once after an update. Plain list of what changed, one tap to continue.
struct WhatsNewView: View {
    let release: WhatsNewRelease
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(spacing: 6) {
                    Text("What’s New in Loam")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("Version \(release.version)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 32)
                .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 24) {
                    ForEach(release.items) { item in
                        row(item)
                    }
                }

                if release.mentionsFixes {
                    Text("Plus fixes and polish.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            Button(action: onContinue) {
                Text("Continue")
            }
            .buttonStyle(LoamPrimaryButtonStyle())
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(HomeTheme.background)
        }
        .background(HomeTheme.background)
        .presentationDetents([.large])
    }

    private func row(_ item: WhatsNewItem) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: item.symbol)
                .font(.title)
                .foregroundStyle(Color.accentColor)
                .frame(width: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(HomeTheme.text)
                Text(item.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    if let release = WhatsNew.releases.last {
        WhatsNewView(release: release) {}
    }
}
