import Foundation

/// Where a Dev or RC build came from, written into Info.plist by scripts/build-stamp.sh.
/// App Store builds carry no stamp, so `current` is nil there.
struct BuildStamp {
    let branch: String
    let commit: String
    let isDirty: Bool
    let worktree: String
    let date: Date?

    static let current: BuildStamp? = {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let commit = info["LoamBuildCommit"] as? String, !commit.isEmpty else { return nil }
        return BuildStamp(
            branch: info["LoamBuildBranch"] as? String ?? "unknown",
            commit: commit,
            isDirty: info["LoamBuildDirty"] as? Bool ?? false,
            worktree: info["LoamBuildWorktree"] as? String ?? "",
            date: (info["LoamBuildDate"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        )
    }()

    /// One line, e.g. "kz/month-over-month @ 4be57e1* · loam-2 · 4 Dec 2026, 17:42". The asterisk marks
    /// uncommitted changes. Branch and commit are identifiers, so the line isn't translated.
    var summary: String {
        var parts = ["\(branch) @ \(commit)\(isDirty ? "*" : "")"]
        if !worktree.isEmpty { parts.append(worktree) }
        if let date { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: " · ")
    }
}
