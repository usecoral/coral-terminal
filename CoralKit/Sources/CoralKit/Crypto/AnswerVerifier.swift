import Foundation

/// Checks an opened answer against the item it answers. Called on the Mac after `Sealing.open`.
/// This only checks shape. Mac-side policy (the Face ID requirement, destructive commands) is M4.
public enum AnswerVerifier {
    public static func verify(_ envelope: Envelope, pending: (UUID) -> QueueItem?) throws -> (Answer, QueueItem) {
        guard case .answer(let answer) = envelope.message else { throw CoralKitError.notAnAnswer }
        guard let item = pending(answer.itemID) else { throw CoralKitError.itemNotPending }
        guard fits(answer.choice, item.content, photos: !answer.images.isEmpty) else {
            throw CoralKitError.choiceDoesNotFit
        }
        return (answer, item)
    }

    /// `photos`: the answer carries photos, so a typed reply may be empty (a photo alone answers).
    static func fits(_ choice: Answer.Choice, _ content: QueueItem.Content, photos: Bool = false) -> Bool {
        switch (content, choice) {
        case (.permission, .allow), (.permission, .deny): true
        case (.permission(let p), .allowAlways): p.alwaysLabel != nil
        case (.questions, .deny): true
        case (.questions(let questions), .answers(let answers)):
            !answers.isEmpty
                && Set(answers.keys).isSubset(of: Set(questions.map(\.text)))
                && (photos || answers.values.allSatisfy { !$0.isEmpty })
        default: false
        }
    }
}
