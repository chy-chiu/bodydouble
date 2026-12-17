import Foundation

/// What an app or site is used for. Each group has one fixed colour on the dashboard, so the same
/// kind of thing is always the same colour.
public enum UseCase: String, Codable, CaseIterable, Sendable {
    case coding
    case writing
    case research
    case communication
    case entertainment
    case admin
    case other

    public var label: String {
        switch self {
        case .coding: "Coding"
        case .writing: "Writing & notes"
        case .research: "Reading & research"
        case .communication: "Messages & meetings"
        case .entertainment: "Social & entertainment"
        case .admin: "Admin & system"
        case .other: "Other"
        }
    }

    /// Known apps and sites, matched as a substring of the lowercased app name or domain.
    /// Anything else is left for the model to sort (see UseCaseClassifier in the app).
    static let builtIn: [(UseCase, [String])] = [
        (.coding, ["xcode", "terminal", "iterm", "visual studio code", "code", "cursor", "github", "gitlab", "stackoverflow",
                   "jetbrains", "pycharm", "intellij", "warp", "ghostty", "claude", "localhost", "vercel", "jupyter"]),
        (.writing, ["notion", "obsidian", "docs.google", "microsoft word", "pages", "overleaf", "bear", "notes", "textedit", "craft", "ulysses"]),
        (.research, ["arxiv", "scholar.google", "zotero", "preview", "pdf", "wikipedia", "semanticscholar", "pubmed", "researchgate",
                     "readwise", "chatgpt", "perplexity", "medium.com", "substack"]),
        (.communication, ["slack", "mail", "messages", "wechat", "whatsapp", "telegram", "discord", "zoom", "teams", "facetime",
                          "meet.google", "calendar", "outlook", "signal", "linkedin"]),
        (.entertainment, ["reddit", "x.com", "twitter", "youtube", "netflix", "twitch", "instagram", "facebook", "tiktok",
                          "news.ycombinator", "spotify", "music", "steam", "bilibili", "9gag", "imgur"]),
        (.admin, ["finder", "system settings", "system preferences", "activity monitor", "app store", "1password", "bodydouble",
                  "loginwindow", "installer", "archive utility"])
    ]

    /// The built-in group for an app name or domain, or nil when it isn't known.
    public static func builtIn(for context: String) -> UseCase? {
        let name = context.lowercased()
        // Exact names first, so "code" doesn't claim "xcode-like" names it shouldn't.
        for (useCase, keys) in builtIn where keys.contains(name) { return useCase }
        for (useCase, keys) in builtIn where keys.contains(where: { $0.count >= 4 && name.contains($0) }) { return useCase }
        return nil
    }
}
