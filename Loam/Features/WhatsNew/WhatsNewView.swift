import SwiftUI

/// Shown once after an update. Plain list of what changed, one tap to continue.
struct WhatsNewView: View {
    let update: WhatsNewUpdate
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(spacing: 6) {
                    Text("What’s New in Loam")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .multilineTextAlignment(.center)
                    if update.releases.count == 1, let release = update.releases.first {
                        Text("Version \(release.version)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 32)
                .accessibilityAddTraits(.isHeader)

                ForEach(update.releases) { release in
                    VStack(alignment: .leading, spacing: 24) {
                        if update.releases.count > 1 {
                            Text("Version \(release.version)")
                                .font(.headline)
                                .foregroundStyle(HomeTheme.text)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(release.items) { item in
                            row(item)
                        }
                    }
                }

                if update.releases.contains(where: \.mentionsFixes) {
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
            .keepsToastsAbove()
        }
        .background(HomeTheme.background)
        .presentationDetents([.large])
    }

    private func row(_ item: WhatsNewItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.symbol)
                .font(.title)
                .foregroundStyle(Color.accentColor)
                .frame(width: 36)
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
    if let update = WhatsNewUpdate(releases: WhatsNew.releases.reversed()) {
        WhatsNewView(update: update) {}
    }
}
