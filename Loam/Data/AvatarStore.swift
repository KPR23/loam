import Supabase
import UIKit

/// Avatars are cached in memory and on disk, keyed by the storage path. Every upload gets a new
/// path, so a cached file is never stale: opening Profile shows the photo at once, and only a
/// changed path downloads again.
@MainActor
final class AvatarStore: ObservableObject {
    static let shared = AvatarStore()
    private static let pathsKey = "loam.avatarPaths"
    private static let recheckInterval: TimeInterval = 60

    /// Bumped when a photo changes, so views showing it redraw. Reading from disk does not bump it,
    /// because views do that while drawing.
    @Published private(set) var revision = 0
    private var images: [UUID: UIImage] = [:]
    private var paths: [UUID: String]
    private var checkedAt: [UUID: Date] = [:]
    /// Bumped whenever a photo is stored or dropped, so a slower download can tell it is outdated.
    private var generations: [UUID: Int] = [:]

    private init() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.pathsKey) as? [String: String] ?? [:]
        paths = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in
            UUID(uuidString: key).map { ($0, value) }
        })
    }

    /// The cached photo, read from disk the first time it is needed.
    func image(for userId: UUID) -> UIImage? {
        if let image = images[userId] { return image }
        guard let path = paths[userId], let data = try? Data(contentsOf: Self.fileURL(for: path)),
              let image = UIImage(data: data)
        else { return nil }
        images[userId] = image
        return image
    }

    func load(_ userId: UUID) async {
        if let checkedAt = checkedAt[userId], Date().timeIntervalSince(checkedAt) < Self.recheckInterval { return }
        guard !AppServices.shared.authSession.isTryingDemo, let client = SupabaseClientProvider.shared else { return }
        struct Row: Decodable {
            let avatarPath: String?
            enum CodingKeys: String, CodingKey { case avatarPath = "avatar_path" }
        }
        let generation = generations[userId, default: 0]
        do {
            let row: Row = try await client.from("profile")
                .select("avatar_path")
                .eq("id", value: userId)
                .single()
                .execute().value
            guard generations[userId, default: 0] == generation else { return }
            guard let path = row.avatarPath else {
                checkedAt[userId] = Date()
                forget(userId)
                return
            }
            if path == paths[userId], image(for: userId) != nil {
                checkedAt[userId] = Date()
                return
            }
            let data = try await client.storage.from("avatars").download(path: path)
            guard let image = UIImage(data: data), generations[userId, default: 0] == generation else { return }
            checkedAt[userId] = Date()
            store(image, data: data, path: path, for: userId)
        } catch {
            // A failed request can be retried when the view appears again; the cached photo stays.
        }
    }

    func upload(_ imageData: Data, for userId: UUID) async throws {
        guard let client = SupabaseClientProvider.shared else {
            throw NSError(domain: "LoamAvatar", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Sign in to add a profile photo.")])
        }
        let path = "\(userId.uuidString.lowercased())/\(UUID().uuidString.lowercased()).jpg"
        let storage = client.storage.from("avatars")
        try await LoamErrorCapture.withCapture("profile.avatar_upload_failed") {
            try await storage.upload(path, data: imageData, options: FileOptions(contentType: "image/jpeg"))
        }
        struct Change: Codable { let avatar_path: String? }
        do {
            let _: Change = try await client.from("profile")
                .update(Change(avatar_path: path))
                .eq("id", value: userId)
                .select("avatar_path")
                .single()
                .execute().value
        } catch {
            // The server may have saved the path and only the reply got lost, so ask before deleting the photo.
            let saved = try? await client.from("profile")
                .select("avatar_path")
                .eq("id", value: userId)
                .single()
                .execute().value as Change
            if saved?.avatar_path != path {
                LoamErrorCapture.capture("profile.avatar_metadata_save_failed")
                // Without an answer the file stays: an unused one costs less than a missing photo.
                if saved != nil { _ = try? await storage.remove(paths: [path]) }
                throw error
            }
        }
        let previousPath = paths[userId]
        if let image = UIImage(data: imageData) {
            store(image, data: imageData, path: path, for: userId)
        }
        checkedAt[userId] = Date()
        if let previousPath, previousPath != path {
            _ = try? await storage.remove(paths: [previousPath])
        }
    }

    private func store(_ image: UIImage, data: Data, path: String, for userId: UUID) {
        let previousPath = paths[userId]
        images[userId] = image
        paths[userId] = path
        generations[userId, default: 0] += 1
        revision += 1
        persistPaths()
        let url = Self.fileURL(for: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        if let previousPath, previousPath != path {
            try? FileManager.default.removeItem(at: Self.fileURL(for: previousPath))
        }
    }

    private func forget(_ userId: UUID) {
        images.removeValue(forKey: userId)
        generations[userId, default: 0] += 1
        revision += 1
        guard let path = paths.removeValue(forKey: userId) else { return }
        persistPaths()
        try? FileManager.default.removeItem(at: Self.fileURL(for: path))
    }

    private func persistPaths() {
        UserDefaults.standard.set(
            Dictionary(uniqueKeysWithValues: paths.map { ($0.key.uuidString, $0.value) }),
            forKey: Self.pathsKey
        )
    }

    /// Caches may be purged by the system, which just means a photo downloads again.
    private static func fileURL(for path: String) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("avatars", isDirectory: true)
            .appendingPathComponent(path.replacingOccurrences(of: "/", with: "_"))
    }
}
