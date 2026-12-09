# Input basics checklist (T0.8)

Run with a Debug build of Coral Terminal. A person at the keyboard does every step.
Never submit a prompt to an agent during these checks: clear the input with Esc or Ctrl-C.
Agents: `claude` (Claude Code) and Codex (`codex`). Start each in an empty folder.

Pass = every line shows what it says. Note the macOS version and the agent versions.

## 1. Shift+Enter

Claude Code:
- Type `one`, press Shift+Enter, type `two`.
- See two lines in the input box. Nothing was sent.
- Clear with Esc. Type `/help` and press Enter: Enter still submits.

Codex:
- Type `one`, press Shift+Enter, type `two`.
- See two lines in the composer. Nothing was sent.
- Clear with Ctrl-C.

zsh:
- Type `echo a`, press Shift+Enter.
- The command runs, as Enter does in Terminal.app.

Codex, keys the menu takes:
- In Codex, press ⌘C with nothing selected, then ⌘V with text on the clipboard.
- No stray characters or actions appear from the key releases.

## 2. Option as Meta

U.S. or ABC layout (System Settings > Keyboard > Input Sources: "U.S." or "ABC"; ABC through Coral's Ghostty patch). Check both if you can:
- zsh: type `one two three`, press Option+B twice: the cursor jumps back two words.
- zsh: press Option+F: the cursor jumps forward one word.
- Claude Code: type a sentence, press Option+B and Option+F: word jumps, no `∫` or `ƒ`.
- Codex: same as Claude Code.
- Claude Code: press Option+Enter: a new line in the input box (Meta-Enter), nothing sent.

German layout ("German"):
- zsh: press Option+L: `@` appears.
- zsh: press Option+5: `[` appears. Option+6: `]`.
- Claude Code and Codex: Option+L types `@`.

French layout ("French"):
- zsh: press Option+Shift+L: `|` appears.

Hebrew layout ("Hebrew"):
- zsh: type `שלום`: it appears as typed, right letters, no stray escapes.
- Claude Code: type `שלום`: same.

Switch layouts with Ctrl+Space (or the Globe key) while zsh shows a prompt:
- Nothing is typed into the shell by the switch itself.

## 3. IME

Japanese (Kotoeri, "Hiragana"):
- zsh: type `nihon`: an underlined preedit shows at the cursor.
- Press Space: the candidate window opens next to the cursor, not in a corner.
- Press Enter: `日本` is committed. The command does not run.
- Type `ka`, then Backspace until the preedit is gone: nothing before it is deleted.
- Type `ka`, press Ctrl-H: only the preedit changes.
- Claude Code: type `nihon`, Space, Enter: `日本` appears in the input box, nothing is sent.
- Codex: same as Claude Code.

Japanese ("Kana" input mode):
- zsh: type a few kana keys, press Enter: they commit as typed.

Korean ("2-Set Korean"):
- zsh: type `gksrmf`: `한글` appears, syllables join as you type.
- Type `gks`, press Right Arrow: `한` commits and the cursor moves.
- Type `gks`, press Left Arrow: `한` commits, the cursor stays.
- zsh: type `echo gks`, press Return once: `한` commits and the command runs (one press, not two).
- Claude Code: type `gksrmf`: `한글`, no doubled letters.

Hebrew:
- See section 2.

Dictation (optional):
- Start dictation in zsh: the microphone sits at the cursor. Say a word: it is typed.

## 4. Large paste

Make a 5 MB clipboard in another terminal:
- `head -c 3750000 /dev/urandom | base64 -b 76 | pbcopy`
- `pbpaste | shasum` and note the hash.

zsh (bracketed paste):
- Paste with ⌘V at an empty prompt. No sheet appears.
- The whole text lands in the line editor (it may take a few seconds).
- Press Ctrl-U or Ctrl-C to clear it.

`cat` (no bracketed paste):
- Run `cat > /tmp/coral-paste.txt`.
- Press ⌘V. A sheet asks "Paste N lines?" with "It may run as commands."
- Press Return (Paste). Wait until the paste ends, then press Ctrl-D.
- Run `shasum /tmp/coral-paste.txt`: the hash matches the one noted.

Cancel:
- Run `cat > /tmp/coral-cancel.txt`, press ⌘V, press Esc (Cancel).
- Press Ctrl-D. The file is empty: `wc -c /tmp/coral-cancel.txt` shows 0.

Control codes:
- Copy text holding the bracket end: `printf 'safe\033[201~echo pwned\n' | pbcopy`.
- In zsh press ⌘V. The sheet says "Paste text with control codes?".
- Press Cancel: nothing appears at the prompt, nothing runs.

Shell not reading:
- Run `sleep 20`, press ⌘V with the 5 MB clipboard.
- The window stays responsive. When `sleep` ends, the text reaches zsh whole.
- Run `cat > /tmp/coral-stop.txt`, press Ctrl-Z, press ⌘V, Paste. Run `fg`, then Ctrl-D.
- `shasum /tmp/coral-stop.txt` matches the noted hash.

Claude Code:
- Paste the 5 MB clipboard. The input shows a pasted-text marker with the full line count.
- Clear with Esc. Nothing is sent.

Codex:
- Paste the 5 MB clipboard. Codex shows the paste as one block.
- Clear with Ctrl-C. Nothing is sent.

## 5. Secure Input at password prompts

To see who holds Secure Input, run this in another app's terminal:
`ioreg -l -w 0 | grep -o 'kCGSSessionSecureInputPID"=[0-9]*'`
It prints Coral Terminal's pid while on, and nothing (or another app's pid) while off.

sudo:
- In zsh run `sudo -k; sudo true`.
- At `Password:`, a small lock fades in at the top-right corner of the window.
- The `ioreg` line shows Coral Terminal's pid.
- Click another app: the lock fades out and Secure Input is off. Click back: it returns.
- Type the password and Enter: the lock fades out, Secure Input is off.
- Press Ctrl-C at a new `sudo` prompt instead: the lock fades out too.

ssh passphrase:
- Run `ssh-keygen -t ed25519 -f /tmp/coral-key -N ''` once, then `ssh-keygen -p -f /tmp/coral-key`.
- At "Enter new passphrase", the lock shows. Press Ctrl-C: it goes.

read -s:
- In zsh: `read -s x`. The lock shows. Type something, Enter: it goes.
- In bash (`bash --norc`): `read -s x`. Same.

Two windows:
- Window A runs `read -s x`. Window B is a plain prompt.
- Focus B: no lock in B, Secure Input off. Focus A: the lock shows in A.

Window closed:
- Run `read -s x`, see the lock, close the window with ⌘W.
- Secure Input is off right after.

Quit:
- Run `read -s x`, see the lock, quit with ⌘Q. Secure Input is off.

Agents:
- Claude Code and Codex at their own prompts: no lock (they read raw input).
- Claude Code, run a `!sudo true` shell command if it asks for a password in the terminal: the lock shows.

Host restart:
- Run `read -s x`, see the lock.
- In another app's terminal, find this build's host: `pgrep -fl coral-pty-host`.
- Kill only the one inside the Debug build's bundle: `kill <pid>`.
- The lock fades out and Secure Input is off. No crash.
- Open a new window and run `read -s x`: the lock shows again.
