/// Copy cards (Figma CC1 to CC6): text an agent writes for the person to paste elsewhere shows in Chat as a card they
/// can edit and copy. Only the agent knows where such text starts and ends, so it marks it with a named fence.
public enum FaceDraft {
    /// The fence's words Chat draws as a card.
    public static let kinds = ["email", "message"]

    /// The words agents read, measured with `scripts/draft-eval`. Early in the server's instructions: Claude Code cuts
    /// them off at about 2,000 characters.
    public static let guide = "Whenever you write an email, or a message or post for the person to paste elsewhere (Slack, "
        + "WhatsApp, a tweet, LinkedIn), put its final text in a fence that opens with ```email or ```message, never a plain "
        + "fence: Coral shows it as a card they can edit and copy. Start an `email` with `To:` (if known) and `Subject:` lines, "
        + "then an empty line. Plain text without Markdown, one fence for each text or version, nothing else inside. Only for "
        + "words another person will read as a message: code, commands and commit messages keep their usual fence."
}
