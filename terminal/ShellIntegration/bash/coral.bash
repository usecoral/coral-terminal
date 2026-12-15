# Coral Terminal shell integration for bash (3.2, the one in macOS, and later). Written for Coral Terminal from
# the public specs (OSC 133 semantic prompts, the OSC 7 working folder convention, the bash manual).
#
# coral-pty-host starts bash as `bash --init-file <this file>`: an interactive shell, not a login shell, because
# a login shell ignores --init-file. So this file first reads what a login shell reads, then installs the hooks.
# A bash started from this one reads the user's files as usual and gets none of this: --init-file, the DEBUG
# trap, PROMPT_COMMAND and these functions don't pass to children.
#
# Marks every prompt and command in the output: OSC 133 A (prompt starts), B (prompt ends, input starts),
# C (the command's output starts) and D;<exit code> (it finished; only after a command ran), and reports the
# current folder with OSC 7 at each prompt. The marks go around the user's own PS1 inside \[ \], so they take
# no width and any theme keeps working.
#
# How: PROMPT_COMMAND runs _coral_ti_prompt_start first (D, OSC 7) and _coral_ti_prompt_end last (PS1 marks),
# and a DEBUG trap prints C before the first command after a prompt. When the user's config loaded bash-preexec,
# its precmd and preexec hooks do the same instead, so the two never fight over the trap. Everything copes with
# `set -u` and `set -e` in the user's files.

# T1.9: for command suggestions, each command's text and folder, its exit code, and the shell's setup at each prompt
# go to Coral in a private OSC (6973) signed with this shell's key, taken out of the environment here before
# anything else runs, so nothing a program prints can pass for them. The command comes from `history 1`, so one bash
# didn't add to its history (a leading space with HISTCONTROL=ignorespace) is never sent.

_coral_ti_key=${CORAL_TERMINAL_SHELL_KEY-}
unset CORAL_TERMINAL_SHELL_KEY
_coral_ti_histnum=

# Functions first, before the user's files can define aliases that would change how they parse.

_coral_ti_ran=0
_coral_ti_at_prompt=0
_coral_ti_status=0
_coral_ti_trap_seen=0
_coral_ti_user_trap=
_coral_ti_trap=
_coral_ti_a='\[\e]133;A\e\\\]'
_coral_ti_b='\[\e]133;B\e\\\]'
# The agent launchers (T3.5): bin/ next to this file's folder.
_coral_ti_bin=${BASH_SOURCE[0]%/*}
_coral_ti_bin=${_coral_ti_bin%/*}/bin

# A prompt starts: D for the command that just finished, then OSC 7. Keeps $? for whatever runs next.
_coral_ti_prompt_start() {
  _coral_ti_status=$?
  _coral_ti_at_prompt=0
  if [ "$_coral_ti_ran" = 1 ]; then
    _coral_ti_ran=0
    builtin printf '\033]133;D;%s\033\\' "$_coral_ti_status"
    _coral_ti_report f "x=$_coral_ti_status"
  fi
  _coral_ti_report_folder
  _coral_ti_setup
  [ "$_coral_ti_al_handled" = 1 ] || _coral_ti_al_handler
  _coral_ti_al_check
  _coral_ti_return
}

# T1.9: the shell's setup for Coral, at each prompt.
_coral_ti_setup() {
  [ -n "$_coral_ti_key" ] || return 0
  local as=
  [ -n "${BLE_VERSION-}" ] && as=ble.sh
  _coral_ti_report r shell=bash "d=${PWD-}" "hist=${HISTFILE-}" "as=$as" km=main
}

# T1.9: one signed report to Coral: a kind, then name=value fields, each value percent-encoded.
_coral_ti_report() {
  [ -n "$_coral_ti_key" ] || return 0
  local kind=$1 field out= value
  shift
  for field in "$@"; do
    value=${field#*=}
    case $value in
      *[$'\001'-$'\037'$'\177'%\;]*) value=$(_coral_ti_encode "$value") ;;
    esac
    out="$out;${field%%=*}=$value"
  done
  builtin printf '\033]6973;%s;%s%s\033\\' "$_coral_ti_key" "$kind" "$out"
}

# Run only in a subshell, like _coral_ti_encode_folder: percent-encodes control bytes, %, ; and DEL.
_coral_ti_encode() {
  LC_ALL=C
  local text=$1 encoded= c n i=0
  while [ "$i" -lt "${#text}" ]; do
    c=${text:$i:1}
    case $c in
      [$'\001'-$'\037'$'\177'%\;])
        builtin printf -v n '%d' "'$c"
        builtin printf -v c '%%%02X' "$n"
        ;;
    esac
    encoded=$encoded$c
    i=$((i + 1))
  done
  builtin printf '%s' "$encoded"
}

# T1.9: the command that starts, from bash's own history: only when this command added an entry.
_coral_ti_report_command() {
  [ -n "$_coral_ti_key" ] || return 0
  local entry number
  entry=$(HISTTIMEFORMAT= builtin history 1 2>/dev/null) || return 0
  number=${entry#"${entry%%[![:space:]]*}"}
  number=${number%%[!0-9]*}
  [ -n "$number" ] && [ "$number" != "$_coral_ti_histnum" ] || return 0
  _coral_ti_histnum=$number
  entry=${entry#*[0-9]}
  entry=${entry#"${entry%%[!0-9]*}"}
  entry=${entry#  }
  case $entry in
    '' | [[:space:]]*) return 0 ;;
  esac
  _coral_ti_report c "d=${PWD-}" "t=$entry"
}

# Last in PROMPT_COMMAND: puts the hooks back if something moved them, marks PS1 (again, if a hook rebuilt it),
# and arms the DEBUG trap for the next command. It has the trace attribute (set below): a trap set inside a
# function without it is undone when the function returns.
_coral_ti_prompt_end() {
  _coral_ti_fix_prompt_command
  # The trap sees _coral_ti_prompt_start at every prompt; if it didn't, something replaced it.
  if [ "$_coral_ti_trap_seen" != 1 ]; then
    _coral_ti_make_trap "$(trap -p DEBUG)"
    trap -- "$_coral_ti_trap" DEBUG
  fi
  _coral_ti_trap_seen=0
  _coral_ti_mark
  _coral_ti_agent_path
  _coral_ti_at_prompt=1
  _coral_ti_return
}
declare -ft _coral_ti_prompt_end

# Gives back the status the prompt started with, so PS1 and the user's prompt commands see the command's $?.
# Under `set -e` a failing status would end the shell, so then it's 0 (a failing command would have ended it
# already).
_coral_ti_return() {
  case $- in
    *e*) return 0 ;;
  esac
  return "$_coral_ti_status"
}

_coral_ti_mark() {
  case ${PS1-} in
    "$_coral_ti_a"*"$_coral_ti_b") ;;
    *)
      _coral_ti_unmark
      PS1=$_coral_ti_a$PS1$_coral_ti_b
      ;;
  esac
}

_coral_ti_unmark() {
  PS1=${PS1-}
  PS1=${PS1//"$_coral_ti_a"/}
  PS1=${PS1//"$_coral_ti_b"/}
}

# A command starts: C. The command sees the user's PS1 without the marks, so a child shell that inherits an
# exported PS1 prints none.
_coral_ti_command_start() {
  _coral_ti_at_prompt=0
  _coral_ti_ran=1
  _coral_ti_unmark
  builtin printf '\033]133;C\033\\'
  _coral_ti_report_command
}

# The DEBUG trap: C before the first command after a prompt. It also fires for each command in PROMPT_COMMAND
# (and on an empty Enter the first of those comes right after a prompt), for completion functions and, in
# bash 4 and later, for `bind -x` widgets; none of those are commands, so none prints C.
_coral_ti_debug() {
  # With `set -T` the trap also fires inside functions: never for ours.
  case ${FUNCNAME[1]-} in
    _coral_ti_*) return 0 ;;
  esac
  case $BASH_COMMAND in
    _coral_ti_prompt_start)
      _coral_ti_trap_seen=1
      return 0
      ;;
    _coral_ti_prompt_end) return 0 ;;
  esac
  if [ "$_coral_ti_at_prompt" = 1 ] && [ -z "${COMP_LINE:-}${READLINE_LINE:-}${READLINE_POINT:-}" ]; then
    _coral_ti_command_start
  fi
  return 0
}

# Builds our trap from `trap -p DEBUG` output: the user's own DEBUG trap if they have one, then ours. The user's
# trap is skipped for our prompt commands and inside our functions, so a preexec of theirs never mistakes one of
# them for a command; otherwise it sees $? and $_ as it would alone.
_coral_ti_make_trap() {
  local current=${1-} q="'\\''"
  current=${current#trap -- \'}
  current=${current%\' DEBUG}
  current=${current//"$q"/\'}
  if [ "$current" != "$_coral_ti_trap" ]; then
    _coral_ti_user_trap=$current
  fi
  if [ -n "$_coral_ti_user_trap" ]; then
    _coral_ti_trap="case \${FUNCNAME[0]-}/\$BASH_COMMAND in
  _coral_ti_*/* | */_coral_ti_prompt_start | */_coral_ti_prompt_end) ;;
  *)
$_coral_ti_user_trap
;;
esac
_coral_ti_debug \"\$_\""
  else
    _coral_ti_trap='_coral_ti_debug "$_"'
  fi
}

# Keeps PROMPT_COMMAND as: _coral_ti_prompt_start, the user's commands, _coral_ti_prompt_end, one per line (a
# user's command may end in `;` or `&`). A command added before or after ours since gets moved inside; the one
# prompt where it ran outside may show a stray C. A PROMPT_COMMAND array (bash 5.1 runs every element) is
# joined into one string first.
_coral_ti_fix_prompt_command() {
  local nl='
' user
  # (Not ${#PROMPT_COMMAND[@]}: bash 3.2 calls that unbound under `set -u`.)
  if [ -n "${PROMPT_COMMAND[1]+set}" ]; then
    local IFS=$nl
    user="${PROMPT_COMMAND[*]}"
    unset PROMPT_COMMAND
    PROMPT_COMMAND=$user
  fi
  user=${PROMPT_COMMAND-}
  case $user in
    "_coral_ti_prompt_start$nl"*"${nl}_coral_ti_prompt_end") return 0 ;;
  esac
  user=${user//"_coral_ti_prompt_start$nl"/}
  user=${user//"_coral_ti_prompt_start"/}
  user=${user//"${nl}_coral_ti_prompt_end"/}
  user=${user//"_coral_ti_prompt_end"/}
  PROMPT_COMMAND="_coral_ti_prompt_start$nl${user:+$user$nl}_coral_ti_prompt_end"
}

# With bash-preexec: its hooks get $? right, and it already tells commands apart from everything else.
_coral_ti_bp_precmd_first() {
  _coral_ti_prompt_start
}

_coral_ti_bp_precmd_last() {
  _coral_ti_bp_order
  _coral_ti_mark
  _coral_ti_agent_path
}

_coral_ti_bp_preexec() {
  _coral_ti_command_start
}

# D first among the precmd hooks, the PS1 marks after any hook that rebuilds the prompt, C after every other
# preexec hook.
_coral_ti_bp_order() {
  local f
  local -a before after
  for f in ${precmd_functions[@]+"${precmd_functions[@]}"}; do
    case $f in
      _coral_ti_*) ;;
      *) before+=("$f") ;;
    esac
  done
  for f in ${preexec_functions[@]+"${preexec_functions[@]}"}; do
    case $f in
      _coral_ti_*) ;;
      *) after+=("$f") ;;
    esac
  done
  precmd_functions=(_coral_ti_bp_precmd_first ${before[@]+"${before[@]}"} _coral_ti_bp_precmd_last)
  preexec_functions=(${after[@]+"${after[@]}"} _coral_ti_bp_preexec)
}

# T3.5: while the app's agent hooks are on, the launchers in bin/ come first on PATH, so `claude`, `codex`,
# `copilot`, `opencode` and `pi` start with Coral's hooks; they run the real agent next on PATH. Put back first at every
# prompt, after a PATH manager's own hook (mise, asdf) moved its folders ahead. Off: taken out again. Setting PATH
# also clears bash's command hash.
_coral_ti_agent_path() {
  local p=":${PATH-}:"
  while :; do
    case $p in
      *":$_coral_ti_bin:"*) p=${p//":$_coral_ti_bin:"/:} ;;
      *) break ;;
    esac
  done
  p=${p#:}
  p=${p%:}
  if [ -n "${CORAL_TERMINAL_HOOKS-}" ] && [ -e "${CORAL_TERMINAL_HOOKS}/hooks-on" ] && [ -d "$_coral_ti_bin" ]; then
    p=$_coral_ti_bin${p:+:$p}
  fi
  if [ "$p" != "${PATH-}" ]; then PATH=$p; fi
}

# T2.14: the saved commands' aliases, as functions (so the words after one pass on). The app writes aliases.bash in
# the guard folder: three arrays, one entry per alias (its name, its project folder or "" for everywhere, its function
# body). At each prompt the file is read (a builtin read: no process starts) and compared with the text read last; a
# change empties the arrays and runs the new text. Then, when the file or the folder changed, the functions follow
# $PWD: the global ones, plus those of the deepest project the folder is in, a project's own winning over a global of
# the same name. A name the shell already has (`type` finds an alias, a function, a builtin, a keyword or a command)
# is never taken, and only functions Coral defined, still as Coral defined them, are ever removed. Only then does a
# subshell run (`declare -f`, to tell Coral's from the user's): never at a prompt where nothing changed.
_coral_ti_al_text=
_coral_ti_al_read=0
_coral_ti_al_pwd=
_coral_ti_al_names=()
_coral_ti_al_dirs=()
_coral_ti_al_bodies=()
# Each function Coral defined: its name, the body it was made from, and its text as `declare -f` prints it.
_coral_ti_al_mine=()
_coral_ti_al_from=()
_coral_ti_al_defs=()

_coral_ti_al_check() {
  local text= file="${CORAL_TERMINAL_HOOKS-}/aliases.bash"
  # Only the shell user's own file: a root shell that kept this environment never reads a user's file.
  if [ -n "${CORAL_TERMINAL_HOOKS-}" ] && [ -f "$file" ] && [ -O "$file" ]; then
    IFS= builtin read -r -d '' text < "$file" 2>/dev/null || :
  fi
  if [ "$_coral_ti_al_read" != 1 ] || [ "$text" != "$_coral_ti_al_text" ]; then
    _coral_ti_al_read=1
    _coral_ti_al_text=$text
    _coral_ti_al_names=()
    _coral_ti_al_dirs=()
    _coral_ti_al_bodies=()
    # A bad file defines less, never breaks the prompt. Its # lines are comments whatever the user set.
    local comments_were=1
    builtin shopt -q interactive_comments || comments_were=0
    builtin shopt -s interactive_comments
    builtin eval "$text" 2>/dev/null || :
    [ "$comments_were" = 1 ] || builtin shopt -u interactive_comments
    _coral_ti_al_pwd=
  fi
  if [ -z "$_coral_ti_al_pwd" ] || [ "${PWD-}" != "$_coral_ti_al_pwd" ]; then
    _coral_ti_al_sync
  fi
  return 0
}

# An alias saved while a prompt is up isn't a function yet at that prompt (the file is read when a prompt is drawn),
# so bash (4 and later; 3.2 has no such hook) finds no command by its name and calls this handler, in a subshell. It
# reads the file again and runs the alias if it is one now. Otherwise it does what would have happened without
# Coral: the user's own handler, kept when Coral installed this one, or bash's message and status 127.
_coral_ti_al_not_found() {
  _coral_ti_al_check
  local k=0
  while [ -n "${_coral_ti_al_mine[k]+set}" ]; do
    if [ "${_coral_ti_al_mine[k]}" = "$1" ]; then
      "$@"
      return
    fi
    k=$((k + 1))
  done
  if builtin declare -F _coral_ti_al_user_cnf >/dev/null 2>&1; then
    _coral_ti_al_user_cnf "$@"
    return
  fi
  builtin printf '%s: %s: command not found\n' "${0##*/}" "$1" >&2
  return 127
}

# At the first prompt (after the user's files): Coral's handler goes in, keeping theirs to fall back on. One they set
# later replaces Coral's, and then a new alias works from the next prompt, as before.
_coral_ti_al_handled=0
_coral_ti_al_handler() {
  _coral_ti_al_handled=1
  local def
  if def=$(builtin declare -f command_not_found_handle 2>/dev/null); then
    case $def in *_coral_ti_al_not_found*) return 0 ;; esac
    builtin eval "_coral_ti_al_user_cnf ${def#command_not_found_handle}" 2>/dev/null || :
  fi
  command_not_found_handle() { _coral_ti_al_not_found "$@"; }
}

# Sets _coral_ti_al_i to the index of $1 among the wanted names, or -1.
_coral_ti_al_find() {
  _coral_ti_al_i=0
  while [ -n "${want_names[_coral_ti_al_i]+set}" ]; do
    [ "${want_names[_coral_ti_al_i]}" = "$1" ] && return 0
    _coral_ti_al_i=$((_coral_ti_al_i + 1))
  done
  _coral_ti_al_i=-1
}

_coral_ti_al_sync() {
  _coral_ti_al_pwd=${PWD:-/}
  local d n body project= i=0 k pass aliases_were=0 def _coral_ti_al_i here
  # Coral keeps project folders with links resolved (/private/tmp, not /tmp): compare the resolved folder too.
  # Only when the folder changed, so the subshell is rare.
  here=$(builtin pwd -P 2>/dev/null) || here=$_coral_ti_al_pwd
  local -a want_names want_bodies keep_mine keep_from keep_defs
  # None of the user's aliases in what is parsed here: the bodies, and $(...), which bash 3.2 parses as it runs.
  builtin shopt -q expand_aliases && aliases_were=1
  builtin shopt -u expand_aliases
  # (Counted by walking: bash 3.2 calls an empty array's ${#a[@]} unbound under `set -u`.)
  while [ -n "${_coral_ti_al_names[i]+set}" ]; do
    d=${_coral_ti_al_dirs[i]-}
    if [ -n "$d" ] && [ "${#d}" -gt "${#project}" ]; then
      case $_coral_ti_al_pwd in
        "$d" | "$d"/*) project=$d ;;
        *) case $here in "$d" | "$d"/*) project=$d ;; esac ;;
      esac
    fi
    i=$((i + 1))
  done
  for pass in global project; do
    i=0
    while [ -n "${_coral_ti_al_names[i]+set}" ]; do
      d=${_coral_ti_al_dirs[i]-}
      if { [ "$pass" = global ] && [ -z "$d" ]; } || { [ "$pass" = project ] && [ -n "$project" ] && [ "$d" = "$project" ]; }; then
        _coral_ti_al_find "${_coral_ti_al_names[i]}"
        [ "$_coral_ti_al_i" -ge 0 ] || _coral_ti_al_i=${#want_names[@]}
        want_names[_coral_ti_al_i]=${_coral_ti_al_names[i]}
        want_bodies[_coral_ti_al_i]=${_coral_ti_al_bodies[i]-}
      fi
      i=$((i + 1))
    done
  done
  k=0
  while [ -n "${_coral_ti_al_mine[k]+set}" ]; do
    n=${_coral_ti_al_mine[k]}
    _coral_ti_al_find "$n"
    body=
    [ "$_coral_ti_al_i" -ge 0 ] && body=${want_bodies[_coral_ti_al_i]}
    if [ "$_coral_ti_al_i" -ge 0 ] && [ "$body" = "${_coral_ti_al_from[k]}" ]; then
      keep_mine[${#keep_mine[@]}]=$n
      keep_from[${#keep_from[@]}]=${_coral_ti_al_from[k]}
      keep_defs[${#keep_defs[@]}]=${_coral_ti_al_defs[k]}
    else
      # Removed only while it is still Coral's: a function of the user's by that name stays.
      def=$(builtin declare -f -- "$n" 2>/dev/null) || :
      if [ "$def" = "${_coral_ti_al_defs[k]}" ]; then builtin unset -f -- "$n"; fi
    fi
    k=$((k + 1))
  done
  i=0
  while [ -n "${want_names[i]+set}" ]; do
    n=${want_names[i]}
    i=$((i + 1))
    case $n in
      [!A-Za-z_]* | *[!A-Za-z0-9_.-]*) continue ;;
    esac
    k=0
    while [ -n "${keep_mine[k]+set}" ] && [ "${keep_mine[k]}" != "$n" ]; do k=$((k + 1)); done
    [ -n "${keep_mine[k]+set}" ] && continue
    if builtin type -- "$n" >/dev/null 2>&1; then continue; fi
    builtin eval "function $n {
${want_bodies[i - 1]}
}" 2>/dev/null || continue
    def=$(builtin declare -f -- "$n" 2>/dev/null) || continue
    keep_mine[${#keep_mine[@]}]=$n
    keep_from[${#keep_from[@]}]=${want_bodies[i - 1]}
    keep_defs[${#keep_defs[@]}]=$def
  done
  if [ "$aliases_were" = 1 ]; then builtin shopt -s expand_aliases; fi
  _coral_ti_al_mine=(${keep_mine[@]+"${keep_mine[@]}"})
  _coral_ti_al_from=(${keep_from[@]+"${keep_from[@]}"})
  _coral_ti_al_defs=(${keep_defs[@]+"${keep_defs[@]}"})
  return 0
}

# OSC 7: file://<host><folder>, every byte outside the RFC 3986 unreserved set and "/" percent-encoded. A folder
# that needs encoding is encoded in a subshell: walking it byte by byte needs LC_ALL=C, and setting that in this
# shell, even as a local, would reset the locale readline uses for the line being typed.
_coral_ti_report_folder() {
  local folder=${PWD-} encoded=
  case $folder in
    *[!A-Za-z0-9._~/-]*) encoded=$(_coral_ti_encode_folder "$folder") ;;
    *) encoded=$folder ;;
  esac
  builtin printf '\033]7;file://%s%s\033\\' "${HOSTNAME-}" "$encoded"
}

# Run only in a subshell (see above).
_coral_ti_encode_folder() {
  LC_ALL=C
  local folder=$1 encoded= c n i=0
  while [ "$i" -lt "${#folder}" ]; do
    c=${folder:$i:1}
    case $c in
      [A-Za-z0-9._~/-]) encoded=$encoded$c ;;
      *)
        builtin printf -v n '%d' "'$c"
        # Bytes past 127 come back negative where char is signed.
        if [ "$n" -lt 0 ]; then n=$((n + 256)); fi
        builtin printf -v c '%%%02X' "$n"
        encoded=$encoded$c
        ;;
    esac
    i=$((i + 1))
  done
  builtin printf '%s' "$encoded"
}

# What a login shell reads, in its order: /etc/profile, then the first of ~/.bash_profile, ~/.bash_login and
# ~/.profile that is there and readable.
if [ -r /etc/profile ]; then
  . /etc/profile
fi
if [ -r ~/.bash_profile ]; then
  . ~/.bash_profile
elif [ -r ~/.bash_login ]; then
  . ~/.bash_login
elif [ -r ~/.profile ]; then
  . ~/.profile
fi

# The user's config has run: install the hooks. The trap is set here at the top level, where it stays.
# T5.18 FE5: Coral's editor (the pane on the right), only when the user's config set neither EDITOR nor VISUAL and
# Settings has it on.
# edit-on holds a path to it with no space (callers split EDITOR at spaces).
if [ -z "${EDITOR-}" ] && [ -z "${VISUAL-}" ] && [ -n "${CORAL_TERMINAL_HOOKS-}" ] && [ -f "$CORAL_TERMINAL_HOOKS/edit-on" ]; then
  _coral_ed=$(< "$CORAL_TERMINAL_HOOKS/edit-on")
  case $_coral_ed in
    /*[[:space:]]*|'') ;;
    /*) [ -x "$_coral_ed" ] && export EDITOR="$_coral_ed" ;;
  esac
  unset _coral_ed
fi
if [ -n "${bash_preexec_imported:-}${__bp_imported:-}" ]; then
  _coral_ti_bp_order
else
  _coral_ti_make_trap "$(trap -p DEBUG)"
  trap -- "$_coral_ti_trap" DEBUG
  _coral_ti_fix_prompt_command
fi
