import SwiftUI
import UIKit

/// Builds a profile picture without a photo: an emoji, or a Memoji sticker from the keyboard, on a
/// chosen background. The result is rendered to the same square JPEG a library photo becomes, so
/// storage, caching and what friends see stay unchanged.
struct AvatarComposerSheet: View {
    enum Kind: Hashable { case emoji, symbol, memoji }

    let onSave: (Data) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var kind: Kind = .emoji
    @State private var emoji = "😀"
    @State private var symbol = "leaf.fill"
    @State private var memoji: UIImage?
    @State private var background = AvatarRenderer.backgrounds[0]
    @State private var isSaving = false
    @State private var error: String?
    @FocusState private var emojiFocused: Bool

    /// Same order as `AvatarRenderer.backgrounds`, so VoiceOver can tell the swatches apart.
    private static let colorNames: [LocalizedStringKey] = [
        "Blue", "Indigo", "Purple", "Pink", "Red", "Orange",
        "Yellow", "Green", "Teal", "Cyan", "Brown", "Gray",
    ]

    private static let suggestions = [
        "😀", "😎", "🥳", "🤓", "😴", "🤠", "🦊", "🐱", "🐶", "🐼", "🦁", "🐸",
        "🌵", "🌻", "🍀", "🍕", "🍩", "☕️", "⚽️", "🎸", "🚀", "🌈", "🔥", "💎",
    ]

    private static let symbols = [
        "leaf.fill", "star.fill", "heart.fill", "bolt.fill", "flame.fill", "moon.fill",
        "sun.max.fill", "cloud.fill", "pawprint.fill", "tortoise.fill", "bird.fill", "fish.fill",
        "camera.fill", "music.note", "gamecontroller.fill", "bicycle", "airplane", "car.fill",
        "cup.and.saucer.fill", "fork.knife", "cart.fill", "gift.fill", "crown.fill", "globe.europe.africa.fill",
    ]

    private static let symbolLabels: [String: LocalizedStringKey] = [
        "leaf.fill": "Leaf",
        "star.fill": "Star",
        "heart.fill": "Heart",
        "bolt.fill": "Lightning bolt",
        "flame.fill": "Flame",
        "moon.fill": "Moon",
        "sun.max.fill": "Sun",
        "cloud.fill": "Cloud",
        "pawprint.fill": "Paw print",
        "tortoise.fill": "Tortoise",
        "bird.fill": "Bird",
        "fish.fill": "Fish",
        "camera.fill": "Camera",
        "music.note": "Music note",
        "gamecontroller.fill": "Game controller",
        "bicycle": "Bicycle",
        "airplane": "Airplane",
        "car.fill": "Car",
        "cup.and.saucer.fill": "Cup",
        "fork.knife": "Fork and knife",
        "cart.fill": "Shopping cart",
        "gift.fill": "Gift",
        "crown.fill": "Crown",
        "globe.europe.africa.fill": "Globe",
    ]

    private var canSave: Bool {
        switch kind {
        case .emoji: !emoji.isEmpty
        case .symbol: true
        case .memoji: memoji != nil
        }
    }

    private var supportsMemoji: Bool {
        if #available(iOS 18.0, *) { true } else { false }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    preview
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
                Section {
                    Picker("Type", selection: $kind) {
                        Text("Emoji").tag(Kind.emoji)
                        Text("Symbol").tag(Kind.symbol)
                        if supportsMemoji { Text("Memoji").tag(Kind.memoji) }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(Color.clear)
                switch kind {
                case .emoji: emojiSection
                case .symbol: symbolSection
                case .memoji: memojiSection
                }
                Section("Background") {
                    swatches
                }
                .listRowBackground(HomeTheme.surface)
            }
            .scrollContentBackground(.hidden)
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
                    .disabled(!canSave || isSaving)
                }
            }
            .errorToast($error)
        }
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
    }

    private var preview: some View {
        ZStack {
            AvatarRenderer.gradient(for: background)
            switch kind {
            case .emoji:
                Text(emoji).font(.system(size: 64))
            case .symbol:
                Image(systemName: symbol).font(.system(size: 52, weight: .semibold)).foregroundStyle(.white)
            case .memoji:
                if let memoji {
                    Image(uiImage: memoji).resizable().scaledToFit().padding(12)
                } else {
                    Image(systemName: "face.smiling").font(.system(size: 44)).foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .frame(width: 128, height: 128)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var emojiSection: some View {
        Section {
            TextField("Type an emoji", text: $emoji)
                .focused($emojiFocused)
                .multilineTextAlignment(.center)
                .font(.title2)
                .onChange(of: emoji) { _, value in
                    // Keep only the most recently typed emoji.
                    if let last = value.last(where: \.isEmoji) {
                        let single = String(last)
                        if single != value { emoji = single }
                    } else if !value.isEmpty {
                        emoji = ""
                    }
                }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                ForEach(Self.suggestions, id: \.self) { item in
                    Button {
                        emoji = item
                        emojiFocused = false
                    } label: {
                        Text(item).font(.title)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(HomeTheme.surface)
    }

    private var symbolSection: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                ForEach(Self.symbols, id: \.self) { name in
                    Button {
                        symbol = name
                    } label: {
                        Image(systemName: name).font(.title2)
                            .foregroundStyle(name == symbol ? Color.accentColor : .primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(name == symbol ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 10))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.symbolLabels[name] ?? "")
                    .accessibilityAddTraits(name == symbol ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(HomeTheme.surface)
    }

    @ViewBuilder
    private var memojiSection: some View {
        Section {
            if #available(iOS 18.0, *) {
                ZStack {
                    Label(memoji == nil ? "Add a Memoji" : "Choose a different Memoji", systemImage: "face.smiling")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .frame(maxWidth: .infinity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    // Sits on top, so a tap anywhere on the row opens the keyboard.
                    MemojiField(image: $memoji)
                }
                .frame(height: 48)
            }
        } footer: {
            Text("Tap the row, then choose a Memoji sticker from the emoji keyboard.")
        }
        .listRowBackground(HomeTheme.surface)
    }

    private var swatches: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
            ForEach(Array(AvatarRenderer.backgrounds.enumerated()), id: \.offset) { index, color in
                Button {
                    background = color
                } label: {
                    Circle()
                        .fill(AvatarRenderer.gradient(for: color))
                        .frame(width: 36, height: 36)
                        .overlay {
                            if color == background {
                                Circle().strokeBorder(.primary, lineWidth: 2).padding(-4)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.colorNames[index])
                .accessibilityAddTraits(color == background ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }

    private func save() {
        let data: Data?
        switch kind {
        case .emoji: data = AvatarRenderer.jpeg(emoji: emoji, background: background)
        case .symbol: data = AvatarRenderer.jpeg(symbol: symbol, background: background)
        case .memoji: data = memoji.flatMap { AvatarRenderer.jpeg(image: $0, background: background) }
        }
        guard let data else {
            error = String(localized: "Couldn’t create that picture. Try another one.")
            return
        }
        isSaving = true
        Task {
            do {
                try await onSave(data)
                dismiss()
            } catch {
                self.error = UserFacingError.message(for: error)
            }
            isSaving = false
        }
    }
}

private extension Character {
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (unicodeScalars.count > 1 && first.properties.isEmoji)
    }
}
