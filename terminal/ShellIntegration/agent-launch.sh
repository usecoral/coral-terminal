# Coral Terminal's agent launcher (T3.5), run by bin/<agent> as `/bin/sh agent-launch.sh <launcher> <agent> [args]`.
#
# The shell integration puts bin/ first on PATH in Coral Terminal's shells while the app's agent hooks are on. This
# runs the real agent, the next one on PATH, and adds Coral's hooks to its start: the lines of
# $CORAL_TERMINAL_HOOKS/launch/<agent>, one argument each, written by the app. Nothing is added when the hooks are
# off, stdin isn't a terminal, the file isn't this user's own plain file, or Coral Island's own hooks for this agent are installed (they
# reach Coral Terminal too, and two would fire twice). A first line "@ <size> <mtime>" names the one agent binary
# the lines fit (Codex's hook trust is per binary); another binary gets none. Lines
# "@? <inode> <ctime> <size> <mtime> <file>" at the top (Claude's working words, SW; one per Claude binary the words
# were checked on) each name a binary: for the first one that is the binary run here, the value after --settings is
# its <file>, a file of this user's own; with none, or a line that doesn't read, the lines go as they are. A
# "--mcp-config" line and its value go only when the value is this user's own plain file. OpenCode's file is instead the value
# of OPENCODE_CONFIG_CONTENT, used only when that isn't set already.
#
# POSIX sh, so /bin/sh in any mode runs it. No Coral config, rule or answer passes through here: only the agent's
# own flags pointing at Coral's files.

launcher=$1
name=$2
shift 2

real=
set -f
saved_ifs=$IFS
IFS=:
for dir in ${PATH-}; do
  [ -n "$dir" ] || dir=.
  [ -f "$dir/$name" ] && [ -x "$dir/$name" ] || continue
  [ "$dir/$name" -ef "$launcher" ] && continue
  # Another Coral Terminal build's launcher (a dev build opened from a release one's shell): not the agent. Only its
  # head is read: a launcher names agent-launch.sh in its first lines, and the real agent can be a 350 MB binary
  # that a whole-file grep takes seconds to read on every start.
  head -c 1024 "$dir/$name" 2>/dev/null | grep -qs 'agent-launch.sh' && continue
  real=$dir/$name
  break
done
IFS=$saved_ifs
set +f
if [ -z "$real" ]; then
  printf '%s: command not found\n' "$name" >&2
  exit 127
fi

# Coral Island's hooks for this agent, as the app checks them (AgentHooks.coralIslandHooks): its coral-hook is
# there, new enough to reach Coral Terminal (AgentHooks.reachesTerminal), and the agent's own config runs it. Also
# Copilot's hooks file T0.15 wrote, which runs this app's own.
island() {
  if [ "$name" = copilot ] && grep -qs 'Contents/Helpers/coral-hook' "$HOME"/.copilot/hooks/*.json; then
    return 0
  fi
  coral_hook="$HOME/Library/Application Support/Coral/bin/coral-hook"
  [ -x "$coral_hook" ] && grep -qsaF app.usecoral.Terminal.pty-host "$coral_hook" || return 1
  case $name in
    claude) grep -qs coral-hook "$HOME/.claude/settings.json" ;;
    codex) grep -qs coral-hook "${CODEX_HOME:-$HOME/.codex}/hooks.json" ;;
    copilot) grep -qs coral-hook "$HOME"/.copilot/hooks/*.json ;;
    opencode) grep -qs coral-hook "${XDG_CONFIG_HOME:-$HOME/.config}/opencode/plugins/coral.js" ;;
    *) return 1 ;;
  esac
}

hooks=${CORAL_TERMINAL_HOOKS-}
file=$hooks/launch/$name
if island; then
  file=$hooks/launch/$name.island
fi
# pi: only pi.dev's agent takes Coral's extension: a node or bun script (npm, Homebrew, bun), or a launcher that names
# its package (pnpm and npm shims). A version manager's own shim (volta, mise, asdf) is asked which pi it runs, and
# that file is checked the same way; the shim itself still runs. Another program named pi (cln's digits of pi) gets
# nothing added.
is_pi() {
  [ -n "$1" ] && [ -f "$1" ] || return 1
  head -c 128 "$1" 2>/dev/null | head -n 1 | tr -d '\r' | grep -qsE '^#!.*[/ ](node|bun)( |$)' && return 0
  head -c 4096 "$1" 2>/dev/null | grep -qsaF 'pi-coding-agent'
}
# Asked only when Coral's lines could go in at all (the same gate as below), so nothing else waits on a manager.
if [ "$name" = pi ] && [ -t 0 ] && [ -n "${CORAL_TERMINAL_HOOKS-}" ] && [ -e "$CORAL_TERMINAL_HOOKS/hooks-on" ] \
  && ! is_pi "$real"; then
  managed=
  link=$(readlink "$real" 2>/dev/null)
  case $link in
    *volta-shim) managed=$(volta which pi 2>/dev/null </dev/null) ;;
    */mise | mise) managed=$(mise which pi 2>/dev/null </dev/null) ;;
  esac
  if [ -z "$managed" ]; then
    if head -c 1024 "$real" 2>/dev/null | grep -qsaE '(^|[ /"])mise[ "]'; then
      managed=$(mise which pi 2>/dev/null </dev/null)
    elif head -c 1024 "$real" 2>/dev/null | grep -qsaE '(^|[ /"])asdf (exec|which)'; then
      managed=$(asdf which pi 2>/dev/null </dev/null)
    fi
  fi
  is_pi "$managed" || file=
fi
# Only for an agent started at a terminal (stdin is one): a script's or another agent's tool run without one gets
# none, so a held ask can't stop it.
if [ -t 0 ] && [ -n "$hooks" ] && [ -e "$hooks/hooks-on" ] && [ -f "$file" ] && [ ! -h "$file" ] && [ -O "$file" ]
then
  if [ "$name" = opencode ]; then
    if [ -z "${OPENCODE_CONFIG_CONTENT-}" ]; then
      OPENCODE_CONFIG_CONTENT=$(cat "$file")
      export OPENCODE_CONFIG_CONTENT
      oc_standalone=1
      oc_first=
      oc_skip=
      for oc_arg in "$@"; do
        if [ -n "$oc_skip" ]; then
          oc_skip=
          continue
        fi
        case $oc_arg in
          --)
            break ;;
          --standalone | --server | --server=* | --help | -h | --version | -v | --completions=*)
            oc_standalone= ;;
          --completions)
            oc_standalone=
            oc_skip=1 ;;
          --log-level)
            oc_skip=1 ;;
          -*)
            ;;
          *)
            [ -n "$oc_first" ] || oc_first=$oc_arg ;;
        esac
      done
      case $oc_first in
        upgrade | update | uninstall | acp | api | debug | auth | mcp | plugin | models | stats | session | service | reload | pair | serve)
          oc_standalone= ;;
        run | mini)
          if [ -n "$oc_standalone" ]; then
            if [ "${1-}" = "$oc_first" ]; then
              oc_sub=$1
              shift
              set -- "$oc_sub" --standalone "$@"
            else
              set -- --standalone "$@"
            fi
          fi ;;
        *)
          if [ -n "$oc_standalone" ]; then
            set -- --standalone "$@"
          fi ;;
      esac
    fi
  else
    count=$#
    first=1
    alt=
    prev=
    here=
    mcp=
    add_mcp=
    while IFS= read -r line || [ -n "$line" ]; do
      case $line in
        "@? "*)
          # Only at the top; never an argument. The first whose stamp is this binary's wins.
          [ "$first" = 1 ] && [ -z "$alt" ] || continue
          [ -n "$here" ] || here=$(stat -L -f '%i %c %z %m' "$real" 2>/dev/null)
          rest=${line#"@? "}
          stamp=
          for field in 1 2 3 4; do
            # Each field ends at a space; a line short of one is no line.
            case $rest in *" "*) ;; *) stamp=bad; break ;; esac
            value=${rest%% *}
            rest=${rest#* }
            case $value in '' | *[!0-9]*) stamp=bad ;; esac
            [ "$stamp" = bad ] || stamp="${stamp:+$stamp }$value"
          done
          case $rest in /*) ;; *) stamp=bad ;; esac
          if [ "$stamp" != bad ] && [ -n "$rest" ] && [ "$stamp" = "$here" ] && [ -f "$rest" ] && [ ! -h "$rest" ] && [ -O "$rest" ]; then
            alt=$rest
          fi
          continue
          ;;
      esac
      if [ "$first" = 1 ]; then
        first=0
        case $line in
          "@ "*)
            [ "$line" = "@ $(stat -L -f '%z %m' "$real" 2>/dev/null)" ] || break
            continue
            ;;
        esac
      fi
      # Coral's MCP config (AS1 / MEM3) goes only while it is there as this user's own plain file: turning the setting
      # off removes it, and a missing config file stops Claude or Copilot from starting.
      if [ -n "$mcp" ]; then
        mcp=
        if [ -f "$line" ] && [ ! -h "$line" ] && [ -O "$line" ]; then
          set -- "$@" --mcp-config "$line"
        fi
        prev=$line
        continue
      fi
      if [ "$line" = --mcp-config ]; then
        mcp=1
        continue
      fi
      if [ -n "$add_mcp" ]; then
        add_mcp=
        cp_file=${line#@}
        if [ -n "$cp_file" ] && [ "$cp_file" != "$line" ] && [ -f "$cp_file" ] && [ ! -h "$cp_file" ] && [ -O "$cp_file" ]; then
          set -- "$@" --additional-mcp-config "$line"
        fi
        prev=$line
        continue
      fi
      if [ "$line" = --additional-mcp-config ]; then
        add_mcp=1
        continue
      fi
      if [ -n "$alt" ] && [ "$prev" = --settings ]; then
        line=$alt
      fi
      prev=$line
      set -- "$@" "$line"
    done < "$file"
    # MS2.3: the guard (in the hooks settings these lines name) knows this agent by its terminal session, as Coral
    # does, so a typed agent can lead a mission with its edits held. Set only here, with Coral's hooks.
    if [ -z "${CORAL_GUARD_AGENT-}" ]; then
      case ${CORAL_TERMINAL_TAB-} in
        '' | *[!A-Za-z0-9-]*) ;;
        *) CORAL_GUARD_AGENT=$CORAL_TERMINAL_TAB; export CORAL_GUARD_AGENT ;;
      esac
    fi
    # The added lines go first: move the person's own arguments behind them.
    while [ "$count" -gt 0 ]; do
      set -- "$@" "$1"
      shift
      count=$((count - 1))
    done
  fi
fi
exec "$real" "$@"
