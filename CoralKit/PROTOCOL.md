# Coral wire protocol, version 1

This is what a non-Swift client needs to talk to a Coral Mac. The Swift reference is `CoralKit`.

## JSON

- UTF-8 JSON. Senders sort keys and do not escape `/`. Receivers must not depend on key order.
- Dates are integer milliseconds since 1970-01-01 UTC, for example `1700000000123`. Receivers also accept floating-point numbers.
- Bytes are standard base64 with padding (`+/=`).
- UUIDs are uppercase strings, `"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"`. Accept any case.
- Receivers ignore unknown keys. Every field except ids may be missing; use the default (empty string, empty array, `false`, `0`, null, or epoch 0 for dates).
- Fields with a null value are omitted.

### Tagged enums

An object with a `"kind"` string plus that case's fields at the same level:

```json
{"kind": "deny", "message": "Not on main"}
```

An unknown `kind` decodes to "unsupported" where noted; the client shows it as something it can't handle. `Answer.choice` has no unsupported case: an unknown kind is an error.

### Plain enums

Strings. An unknown value falls back as shown.

| Enum | Values | Unknown |
|---|---|---|
| AgentKind | `claudeCode`, `codex`, `copilot`, `openCode` | `unknown` |
| AgentState | `needsYou`, `working`, `done`, `idle` | `idle` |
| StuckAlert.kind | `noProgress`, `repeatedError`, `spendRate`, `overBudget` | `unknown` |
| PhonePolicy | `answer`, `faceID`, `macOnly` | `macOnly` |
| BatonPhase.state | `pending`, `active`, `done`, `failed` | `pending` |
| AgentHandoff.stage | `asking`, `writing`, `ready`, `starting`, `failed` | `unknown` |

## Models

Required keys are marked `*`. `?` means optional.

```
Brief          { title?, titleLocked, autoTitle?, goal?, done[], now?, next[], youSaid[], open[], images[], updatedAt? }
FileChange     { path, added?, removed? }
TurnResult     { summary?, duration? (seconds), files: [FileChange], costUSD?, finishedAt? }
StuckAlert     { kind, since, errorText?, repeatCount?, costPerMinuteUSD?, spentUSD?, budgetUSD? }
AgentSummary   { id* (session id), kind, task, folder, state, startedAt, lastActivityAt, waitingSince?,
                 brief?: Brief, lastTurn?: TurnResult, stuck?: StuckAlert,
                 runsWithoutAsking, server?, serverOffline?, handoff?: AgentHandoff, handedOffFrom?: HandedOffFrom }   runsWithoutAsking: true when the session runs tools without asking (Claude Code
                 bypassPermissions; Codex bypassPermissions or dontAsk; Copilot allow-all)
                 server: the SSH server a remote session runs on (folder then
                 holds the folder only, without "offline"); serverOffline: why that server is unreachable ("Can't reach
                 dev-box · Retrying…"), missing while it's online. Both missing for a session on the Mac
QueueItem      { id* (UUID), sessionID*, askedAt, toolName, content: Content, policy: PhonePolicy, context? }
               context: questions only, what the agent wrote just before asking (markdown, ≤ 8 000 chars, cut with "…");
               missing when it wrote nothing worth showing; never sent in a push (PushNotice's item has none)
  Content      kind "permission": { title, detail?, alwaysLabel?, folder?, branch?, reason? } flattened
               kind "questions":  { questions: [Question] }
               kind "stuck":      { alert: StuckAlert }
               other: unsupported
  Question     { text, header?, options: [{ label, description?, preview? }], multiSelect }
               preview: a monospace sketch the agent drew for the choice (Claude Code AskUserQuestion), ≤ 4 000 chars
               cut at a line end; never sent in a push
Answer         { itemID*, choice*: Choice, images: [MessageImage] }   images: photos with a typed reply or a deny's reason; with photos a typed reply may be empty
  Choice       kind "allow" | "allowAlways" | "deny" { message } | "answers" { answers: {questionText: label or text} }
AnswerResult   { itemID*, outcome: Outcome }
  Outcome      kind "applied" | "answeredElsewhere" { where: "mac"|"terminal" } | "expired"
               | "needsMac" { reason } | "rejected" { reason } | other: unsupported
AnswerDelivered { itemID*, delivered }   missing delivered: false
BatonPhase     { title, state }
SafetyLimits   { newBranch, commitBeforeHandoff, spendCapUSD, onlyAllowedCommands, maxFailures, until?, questions: "ask"|"agentChooses" }
SessionLink    { sessionID*, title, startedAt, endedAt?, phase?, note? }
BatonRun       { id*, folder, goal, planFile?, contextLimit, branch?, commits[], startedAt, endedAt?, phases[], currentPhase?, spentUSD, limits, handoffs,
                 sessions[], questionsWaiting, failures, agentChoices[], stopReason? }
Ask            { id*, text, askedAt, sessionID? }   sessionID: the agent the question is about
AskAnswer      { askID*, text, source?: { label, sessionID?, updatedAt? }, links: [AskLink] }
  AskLink      kind "answerItem" { itemID } | "openBrief" { sessionID } | other: unsupported
  (AskAnswer also: items: [AskItem], followUps: [String]; both default to [])
  AskItem      { kind: "agent"|"waiting"|"past" (other: unknown), sessionID?, itemID?, title, note, at? }
AgentMessage   { id*, sessionID*, text, sentAt, allowWithoutAsking, images: [MessageImage] }   phone → Mac: tell an agent something. A resend keeps the id. Text may be empty when images isn't; at most 5 images
MessageImage   { id* (PhoneImage id), blobID* (UUID) }   one photo of a message, already in the blob table
PhoneImage     { id*, data (base64), fileExtension ("jpg" | "png") }   phone → Mac, only inside a blob (type `image`): long edge ≤ 1568, ≤ 6 MB
                 allowWithoutAsking: the user confirmed sending to an agent that runs without asking.
MessageResult  { messageID*, outcome: Outcome }
  Outcome      kind "delivered" { detail } | "queued" { detail } | "rejected" { reason } | other: unsupported
               detail/reason are user-facing ("Sent to its Claude Code session", "Arrives after its current step")
MessageUndo    { messageID*, sessionID* }   phone → Mac: take back a message still waiting on the Mac
ChatEntry      { id* (AgentMessage id), text, sentAt, outcome?, imageCount }  outcome missing while the Mac is delivering; imageCount 0 when missing
ChatThread     { sessionID*, entries: [ChatEntry] }
ChatHistory    { threads: [ChatThread] }
StartFolder    { path*, label, pinned, lastUsedAt?, codexTrusted }   a folder the Mac lets a phone start agents in; send `path` back as given
StartOptions   { folders: [StartFolder], kinds: [AgentKind], computerUse, computerUnavailable? }   Mac → phone, in the snapshot; missing: the Mac doesn't start agents; `computerUse` missing: false; `computerUnavailable` is why computer use can't run now, in plain words
StartAgent     { id*, folder, kind, text, sentAt, trustFolder, images: [MessageImage] }   phone → Mac: start a new agent. A resend keeps the id. images: photos for the first message
StartResult    { requestID*, outcome: Outcome }
HandoffRequest { id*, sessionID }   phone → Mac (type `handoff`): hand that session off. A resend keeps the id.
HandoffAction  { id*, handoffID*, action: Action }   phone → Mac. A resend keeps the id.
  Action       kind "start" { agent: AgentKind, note? } | "cancel" | other: unsupported
               note: only when the user edited it on the phone, at most 20 000 characters
HandoffResult  { id* (the request's or action's id), outcome: Outcome }
  Outcome      kind "accepted" { handoffID } | "started" { app } | "rejected" { reason } | other (or accepted without handoffID): unsupported
AgentHandoff   { id*, stage, note?, noteIsFallback, kinds: [AgentKind], failure? }   note: Markdown, ≤ 4 000 chars cut with "…"
HandedOffFrom  { oldSessionID, note, at }   the new session of a hand off; note cut like AgentHandoff's
ComputerMessage { id*, chatID*, text, sentAt }   phone → Mac: a message in the "Your Mac" chat. A new `chatID` starts a chat; a resend keeps the id.
ComputerControl { chatID*, action: stop|resume|end|approve|deny|showScreen, approvalID?, nonce? }   phone → Mac; unknown action: ignored; approve of an unlock echoes its nonce
ComputerApproval { id*, kind: app|unlock, appName, bundleID, reason, nonce? }   what a turn waits for: using an app the chat hasn't used yet, or (unlock, with a fresh nonce) unlocking the locked Mac for the message in reason
ComputerChatUpdate { chatID*, state: idle|working|waiting|paused|ended, entries: [ComputerEntry], allowedApps: [String], endReason?, updatedAt }   Mac → phone; unknown state: shown as unknown
ComputerEntry  { id*, kind: user|reply|turn|approval|screen|notice, at, text, turn?: ComputerTurnInfo, approval?: ComputerApproval, answer?: allowed|denied|expired, screenshot?: base64 HEIC or JPEG }   unknown kind: not shown
ComputerTurnInfo { state: working|waiting|paused|done|stopped|failed, step, done: [String] (at most 3), startedAt, endedAt?, summary? }
ComputerNotice { chatID*, title, body, needsYou }   Mac → phone, only inside an Apple push
  Outcome      kind "opening" { detail } | "started" { sessionID, detail } | "unconfirmed" { detail } | "rejected" { reason } | other: unsupported
Snapshot       { macName, agents[], queue[], baton?: BatonRun, startOptions?: StartOptions, pushAwayMinutes?: Int, phoneActions?: Bool, companion?: String }
               pushAwayMinutes: minutes without input before the Mac sends pushes (0: at once), shown read-only on the phone; missing: unknown
               phoneActions: Macs always send `true` since 0.1.x; phones ignore it. On Coral Free the Mac holds phone actions and replies `heldAction`
               companion: the animal id picked on the Mac (dolphin, cat, fox, otter, owl, rabbit, penguin, shiba, seal) or "none" (the phone shows the Coral logo); missing or unknown: Coral (dolphin)
               baton is the Mac's running run, else the newest run that ended in the last 24 h; each sessions[].note is cut to 4,000 characters (plus "…")
ItemResolved   { itemID*, sessionID*, how: "phone"|"mac"|"terminal"|"dropped" }
BriefUpdate    { sessionID*, brief }
PairingRequest { signingKey*, agreementKey*, deviceName, proof }   keys are x963 bytes, base64
PairingConfirm { linkID*, macName }
Revoke         { deviceID* }
PushNotice     { item*: QueueItem, title, subtitle, complete, phoneActions?: Bool }   only inside an Apple push (see Push). phoneActions: always `true` since 0.1.x; phones ignore it
DoneNotice     { sessionID*, finishedAt, title, subtitle, body }   Mac → phone, only inside an Apple push: an agent finished its turn (see Push)
ReportSettings { morningPush, hour, minute, timeZone, donePush }   phone → Mac or server; donePush missing: true
```

## Envelope

```json
{"deviceID": "…", "id": "UUID", "nonce": "16 random bytes, base64", "payload": {…},
 "sentAt": 1700000000000, "type": "answer", "v": 1}
```

All keys except `payload` are required. `type` is one of `snapshot` (Snapshot), `itemAdded` (QueueItem), `itemResolved`, `briefUpdated` (BriefUpdate), `answer`, `answerResult`, `answerDelivered` (AnswerDelivered), `heldAction` (HeldAction), `ask`, `askAnswer`, `message` (AgentMessage), `messageResult`, `image` (PhoneImage, blob only), `messageUndo` (MessageUndo), `agentUpdated` (AgentSummary), `chats` (ChatHistory), `startAgent` (StartAgent), `startResult`, `handoff` (HandoffRequest), `handoffAction` (HandoffAction), `handoffResult` (HandoffResult), `computerMessage` (ComputerMessage), `computerControl` (ComputerControl), `computerChat` (ComputerChatUpdate), `pairingRequest`, `pairingConfirm`, `revoke`, `notice` (PushNotice, push only), `computerNotice` (ComputerNotice, push only), `doneNotice` (DoneNotice, push only), `reportNotice` (ReportNotice, push only), `reportSettings` (ReportSettings), `paused` (RelayPaused), `addServer` (AddServer), `addServerResult` (AddServerResult), `removeServer` (RemoveServer). A known type requires `payload`. An unknown type is accepted and ignored; senders of an unknown type write `"payload": {}`.

`answerDelivered` (Mac → the phone that answered) is sent after `answerResult` `applied`, once the reply reached the agent's hook (true) or the hook had stopped waiting (false); phones that don't know it ignore it.

`heldAction` (Mac → the phone that sent the action) `{kind, id}`: on Coral Free the Mac keeps an `answer` (`id` = itemID), `ask`, `message`, `startAgent` (`start`), `computerMessage`, `handoff` (`handoff`) or `handoffAction` (`handoffAction`) until the user sends it from the Mac (or it's answered on the Mac, an hour old, or past the cap of 50 held). Freshness and replay are checked when it arrives, not when it's sent later. The usual result follows either way; an action that leaves unsent gets `rejected` (or an ended `computerChat`). An unknown `kind` reads as `unknown`. Phones that don't know the type ignore it.

`image` (phone → Mac) travels only in the relay's blob table, one photo per blob, sealed and signed like any message (24 h freshness). The phone uploads every photo of a message first (one Face ID covers all its signatures), then sends the `message` listing them in order. `answer` and `startAgent` carry photos the same way (`images`). The Mac takes each blob when it handles the message (on Coral Free, when the user sends it from the Mac), requires type `image` from the same phone with the listed id, decodes it as a PNG, JPEG or HEIC image, deletes the blob, and saves it into the agent's project like a pasted image; a missing or invalid blob rejects the whole message ("A photo didn't arrive. Send it again."). Images are refused for an agent that can't take them.

`messageUndo` (phone → Mac) takes back a message that still waits on the Mac: a note queued for the agent's next step (`queued`), or a message held on Coral Free (Undo works on Free too: it only stops something). The Mac removes it, deletes its photos, and answers `messageResult` `undone` (kind "undone"; an older phone reads it as unsupported). Too late (the agent read it, or it was typed into its terminal) the Mac resends the outcome it has. When a queued note reaches the agent, the Mac sends `messageResult` `delivered` ("Read at its next step") so the phone drops its Undo. A thread entry that was undone keeps `outcome` `undone`; phones leave it out.

## Pause

`paused` (RelayPaused `{ reason }`, Mac → phone; `reason` is `"plan"` today, missing: `""`). The Mac sends it to every paired phone when it stops relaying because of its plan. It then stops answering, sync requests included. The phone keeps the pairing and shows that Mac as paused until the next `snapshot` from it, which clears it.

## Servers (relay mode)

In relay mode, a server's coral-hook sends its asks through Coral Island's relay to a paired phone, so the phone is reached while the Mac sleeps. The server has its own identity and one link per phone, on which it is the link's Mac. The Mac introduces it over its own link with each phone; no QR.

```
AddServer       { linkID* (UUID), name, deviceID*, signingKey*, agreementKey*, macName }   Mac → phone; keys are the server's x963 bytes
AddServerResult { linkID* (UUID), accepted* }   phone → Mac
RemoveServer    { linkID* (UUID) }   Mac → phone, or phone → Mac
```

- `addServer` and `addServerResult` are fresh for 120 s, like an answer. The phone asks the user (Face ID) to add the server, claims `linkID` on yes, stores the server, and replies `addServerResult`. A decline replies `accepted: false`. The Mac waits 60 s.
- After a yes the Mac gives the server that phone's public keys over SSH, with a "Pro until" grant it signs (`ProGrant`): ECDSA-P256-SHA256 by the Mac's signing key over `"coral-pro-v1|" + serverDeviceID + "|" + phoneDeviceID + "|" + proUntil` (integer milliseconds since 1970). No grant before pricing is on.
- `removeServer` from the Mac: relay mode for that server is off (the server already deleted its links); the phone forgets the server. From a phone: the user removed the server there (and deleted the link); the Mac drops that phone from the server, and turns relay mode off when no phone is left. A Mac only accepts it for a link it introduced to that phone.
- A server pushes `notice` and `doneNotice` only; the phone refuses `computerNotice` and `reportNotice` from a server. The server's daemon pushes a `doneNotice` at once when a session's turn ends (`Stop`, `StopFailure`), since the Mac is away by definition (as for its `notice`): one per finished turn (`finishedAt`), collapse ID `done:<sessionID>`, `subtitle` "Claude Code · dev-box · shop/web", `body` "Failed: <why>" for `StopFailure` (its details, else a sentence for its type), else the turn's last message (`last_assistant_message`, whitespace collapsed), else "Finished", trimmed to 1500 bytes like the Mac's. The phone keys the alert by the server's deviceID, so the server's own snapshots clear it. The phone sends the server `reportSettings` with every change and, when it has saved ones, right after adding it; the server keeps only `donePush` (missing or never sent: on), and `--add-phone` keeps it.

## Messages to agents

- The phone signs every message (Face ID) like an answer. The Mac delivers a message id at most once: a resend with the same id gets the first result again.
- The Mac checks: a paired phone, a live session, text 1–2000 characters after trimming, at most 12 messages per phone in 10 minutes, and no request from that agent waiting for an answer. Otherwise `rejected` with a reason.
- An idle agent gets it now where the Mac can (Claude Code's session inbox, a Codex Desktop thread, a Copilot app session, typing into Terminal or iTerm2): `delivered`. Otherwise it waits as a note for the agent's next step: `queued`.
- For an hour after a phone messages an agent, the Mac sends that phone `agentUpdated` whenever the agent's state, task, stuck alert or last turn changes, so the reply shows without waiting for the next snapshot.
- A message to an agent that runs without asking needs `allowWithoutAsking: true`; without it the Mac refuses ("This agent runs without asking. Send again to confirm.") and sends the phone an `agentUpdated` for that agent. The phone asks the user once per agent.
- The Mac keeps each agent's messages from all phones (up to 50 per agent, until 7 days after the agent ends). It sends live agents' threads as `chats` after the snapshot that answers a sync request and after pairing, and one thread to every phone whenever a message is added or gets its outcome. A thread replaces the phone's copy of those entries; the phone keeps its own messages the thread doesn't list yet. The Mac delivers a message id at most once, also across restarts.

## Starting agents

- The snapshot's `startOptions` lists the folders a phone may start agents in (`folders`: pinned on the Mac first, then folders where Coral saw an agent work lately) and the agents the Mac can start (`kinds`). Without `startOptions` the Mac doesn't start agents.
- `startAgent { id, folder, kind, text, sentAt }` is signed (Face ID) like an answer and fresh for 120 s. `folder` must be one of the listed paths. The Mac starts a request id at most once, also across restarts: a resend gets the latest result again.
- The Mac checks: a paired phone, a listed folder that still exists, a kind it offers, text 1–2000 characters after trimming, and at most 3 starts per phone in 10 minutes. Otherwise `rejected` with a reason.
- Codex in a folder it doesn't trust yet (`codexTrusted` false) needs `trustFolder: true`, sent only after the user confirmed Codex's warning on the phone; without it the Mac refuses ("Codex doesn't trust this folder yet. Confirm to trust it."). With it, the Mac marks the folder trusted in `~/.codex/config.toml` before starting.
- The agent starts in its normal mode, never with flags that skip approvals. The phone's text comes after Coral's lead line, never at the start of the prompt.
- `startResult { requestID, outcome }`: `opening` once it launched, then `started` with the new `sessionID` when the session's first hook arrives (or right away when the Mac chose the session id), or `unconfirmed` if it didn't see it start within 2 minutes. The first message then shows as the first entry of that session's chat thread.

## Hand off

- A phone hands a session off with `handoff { id, sessionID }`, signed (Face ID) like a message. The Mac checks: a paired phone, a live session on the Mac itself (not a server's), a kind it can start (Claude Code, Codex, OpenCode), its folder still there, and no hand off already running for it. Otherwise `handoffResult` `rejected` with a reason. Else it asks the agent for a note and replies `accepted { handoffID }`.
- The hand off then travels on the old session's `AgentSummary.handoff`: `asking`, `writing`, `ready` (with `note` and the `kinds` the new session may run), `starting`, `failed` (with `failure`; start can be tried again). It is gone once the new session started or the hand off was cancelled. The Mac sends `agentUpdated` for that session to every phone at once on each change, also for hand offs started on the Mac.
- `handoffAction { id, handoffID, action }`: `start { agent, note? }` starts the new session on the Mac, in the old session's terminal and folder, with the note as its first prompt. `agent` must be one of `kinds`; `note` (the user's edit) at most 20 000 characters. Replies `started { app }` once it opened, or `rejected` ("This hand off ended." for an unknown or finished `handoffID`). `cancel` drops the hand off and replies `accepted`.
- The Mac acts on a request or action id at most once: a resend gets the same result, or nothing while it still runs.
- On Coral Free both wait on the Mac (`heldAction`) until the user presses Return there; `cancel` goes at once. Expired: `rejected` "Not sent".
- The new session's `AgentSummary.handedOffFrom` carries the note it started from.

## Computer use

A continuing chat with the Mac that does things on its screen. Offered only when the snapshot's `startOptions.computerUse` is true; otherwise `startOptions.computerUnavailable` says why.

- One chat at a time per Mac, one thread. The first `computerMessage` with a new `chatID` starts a chat and ends the open one. Later messages with that `chatID` start the next turn, or steer the turn that is running. `computerMessage { id, chatID, text, sentAt }` is signed (Face ID) like an answer and fresh for 120 s. The Mac takes a message id at most once. A resend of a message of a live chat gets the chat's whole thread; a message for a chat that isn't live (Mac restarted) gets `ended`.
- The chat belongs to the phone that started it (the owner). While it is open, a message from another phone is refused with `ended` for that message's `chatID`, `endReason` saying why. The owner's refused messages come back as a `notice` entry in the chat, which stays open.
- A chat ends after 30 minutes idle, on `end`, when another chat starts, when Coral restarts, or when the owner is unpaired. Ending clears the chat's app approvals. `ended` is final.
- `computerChat { chatID, state, entries, allowedApps, endReason?, updatedAt }` carries only changed or new entries, oldest first. The phone keeps entries by id: an entry replaces the one with its id (`ComputerEntry.merged(over:)`: it keeps the old `screenshot` when the new one has none); `state`, `allowedApps` and `endReason` replace the previous ones. The Mac sends the user's own message back as a `user` entry (id = message id).
- A `turn` entry is a progress card: `text` is the live step, `turn` the details. An `approval` entry waits for the owner (`state` `waiting`); no answer within 2 minutes counts as deny, and the entry's `answer` becomes `expired`. `screen` entries answer `showScreen`.
- Coalescing: the relay keeps at most 500 messages per phone per day, so the Mac sends about one `computerChat` every 3 s, merged so each entry id appears once, newest version. Sent at once: any `state` change, an entry with a screenshot or an approval, a `reply`, `user` or `notice` entry, a `turn` entry whose `turn.state` changed, and `ended`. A message stays under about 900 KB (1 MB limit): older screenshots are dropped from it first, the newest kept. A screenshot is the Mac's main display at its own pixels, at most 2560 on the long side, HEIC (JPEG where the Mac can't encode HEIC), at most 450 KB: lower quality, then smaller, until it fits. The phone decodes either.
- `computerControl { chatID, action, approvalID? }` is signed and fresh for 120 s. `stop` ends the running turn (chat stays open) and `end` ends the chat: both from any paired phone. `resume` (after a pause), `showScreen`, `approve` and `deny` only from the owner. `approve` or `deny` answers the approval whose id is `approvalID`; the Mac ignores one that isn't the approval it waits on. A control for a chat that isn't open is ignored.
- Push: only when a chat needs the user (`waiting` or `paused`) or a turn finished (`done`, `stopped`, `failed`), the Mac sends the owner a sealed `computerNotice` in an Apple push. It has no screenshots; the phone opens the chat for them.
- The Mac enforces its own limits (apps it never touches, action and time caps per turn, stopping when the user uses the Mac); the phone cannot lift them.

## Keys and device IDs

Each device has two P-256 key pairs: one for ECDSA signatures and one for HPKE. Public keys travel as x963 (uncompressed, 65 bytes, `04 ‖ X ‖ Y`).

`deviceID` = lowercase hex of the first 16 bytes of SHA-256(signing public key x963). It is 32 characters long.

## Sealed message (what the relay sees)

```json
{"v": 1, "linkID": "…", "from": "senderDeviceID", "to": "recipientDeviceID",
 "enc": "base64 HPKE encapsulated key", "ciphertext": "base64"}
```

### Sending

1. `E` = the envelope's JSON bytes.
2. `sig` = ECDSA-P256-SHA256 over `"coral-sig-v1|" + linkID + "|" + to + "|" ‖ E`, DER-encoded.
3. `M` = JSON `{"envelope": base64(E), "signature": base64(sig)}`.
4. HPKE (RFC 9180) base mode, DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM, to the recipient's agreement key:
   - info = `"coral-v1|" + linkID + "|" + to`
   - aad = `"coral-v1|1|" + linkID + "|" + from + "|" + to`
   - `ciphertext` = seal(M), `enc` = the encapsulated key.

All string inputs are UTF-8. The signature covers the exact bytes of `E`. Receivers verify those bytes and must not re-encode them.

### Receiving, in order

1. `v` is 1, else unsupported version.
2. `to` is me, else wrong recipient.
3. `from` is a paired device, else unknown device.
4. HPKE open with the same info and aad, else decryption failed.
5. Parse `M`, verify `sig` with the sender's signing key over the same signing input, else bad signature.
6. Parse `E`. `E.v` is 1. `E.deviceID` equals `from`, else sender mismatch.
7. Freshness. The max age is 120 s for `answer`, `ask`, `message`, `startAgent`, `computerMessage`, `computerControl`, `addServer`, `addServerResult`, `handoff`, `handoffAction` and `messageUndo`, and 24 h for everything else. Reject if `sentAt` is more than 30 s in the future, or older than the max age.
8. Replay. Reject a (deviceID, nonce) pair seen before. Remember it until `sentAt + maxAge + 30 s`.

### Sync request

A row with `enc` = UTF-8 `"coral-sync-v1"` and `ciphertext` = one zero byte asks the recipient to send its current state again (the Mac answers with a `snapshot`, unless it sent one in the last 5 s). It is not signed or encrypted, so the phone can send it on every launch without Face ID. The relay only accepts it from the link's own device, and the receiver ignores one from a device it hasn't paired. A forged one can only make the Mac resend state that is sealed to the paired phone.

## Relay transport (Supabase)

`SupabaseRelay` in `CoralRelay`. Schema: `supabase/migrations/`. Every call is an authenticated request as the device's anonymous user.

- **Send:** insert into `messages` (or `blobs`, with a client-picked UUID) with `Prefer: return=minimal`. The sender can't read rows back.
- **Receive:** POST RPC `take_messages {"device_id", "reader", "max_rows"}` returns up to `max_rows` (1–100, the app uses 50) messages addressed to `device_id` on one of the caller's links, oldest first, at most 16 MB per call (always at least one row). Rows are `{"id", "link_id", "sender", "recipient", "v", "enc", "ciphertext"}`; `id` is the `RelayMessage.rowID`. The relay leases returned rows to `reader` (a random UUID per inbox stream) for 2 minutes, so the same reader never gets a row twice while it is being handled, and a new stream (after a restart or reconnect) gets every unacknowledged row at once. Clients keep taking while a batch is full.
- **Acknowledge:** POST RPC `ack_messages {"ids": [id]}` (at most 100) deletes handled rows addressed to the caller. Unacknowledged rows expire after 24 hours.
- **Blobs:** `take_blob {"blob_id"}` returns zero or one row (none: `BlobGone`, final; any other error may pass on a retry); `delete_blob {"blob_id"}`.
- There is no direct `select` or `delete` on `messages` and `blobs`. Every take counts against the caller's limits, so re-reading costs like writing.
- **Realtime:** the device joins the private channel `inbox-<its deviceID>` (`isPrivate: true`, the access token on join). The join is allowed only while that device ID is on one of the caller's links and the caller owns it (see Device ownership). On every insert for that device the relay sends an empty broadcast, event `message`; the client answers with `take_messages`. Clients also take once after joining and after every rejoin, and replace a channel that stays dropped for 10 s. One inbox per device per client: the topic is fixed.
- **Device ownership:** a device ID belongs to the relay user that last proved it holds the device's signing key. Before creating a link (Mac, server) or claiming one (phone), the device calls the `device` function with `DeviceProof {deviceID, signingKey (x963, base64), signedAt (ms), signature (raw r‖s, base64)}`, an ECDSA P-256 SHA-256 signature over `"coral-device-v1|" + uid (lowercase) + "|" + deviceID + "|" + signedAt`. The relay checks that the key derives the deviceID, that `signedAt` is within 5 minutes, and the signature; 403 otherwise, 429 past 10 a minute or 60 an hour per user. Link inserts, `claim_link` (`device not registered`) and Realtime inbox joins need ownership. A newer proof from another user moves the device, so a reinstall with a new session takes its device back. The phone makes the proof under the same Face ID as the pairing request or a server's yes (one `LAContext`). Schema: `20261013150000_device_owners.sql`.
- **Links:** `select id from links` lists the caller's links. A paired peer whose link is missing is gone (unpaired while this device was away, or this device has a new identity); both apps forget such peers through their usual unpair path.
- **Connection:** `inboxEvents` reports `connected` after each join's first take (and each rejoin's catch-up), `reconnecting` once per drop, plus messages and presence pings. Apps reset their retry backoff (5 s doubling to 5 min) on `connected`, not on a message, and retry at once when the network returns, the Mac wakes or the phone app comes to the foreground.
- **Presence:** the Mac calls POST RPC `mac_presence {"state"}` (`online`, `asleep` or `quit`): `online` on connect and every 2 minutes while running, `asleep` before the Mac sleeps, `quit` when Coral quits or the relay stops (best effort, at most 1.5 s at quit). It sets `links.mac_state` and `links.mac_seen_at` (relay time) on every claimed link of the caller; only this RPC writes them. When a link's state changes, or its last write is null or over 4 minutes old, the relay sends an empty broadcast, event `presence`, to the phone's `inbox-<deviceID>`; plain heartbeats send nothing. The phone reads `select id, mac_state, mac_seen_at from links` on every connect, ping and foreground. `online` older than 5 minutes means offline (heartbeats stopped); no row means unknown (an older Mac). Any message from the Mac also counts as `online` at its `sentAt`. Plaintext by design, like timing: the relay learns when the Mac is awake, asleep or quit, nothing more.
- **Session:** the anonymous session is kept and refreshed. When the relay rejects it for good (refresh token not found, revoked or already used, session or user not found), the client drops it locally and signs in anonymously again: a new user on no link, so pairing must be redone. A call refused for a missing or expired token (PostgREST `42501` as `anon`, `PGRST301`–`303`, HTTP 401) is retried once after that recovery; a refusal with a valid token (RLS) is not. Network errors never drop the session.

## Pairing

1. The Mac shows a QR code: `coral://pair?d=` + base64url without padding of exactly 119 bytes (159 characters):
   ```
   offset len field
   0      1   version = 0x02
   1      33  Mac signing key, P-256 compressed (02/03 ‖ X)
   34     33  Mac agreement key, P-256 compressed
   67     32  secret (32 random bytes)
   99     16  linkID, raw UUID bytes
   115    4   expiresAt, big-endian uint32, whole seconds since 1970
   ```
   `macDeviceID` isn't sent: the phone derives it from the signing key. The linkID is the UUID's uppercase string form.
   The offer lives 5 minutes; the Mac rounds `expiresAt` down to a whole second.
   The phone rejects, as malformed: another prefix, padding or any character outside the base64url alphabet, a length other than 119 bytes, a version other than 2, and a key that isn't a valid compressed P-256 point. It then rebuilds both keys as x963. The v1 JSON link is not accepted.
2. The phone sends a sealed `pairingRequest` to the Mac with its own keys, its name and
   `proof` = HMAC-SHA256(key: secret, `"coral-pair-v1|" + macDeviceID + "|"` ‖ phone signing x963 ‖ phone agreement x963).
3. The Mac opens it without knowing the sender yet: steps 1, 2 and 4 above. It then parses the envelope, requires type `pairingRequest`, and builds the sender's keys from the payload. The derived deviceID must equal both `from` and `E.deviceID`. It verifies the signature with those keys and applies a 120 s freshness check and the replay check. Finally it checks `proof`. A failed attempt leaves the offer usable. After one success the offer is used up.
4. Both screens show the 6-digit code. The user checks that they match.
5. The Mac sends a sealed `pairingConfirm { linkID, macName }`. The phone accepts it only from the QR code's Mac and only with the QR code's `linkID`.

### Code (SAS)

```
h = SHA-256("coral-sas-v1" ‖ mac signing x963 ‖ mac agreement x963 ‖ phone signing x963 ‖ phone agreement x963 ‖ secret)
code = (big-endian uint32 of h[0..4]) mod 1000000, zero-padded to 6 digits
```

If anyone substituted either side's keys, the codes differ.

## Push

The phone registers its APNs token with the RPC `register_push_token {"device_id", "token" (lowercase hex), "sandbox"}`. Only the phone of a claimed link with that `phone_device_id` may register. Tokens are stored per (device ID, caller's uid), so another uid claiming the same device ID gets its own row and never touches this one; the `push` function uses the row of the link's `phone_device_id` and `phone_uid`. The token is dropped when the last link with that device ID and uid is deleted.

To wake the phone, the Mac calls the Edge Function `push` with its user JWT and `{"sealed": <sealed message to the phone>, "collapseID": "<UUID>"}`. The function checks that the caller is the link's Mac, `from` is the Mac's device ID and `to` the phone's, rate-limits to 120 pushes per link per hour, and sends to APNs:

```
apns-push-type: alert   apns-priority: 10   apns-expiration: now + 3600   apns-collapse-id: <collapseID>
{"aps": {"alert": {"title": "Coral", "body": "An agent needs you"}, "sound": "default", "mutable-content": 1,
         "interruption-level": "time-sensitive", "thread-id": "<linkID>"},
 "coral": {"v": 1, "linkID": "…", "from": "…", "to": "…", "enc": "…", "ciphertext": "…"}}
```

`coral` is the sealed message unchanged. The phone's Notification Service Extension opens it with the usual receive steps and replaces the alert with the decrypted content; if it can't, the fixed alert above is shown. Limits: `enc` ≤ 256 and `ciphertext` ≤ 3500 base64 characters, and the whole payload ≤ 4096 bytes (else 413). Responses: `{"sent": true}`, `{"sent": false, "reason": "no token" | <APNs reason>}` (a dead token is deleted), 403 `{"error": "not allowed"}`, 429 when rate limited, 502 `{"error": "apns", "status", "reason"}`.

The sealed envelope's type is `notice` and its payload a PushNotice: the queue item plus the agent's title and subtitle. The Mac cuts long text to fit the 4 KB limit. `complete` is true when the permission's title and detail are whole; a cut copy has `complete: false`, and the phone then offers only Deny on the lock screen (Allow needs the app, where the whole request is shown). A missing `complete` reads as false.

A `doneNotice` envelope says an agent finished its turn (its Stop hook). The Mac sends one per finished turn, with collapse ID `done:<sessionID>` so a newer finish of the same agent replaces the older alert, only when the phone's `ReportSettings.donePush` is on, and under the same away and Focus rules as a `notice`. A held one is dropped if the agent starts working again first. Subagent stops never send one. `body` is, in order: "Failed: <why>" for a turn that ended on an error (`StopFailure`), the brief's last done line when the brief was updated at or after `finishedAt`, the agent's own summary of the turn, else "Finished"; it is worked out when the push goes out. A push that goes out at once first waits up to 2 s for the turn to be read (its summary or failure), so it rarely says "Finished". Each text is at most 200 characters, and the payload JSON is trimmed to 1500 bytes (body first, then subtitle, then title, on whole characters, ending in "…"). The phone groups these alerts in one thread and removes an agent's alert once it opens that agent or, from news sent after the finish, sees it working, waiting on the user, idle (marked reviewed on the Mac, or cleared), or gone. A phone with saved `reportSettings` sends them to a Mac right after pairing, so `donePush` holds there too. A phone that doesn't know `doneNotice` shows the fixed alert.

## Live Activity

The phone shows one Live Activity per paired Mac (`WaitingAttributes`, attributes `{"macID", "macName"}`, content state `{"waiting": Int, "oldestSince": Unix seconds | null}`). It carries counts and the Mac's name only. These are plaintext to the relay and Apple by design, so nothing else is ever sent. A start comes with an alert on the phone, so the Mac sends the first `waiting > 0` for a phone only once the user is away, under the same away and Focus rules as a `notice`; updates and the end go at once.

The phone registers ActivityKit tokens with the RPC `register_activity_token {"device_id", "mac_device_id", "token" (lowercase hex), "sandbox"}`: `mac_device_id` null for its push-to-start token, or a Mac's device ID for the update token of that Mac's running activity. The caller must be the phone of a claimed link with that `phone_device_id` (and that `mac_device_id`). When an activity ends or is dismissed the phone calls `clear_activity_token {"device_id", "mac_device_id"}`. As with push, tokens are stored per caller uid and the `activity` function uses the link's `phone_uid`; a caller only ever changes or clears its own rows. Tokens go when their links are deleted.

The Mac calls the Edge Function `activity` with its user JWT and `{"linkID", "from", "to", "waiting": 0…999, "oldestSince": number | null, "macName": ≤ 64 chars}` (unknown fields are rejected; an empty name becomes "Mac"). The link check is the same as `push`; the limit is 600 calls per link per hour. The function picks the event:

- an update token for this Mac exists: `update` while `waiting > 0`, else `end` (and the token is forgotten);
- no update token and `waiting > 0`: `start` through the push-to-start token, unless a start was sent in the last 120 s and the phone hasn't registered the update token yet.

```
apns-push-type: liveactivity   apns-topic: <bundle id>.push-type.liveactivity
apns-priority: 10 (start, end) / 5 (update)   apns-expiration: now + 3600
{"aps": {"timestamp": now, "event": "start" | "update" | "end",
         "content-state": {"waiting": n, "oldestSince": x | null},
         "stale-date": now + 4 h,                               (start, update)
         "dismissal-date": now,                                 (end; content-state is {0, null})
         "attributes-type": "WaitingAttributes", "attributes": {"macID": from, "macName": …},
         "alert": {"title": "Coral", "body": "<n> agent(s) need you"}}}   (start only)
```

Responses: `{"sent": true, "event"}`, `{"sent": false, "reason": "nothing waiting" | "starting" | "no token" | <APNs reason>}` (a dead token is deleted), 400, 403 `{"error": "not allowed"}`, 429, 502 `{"error": "apns", "status", "reason"}`.
