/// How Coral starts the text it passes to an agent. `ConversationReader` cuts these off a prompt; the app's
/// senders (`ClaudeInbox`, `NoteBox`, `Watchdog`) write the same strings, so they live here once.
public enum PromptLeads {
    /// A phone's message through the Claude Code inbox (`ClaudeInbox.lead`).
    public static let inbox = "The user sent you this message through Coral:"
    /// A note passed on while the agent works (`NoteBox.lead`).
    public static let note = "The user sent you this message through Coral while you were working:"
    /// A note that goes with the user's next prompt (`NoteBox.promptLead`).
    public static let notePrompt = "The user also sent you this through Coral, with the message below:"
    /// The Watchdog's nudge (`Watchdog.lead`).
    public static let watchdog = "Coral, checking your asks:"
}
