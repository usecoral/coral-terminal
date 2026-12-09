import Foundation

/// A short, always-current status of one session: what it is for, what's done, what it's doing,
/// what's next and what the user asked for. Written by the brief model after each turn.
public struct Brief: Codable, Equatable, Hashable, Sendable {
    /// Short task name; nil → the UI falls back to the agent's task.
    public var title: String?
    /// The user renamed it; the model never overwrites it.
    public var titleLocked = false
    /// The last title the model produced, kept while the user's own name is locked in `title`.
    public var autoTitle: String?
    public var goal: String?
    /// Oldest first, at most 6.
    public var done: [String] = []
    public var now: String?
    /// At most 3.
    public var next: [String] = []
    /// At most 3 short quotes of the user's instructions.
    public var youSaid: [String] = []
    /// Unanswered questions (question text). Set by the app, never by the model.
    public var open: [String] = []
    /// The question the agent ended its turn on, waiting for the user's reply; nil when it isn't asking.
    /// Written by the model with each update.
    public var ask: String?
    /// Up to 3 short replies the user could send to `ask`, tapped as chips. Empty without `ask`.
    public var replies: [String] = []
    /// Thumbnails of images the user sent through Coral (paths relative to the Mac's thumbnail folder),
    /// newest last, at most 4. Set by the app, never by the model.
    public var images: [String] = []
    /// Last time the model (or the fallback) wrote it.
    public var updatedAt: Date?

    public init(title: String? = nil, titleLocked: Bool = false, autoTitle: String? = nil, goal: String? = nil, done: [String] = [],
                now: String? = nil, next: [String] = [], youSaid: [String] = [], open: [String] = [],
                ask: String? = nil, replies: [String] = [], images: [String] = [], updatedAt: Date? = nil) {
        self.title = title
        self.titleLocked = titleLocked
        self.autoTitle = autoTitle
        self.goal = goal
        self.done = done
        self.now = now
        self.next = next
        self.youSaid = youSaid
        self.open = open
        self.ask = ask
        self.replies = replies
        self.images = images
        self.updatedAt = updatedAt
    }

    /// Every key is optional, so `{}` and briefs written by older versions decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        titleLocked = try c.decodeIfPresent(Bool.self, forKey: .titleLocked) ?? false
        autoTitle = try c.decodeIfPresent(String.self, forKey: .autoTitle)
        goal = try c.decodeIfPresent(String.self, forKey: .goal)
        done = try c.decodeIfPresent([String].self, forKey: .done) ?? []
        now = try c.decodeIfPresent(String.self, forKey: .now)
        next = try c.decodeIfPresent([String].self, forKey: .next) ?? []
        youSaid = try c.decodeIfPresent([String].self, forKey: .youSaid) ?? []
        open = try c.decodeIfPresent([String].self, forKey: .open) ?? []
        ask = try c.decodeIfPresent(String.self, forKey: .ask)
        replies = try c.decodeIfPresent([String].self, forKey: .replies) ?? []
        images = try c.decodeIfPresent([String].self, forKey: .images) ?? []
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    /// No goal, done, now, next, youSaid, open or ask. A title alone doesn't count, nor do images (an image-only
    /// brief has nothing to hand back on resume).
    public var isEmpty: Bool {
        goal == nil && done.isEmpty && now == nil && next.isEmpty && youSaid.isEmpty && open.isEmpty && ask == nil
    }
}
