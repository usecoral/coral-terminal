# Coral Terminal shell integration for zsh: the hooks. Written for Coral Terminal from the public specs (OSC 133
# semantic prompts, the OSC 7 working folder convention, the zsh manual).
#
# Marks every prompt and command in the output: OSC 133 A (prompt starts), B (prompt ends, input starts),
# C (the command's output starts) and D;<exit code> (it finished; only after a command ran), and reports the
# current folder with OSC 7 at each prompt and after each cd. The marks go around the user's own PS1 inside
# %{ %}, so they take no width and any theme keeps working.
#
# T1.9: for command suggestions, each command's text and folder, its exit code, and the shell's setup at each prompt
# go to Coral in a private OSC (6973) signed with this shell's key (.zshenv took it out of the environment), so
# nothing a program prints can pass for them. A command typed with a leading space is never sent. While the app's
# "Grey text from: Coral" choice is on, zsh-autosuggestions is paused in this shell (never in the user's files).
#
# Order: the hooks install at the first prompt, after the user's config ran, and keep themselves at the ends
# of the hook arrays: D prints before any other prompt hook writes, the PS1 marks go on after any hook that
# rebuilds the prompt, and C prints after every other preexec hook.

(( ${+_coral_ti_loaded} )) && return 0
typeset -g _coral_ti_loaded=1
typeset -gi _coral_ti_ran=0 _coral_ti_installed=0
typeset -g _coral_ti_a=$'%{\e]133;A\e\\%}' _coral_ti_b=$'%{\e]133;B\e\\%}'
# Around RPROMPT: a right prompt, so the line Coral reads from the screen ends before it.
typeset -g _coral_ti_r=$'%{\e]133;P;k=r\e\\%}'
typeset -gi _coral_ti_as_paused=0
typeset -g _coral_ti_keymap=main
typeset -ga precmd_functions preexec_functions chpwd_functions
# The agent launchers (T3.5), next to this script's folder; .zshenv sets _coral_ti_dir before it sources this.
typeset -g _coral_ti_bin="${_coral_ti_dir:h}/bin"

# D for the command that just finished. First among the precmd hooks.
_coral_ti_precmd_first() {
  local -i s=$?
  if (( _coral_ti_ran )); then
    _coral_ti_ran=0
    builtin print -rn -- $'\e]133;D;'"${s}"$'\e\\'
    _coral_ti_report f "x=${s}"
  fi
  return $s
}

# OSC 7 and the PS1 marks. Last among the precmd hooks.
_coral_ti_precmd_last() {
  local -i s=$?
  emulate -L zsh
  _coral_ti_order
  _coral_ti_report_folder
  _coral_ti_agent_path
  _coral_ti_al_check
  if [[ $PS1 != ${_coral_ti_a}*${_coral_ti_b} ]]; then
    _coral_ti_unmark
    PS1="${_coral_ti_a}${PS1}${_coral_ti_b}"
  fi
  if [[ -n $RPROMPT && $RPROMPT != ${_coral_ti_r}*${_coral_ti_b} ]]; then
    RPROMPT="${RPROMPT//${_coral_ti_r}/}"
    RPROMPT="${_coral_ti_r}${RPROMPT//${_coral_ti_b}/}${_coral_ti_b}"
  fi
  _coral_ti_setup
  return $s
}

# T1.9: the shell's setup for Coral, at each prompt (plugin managers can load zsh-autosuggestions late).
_coral_ti_setup() {
  [[ -n $_coral_ti_key ]] || return 0
  local as=""
  if (( ${+functions[_zsh_autosuggest_start]} )); then
    as=zsh-autosuggestions
    if [[ -n ${CORAL_TERMINAL_HOOKS-} && -e ${CORAL_TERMINAL_HOOKS}/suggest-coral ]]; then
      if (( ! ${+_ZSH_AUTOSUGGEST_DISABLED} )); then
        typeset -g _ZSH_AUTOSUGGEST_DISABLED
        _coral_ti_as_paused=1
      fi
    elif (( _coral_ti_as_paused )); then
      unset _ZSH_AUTOSUGGEST_DISABLED
      _coral_ti_as_paused=0
    fi
  fi
  _coral_ti_tab_setup
  _coral_ti_keymap=main
  _coral_ti_report r shell=zsh "d=${PWD}" "hist=${HISTFILE-}" "as=${as}" km=main
}

# T1.9: one signed report to Coral: a kind, then name=value fields, each value percent-encoded.
_coral_ti_report() {
  [[ -n $_coral_ti_key ]] || return 0
  emulate -L zsh
  local kind=$1 field out="" REPLY
  shift
  for field in "$@"; do
    _coral_ti_encode "${field#*=}"
    out+=";${field%%=*}=${REPLY}"
  done
  builtin print -rn -- $'\e]6973;'"${_coral_ti_key};${kind}${out}"$'\e\\'
}

# Percent-encodes control bytes, %, ; and DEL: nothing else can end or split the OSC. Sets REPLY, so no subshell
# runs per field. Whole-string replacements, not a loop over characters: a Tab list's report can run to tens of
# kilobytes.
_coral_ti_encode() {
  emulate -L zsh
  local text=$1 c
  local -i i
  if [[ $text != *[$'\x01'-$'\x1f'$'\x7f'%\;]* ]]; then
    REPLY=$text
    return 0
  fi
  text="${text//\%/%25}"
  text="${text//\;/%3B}"
  for i in {1..31} 127; do
    c="${(#)i}"
    [[ $text == *"$c"* ]] && text="${text//"$c"/%${(l:2::0:)$(( [##16] i ))}}"
  done
  REPLY=$text
}

# T1.9: vi command mode says so, so no grey text shows there.
_coral_ti_keymap_select() {
  local km=main
  [[ $KEYMAP == vicmd ]] && km=vicmd
  [[ $km == $_coral_ti_keymap ]] && return 0
  _coral_ti_keymap=$km
  _coral_ti_report r "km=${km}"
}

# T1.9 (AC3): Tab shows zsh's own completion in Coral's list. Tab runs zsh's completion as usual, with compadd wrapped
# so each choice is kept (its word, its one line, and the options it came with) instead of added; the choices go to
# Coral in a `t` report. One choice goes in straight away; none runs the Tab zsh had, so expansion and its messages
# stay. Coral sends the pick back as typed keys (ESC [ 6973 ; <list> ; <n> ~, written by the host only while this
# list's prompt shows), and _coral_ti_pick adds that one choice again with its own options, so zsh does the quoting
# and the ending (a space, a slash), as fzf-tab does. Left alone when Tab was already rebound (fzf-tab,
# zsh-autocomplete, a custom ^I), when compinit never ran, and while `choices-off` is in the guard folder.
typeset -gi _coral_ti_list=0 _coral_ti_index=0
typeset -ga _coral_ti_words _coral_ti_shows _coral_ti_opts _coral_ti_kinds
typeset -g _coral_ti_mode="" _coral_ti_at="" _coral_ti_tab_was="" _coral_ti_tab_on=""
# More choices than this, or longer text: zsh lists them itself. Encoding can triple the text, and the host takes a
# report of up to 64 KB.
typeset -gi _coral_ti_most=300 _coral_ti_bytes=20000
# The Tab widgets Coral's list stands in for. Anything else on ^I is the user's own.
typeset -ga _coral_ti_tab_stock=(expand-or-complete complete-word menu-complete menu-expand-or-complete
  expand-or-complete-prefix)

# compadd while a Tab list is read: keeps the matches it would add and adds none (an empty stand-in tells zsh
# something matched, so it neither beeps nor says "no matches").
_coral_ti_compadd() {
  local -A apre hpre dscrs _oad
  local -a isfile _opts __
  zparseopts -a _opts P:=apre p:=hpre d:=dscrs X+:=__ O:=_oad A:=_oad D:=_oad f=isfile \
    i: S: s: I: x:=__ r: R: W: F: M+: E: q e Q n U C J:=__ V:=__ a=__ l=__ k=__ o::=__ 1=__ 2=__
  if (( $#_oad )) || [[ $_coral_ti_mode != read ]]; then
    builtin compadd "$@"
    return
  fi
  local -a hits shows
  (( $#dscrs == 1 )) && shows=("${(@P)${(v)dscrs}}")
  builtin compadd -A hits -D shows "$@"
  local -i ret=$? i
  (( $#hits )) || return $ret
  _opts+=("${(@kv)apre}" "${(@kv)hpre}" $isfile)
  local saved="${IPREFIX}"$'\2'"${PREFIX}"$'\2'"${SUFFIX}"$'\2'"${ISUFFIX}"$'\2'"${(pj:\1:)_opts}" kind="" dir=""
  # The folder the files are in, for marking folders; ~ only, never other expansions of what was typed.
  if [[ -n $isfile ]]; then
    dir="${(Q)${:-$IPREFIX${hpre[-p]-}}}"
    [[ $dir == '~/'* ]] && dir="${HOME}/${dir#\~/}"
  fi
  for (( i = 1; i <= $#hits; i++ )); do
    kind=-
    if [[ -n $isfile ]]; then
      kind=f
      [[ -d ${dir}${(Q)hits[i]} ]] && kind=d
    fi
    _coral_ti_words+=("${hits[i]}")
    _coral_ti_shows+=("${shows[i]-}")
    _coral_ti_opts+=("$saved")
    _coral_ti_kinds+=("$kind")
  done
  builtin compadd -U -qS '' -R _coral_ti_nospace ''
}

_coral_ti_nospace() {
  [[ $LBUFFER[-1] == ' ' ]] && LBUFFER[-1]=''
}

# The completion widget. Reading: zsh's own completion with the compadd above, listing and inserting nothing.
# Adding: the one picked choice, as its first compadd had it. The words were read as they go in (quoted), so -Q.
_coral_ti_complete() {
  if [[ $_coral_ti_mode == prefix ]]; then
    # Every choice again, for zsh to put in what they all start with (its own Tab does the same first).
    local -a saved opts
    local -i i
    for (( i = 1; i <= $#_coral_ti_words; i++ )); do
      saved=("${(@ps:\2:)_coral_ti_opts[i]}")
      IPREFIX=$saved[1] PREFIX=$saved[2] SUFFIX=$saved[3] ISUFFIX=$saved[4]
      opts=("${(@ps:\1:)saved[5]}")
      [[ -z $opts[1] ]] && opts=()
      builtin compadd "${opts[@]:--Q}" -Q -- "$_coral_ti_words[i]"
    done
    compstate[insert]=unambiguous
    compstate[list]=''
    return
  fi
  if [[ $_coral_ti_mode == add ]]; then
    local -a saved=("${(@ps:\2:)_coral_ti_opts[_coral_ti_index]}") opts
    IPREFIX=$saved[1] PREFIX=$saved[2] SUFFIX=$saved[3] ISUFFIX=$saved[4]
    opts=("${(@ps:\1:)saved[5]}")
    [[ -z $opts[1] ]] && opts=()
    builtin compadd "${opts[@]:--Q}" -Q -- "$_coral_ti_words[_coral_ti_index]"
    return
  fi
  local had_compadd=${functions[compadd]-}
  # Grouped options fold their lines into one row zsh draws; one line each is what the list shows.
  local -a grouped
  zstyle -g grouped ':completion:*' list-grouped
  zstyle ':completion:*' list-grouped false
  functions[compadd]=$functions[_coral_ti_compadd]
  local -i ret=0
  {
    # A wide screen, so _describe keeps every line (fzf-tab does the same).
    COLUMNS=500 _main_complete "$@"
    ret=$?
  } always {
    # Put back even when ^C stops a slow completion, or the user's next completion would add nothing.
    if [[ -n $had_compadd ]]; then functions[compadd]=$had_compadd; else unfunction compadd; fi
    if (( $#grouped )); then zstyle ':completion:*' list-grouped "${grouped[@]}"; else zstyle -d ':completion:*' list-grouped; fi
  }
  compstate[insert]=''
  compstate[list]=''
  return $ret
}

# Reads what zsh's completion offers at the cursor into the _coral_ti_ arrays.
_coral_ti_read() {
  _coral_ti_words=() _coral_ti_shows=() _coral_ti_opts=() _coral_ti_kinds=()
  {
    _coral_ti_mode=read
    zle _coral_ti_complete_widget
  } always {
    _coral_ti_mode=""
  }
}

# Tab.
_coral_ti_tab() {
  _coral_ti_read
  if (( $#_coral_ti_words > 1 )); then
    # What every choice starts with goes in first, as zsh's own Tab does; then the choices for the longer word.
    local before="${CURSOR}"$'\0'"${BUFFER}"
    {
      _coral_ti_mode=prefix
      zle _coral_ti_complete_widget
    } always {
      _coral_ti_mode=""
    }
    [[ "${CURSOR}"$'\0'"${BUFFER}" == $before ]] || _coral_ti_read
  fi
  local -i n=$#_coral_ti_words
  if (( n == 0 )); then
    zle "${_coral_ti_tab_was:-expand-or-complete}"
    return
  fi
  if (( n == 1 )); then
    _coral_ti_add 1
    return
  fi
  local us=$'\x1f'
  local words="${(pj:$us:)_coral_ti_words}" shows="${(pj:$us:)_coral_ti_shows}"
  # A word or line holding the separator itself (a file named so) would shift the list: zsh lists those.
  if (( n > _coral_ti_most )) || ! _coral_ti_fits "$words" "$shows" \
     || (( ${_coral_ti_words[(I)*$us*]} || ${_coral_ti_shows[(I)*$us*]} )); then
    zle "${_coral_ti_tab_was:-expand-or-complete}"
    return
  fi
  (( _coral_ti_list++ ))
  _coral_ti_at="${CURSOR}"$'\0'"${BUFFER}"
  # The line as it is now goes out before its list: zle draws only after this widget, or once it has read what was
  # typed ahead, and a line that changes after its list makes the host drop the pick.
  zle -R
  _coral_ti_report t "n=${_coral_ti_list}" "w=${words}" "s=${shows}" "k=${(j::)_coral_ti_kinds}"
}

# True when the two texts together are short enough to send, in bytes.
_coral_ti_fits() {
  setopt local_options no_multibyte
  (( ${#1} + ${#2} <= _coral_ti_bytes ))
}

_coral_ti_add() {
  _coral_ti_index=$1
  {
    _coral_ti_mode=add
    zle _coral_ti_complete_widget
  } always {
    _coral_ti_mode=""
    _coral_ti_at=""
  }
}

# Coral's pick: the rest of ESC [ 6973 ; <list> ; <n> ~. A list that isn't the latest, or a line that changed since,
# picks nothing.
_coral_ti_pick() {
  local key text=""
  while read -k 1 key && [[ $key == [0-9\;] ]] && (( $#text < 24 )); do
    text+=$key
  done
  [[ $key == '~' && $text == <1->\;<-> ]] || return 0
  local -i list=${text%%;*} index=${text#*;}
  (( list == _coral_ti_list && index <= $#_coral_ti_words )) || return 0
  [[ -n $_coral_ti_at && $_coral_ti_at == "${CURSOR}"$'\0'"${BUFFER}" ]] || return 0
  if (( index == 0 )); then
    # Coral couldn't show the list: zsh's own Tab, as if Coral weren't there.
    _coral_ti_at=""
    zle "${_coral_ti_tab_was:-expand-or-complete}"
    return
  fi
  _coral_ti_add $index
}

# At the first prompt and whenever the setting changes: Tab is Coral's while it was zsh's stock Tab and the setting is
# on; off again, it goes back to what it was, unless something rebound it meanwhile.
_coral_ti_tab_setup() {
  [[ -n $_coral_ti_key ]] || return 0
  local want=on
  [[ -n ${CORAL_TERMINAL_HOOKS-} && -e ${CORAL_TERMINAL_HOOKS}/choices-off ]] && want=off
  (( ${+functions[_main_complete]} )) || want=off
  [[ $want == $_coral_ti_tab_on ]] && return 0
  local now=${${(z)"$(builtin bindkey -M main '^I')"}[2]}
  if [[ $want == on ]]; then
    (( ${_coral_ti_tab_stock[(Ie)$now]} )) || { _coral_ti_tab_on=$want; return 0; }
    _coral_ti_tab_was=$now
    zle -C _coral_ti_complete_widget complete-word _coral_ti_complete
    zle -N _coral_ti_tab
    zle -N _coral_ti_pick
    builtin bindkey -M main '^I' _coral_ti_tab
    builtin bindkey -M main $'\e[6973;' _coral_ti_pick
  elif [[ $now == _coral_ti_tab ]]; then
    builtin bindkey -M main '^I' "${_coral_ti_tab_was:-expand-or-complete}"
  fi
  _coral_ti_tab_on=$want
}

# C as the command starts. Last among the preexec hooks. The command sees the user's PS1 without the marks,
# so a child shell that inherits an exported PS1 prints none.
_coral_ti_preexec() {
  emulate -L zsh
  _coral_ti_ran=1
  _coral_ti_unmark
  builtin print -rn -- $'\e]133;C\e\\'
  # As typed ($1). A leading space keeps it out of Coral's history, as HIST_IGNORE_SPACE does out of zsh's.
  # So is one the user's HISTORY_IGNORE keeps out of zsh's.
  [[ $1 == [[:space:]]* || -z $1 ]] && return 0
  [[ -n ${HISTORY_IGNORE-} && $1 == ${~HISTORY_IGNORE} ]] && return 0
  _coral_ti_report c "d=${PWD}" "t=${1}"
}

# Only when stdout is the terminal: a cd inside $(...) must not put the escape bytes in what it captures.
_coral_ti_chpwd() {
  # T2.14: a cd typed at the prompt (`cd app && dev`) brings the folder's aliases at once; a cd inside a function or
  # a subshell (a project alias's own) waits for the prompt, so no function is swapped while one runs.
  (( $#funcstack == 1 && ! ZSH_SUBSHELL )) && _coral_ti_al_sync
  [[ -t 1 ]] || return 0
  _coral_ti_report_folder
}

# T2.14: the saved commands' aliases, as functions (so the words after one pass on). The app writes aliases.zsh in the
# guard folder: three arrays, one entry per alias (its name, its project folder or "" for everywhere, its function
# body). At each prompt the file is read (a builtin read: no process starts) and compared with the text read last;
# a change empties the arrays and runs the new text. Then, when the file or the folder changed, the functions follow
# $PWD: the global ones, plus those of the deepest project the folder is in, a project's own winning over a global of
# the same name. A name the shell already has (an alias, a function, a builtin, a reserved word, a command on PATH)
# is never taken, and only functions Coral defined, still as Coral defined them, are ever removed. Nothing goes in
# the user's files.
typeset -g _coral_ti_al_text="" _coral_ti_al_pwd=""
typeset -gi _coral_ti_al_read=0
typeset -ga _coral_ti_al_names _coral_ti_al_dirs _coral_ti_al_bodies
# Each function Coral defined: name -> its text as zsh keeps it, and name -> the body it was made from.
typeset -gA _coral_ti_al_mine _coral_ti_al_from

_coral_ti_al_check() {
  # The file starts with a comment line.
  setopt local_options interactive_comments
  local text="" file="${CORAL_TERMINAL_HOOKS-}/aliases.zsh"
  # Only the shell user's own file: a root shell that kept this environment never reads a user's file.
  if [[ -n ${CORAL_TERMINAL_HOOKS-} && -f $file && -O $file ]]; then
    IFS= builtin read -r -d '' text < "$file" 2>/dev/null
  fi
  if (( ! _coral_ti_al_read )) || [[ $text != "$_coral_ti_al_text" ]]; then
    _coral_ti_al_read=1
    _coral_ti_al_text=$text
    _coral_ti_al_names=() _coral_ti_al_dirs=() _coral_ti_al_bodies=()
    # A bad file defines less, never breaks the prompt.
    { builtin eval "$text" } 2>/dev/null
    _coral_ti_al_pwd=""
  fi
  [[ -n $_coral_ti_al_pwd && $PWD == "$_coral_ti_al_pwd" ]] || _coral_ti_al_sync
}

_coral_ti_al_sync() {
  emulate -L zsh
  # The bodies are parsed with none of the user's aliases in them.
  setopt no_aliases
  _coral_ti_al_pwd=${PWD:-/}
  # Coral keeps project folders with links resolved (/private/tmp, not /tmp): compare the resolved folder too.
  local d n project="" here=${PWD:A}
  local -i i
  for d in $_coral_ti_al_dirs; do
    [[ ( $PWD == "$d" || $PWD == "$d"/* || $here == "$d" || $here == "$d"/* ) && $#d -gt $#project ]] && project=$d
  done
  local -A want
  for (( i = 1; i <= $#_coral_ti_al_names; i++ )); do
    [[ -z $_coral_ti_al_dirs[i] ]] && want[$_coral_ti_al_names[i]]=$_coral_ti_al_bodies[i]
  done
  if [[ -n $project ]]; then
    for (( i = 1; i <= $#_coral_ti_al_names; i++ )); do
      [[ $_coral_ti_al_dirs[i] == "$project" ]] && want[$_coral_ti_al_names[i]]=$_coral_ti_al_bodies[i]
    done
  fi
  for n in ${(k)_coral_ti_al_mine}; do
    if [[ ${functions[$n]-} != "$_coral_ti_al_mine[$n]" ]]; then
      # The user defined their own since: theirs stays, and is no longer Coral's.
      unset "_coral_ti_al_mine[$n]" "_coral_ti_al_from[$n]"
    elif [[ ${want[$n]-} != "$_coral_ti_al_from[$n]" ]]; then
      unfunction -- $n 2>/dev/null
      unset "_coral_ti_al_mine[$n]" "_coral_ti_al_from[$n]"
    fi
  done
  for n in ${(k)want}; do
    (( ${+_coral_ti_al_mine[$n]} )) && continue
    (( ${+aliases[$n]} || ${+galiases[$n]} || ${+functions[$n]} || ${+builtins[$n]} || ${+commands[$n]} \
      || ${reswords[(Ie)$n]} )) && continue
    functions[$n]=$want[$n] 2>/dev/null
    (( ${+functions[$n]} )) || continue
    _coral_ti_al_mine[$n]=$functions[$n]
    _coral_ti_al_from[$n]=$want[$n]
  done
}

# T2.14: an alias saved while a prompt is up isn't a function yet at that prompt (the file is read when a prompt is
# drawn), so zsh finds no command by its name and calls this handler, in the subshell it forked for the command. The
# handler reads the file again and runs the alias if it is one now. Otherwise it does what would have happened
# without Coral: the user's own handler, kept when Coral installed this one, or zsh's message and status 127.
_coral_ti_al_not_found() {
  _coral_ti_al_check
  if (( ${+_coral_ti_al_mine[$1]} && ${+functions[$1]} )); then
    "$@"
    return
  fi
  if (( ${+functions[_coral_ti_al_user_cnf]} )); then
    _coral_ti_al_user_cnf "$@"
    return
  fi
  builtin print -ru2 -- "zsh: command not found: $1"
  return 127
}

# At the first prompt (after the user's config): Coral's handler goes in, keeping theirs to fall back on. One they
# set later replaces Coral's, and then a new alias works from the next prompt, as before.
_coral_ti_al_handler() {
  if (( ${+functions[command_not_found_handler]} )); then
    [[ $functions[command_not_found_handler] == *_coral_ti_al_not_found* ]] && return 0
    functions[_coral_ti_al_user_cnf]=$functions[command_not_found_handler]
  fi
  command_not_found_handler() { _coral_ti_al_not_found "$@" }
}

_coral_ti_unmark() {
  PS1="${PS1//${_coral_ti_a}/}"
  PS1="${PS1//${_coral_ti_b}/}"
  RPROMPT="${RPROMPT//${_coral_ti_r}/}"
  RPROMPT="${RPROMPT//${_coral_ti_b}/}"
}

# Puts the hooks at the ends of their arrays again, in case the user's config or a command added hooks after
# them. The arrays are copied before zsh runs them, so a change applies from the next prompt.
_coral_ti_order() {
  precmd_functions=(_coral_ti_precmd_first ${precmd_functions:#_coral_ti_*} _coral_ti_precmd_last)
  preexec_functions=(${preexec_functions:#_coral_ti_preexec} _coral_ti_preexec)
  chpwd_functions=(${chpwd_functions:#_coral_ti_chpwd} _coral_ti_chpwd)
}

# T3.5: while the app's agent hooks are on, the launchers in bin/ come first on PATH, so `claude`, `codex`,
# `copilot`, `opencode` and `pi` start with Coral's hooks; they run the real agent next on PATH. Put back first at every
# prompt, after a PATH manager's own hook (mise, asdf) moved its folders ahead. Off: taken out again.
_coral_ti_agent_path() {
  local -a want=(${path:#${_coral_ti_bin}})
  if [[ -n ${CORAL_TERMINAL_HOOKS-} && -e ${CORAL_TERMINAL_HOOKS}/hooks-on && -d ${_coral_ti_bin} ]]; then
    want=("${_coral_ti_bin}" $want)
  fi
  # Only on a change: setting PATH empties zsh's command hash.
  [[ ${(j.:.)want} == ${(j.:.)path} ]] || path=($want)
}

# OSC 7: file://<host><folder>, every byte outside the RFC 3986 unreserved set and "/" percent-encoded.
_coral_ti_report_folder() {
  emulate -L zsh
  setopt extended_glob no_multibyte
  local folder="${PWD}" encoded="" c
  local -i i
  if [[ $folder == [A-Za-z0-9._~/-]# ]]; then
    encoded="${folder}"
  else
    for (( i = 1; i <= ${#folder}; i++ )); do
      c="${folder[i]}"
      if [[ $c == [A-Za-z0-9._~/-] ]]; then
        encoded+="${c}"
      else
        encoded+="%${(l:2::0:)$(( [##16] #c ))}"
      fi
    done
  fi
  builtin print -rn -- $'\e]7;file://'"${HOST}${encoded}"$'\e\\'
}

# Runs at the first prompt (all of the user's config has run by then), from the precmd array or, if the
# user's config emptied that array, from the precmd function. zsh calls the function before it copies the
# array, so from there the hooks just added run at this prompt already; from the array they start at the next
# one, so this prompt gets its marks here.
_coral_ti_install() {
  local -i s=$?
  emulate -L zsh
  if [[ ${functions[precmd]-} == *_coral_ti_install* ]]; then
    unfunction precmd
  fi
  if (( ! _coral_ti_installed )); then
    _coral_ti_installed=1
    # T5.18 FE5: Coral's editor (the pane on the right), only when the user's config set neither EDITOR nor VISUAL
    # and Settings has it on. edit-on holds a path to it with no space (callers split EDITOR at spaces).
    if [[ -z ${EDITOR-} && -z ${VISUAL-} && -n ${CORAL_TERMINAL_HOOKS-} && -f ${CORAL_TERMINAL_HOOKS}/edit-on ]]; then
      local _coral_ed=$(<${CORAL_TERMINAL_HOOKS}/edit-on)
      [[ -n $_coral_ed && $_coral_ed != *[[:space:]]* && $_coral_ed == /* && -x $_coral_ed ]] && export EDITOR=$_coral_ed
    fi
    _coral_ti_order
    _coral_ti_al_handler
    if [[ -n $_coral_ti_key ]] && autoload -Uz add-zle-hook-widget 2>/dev/null; then
      add-zle-hook-widget keymap-select _coral_ti_keymap_select 2>/dev/null
    fi
    [[ ${1-} == from-function ]] || _coral_ti_precmd_last
  fi
  return $s
}

precmd_functions+=(_coral_ti_install)
if (( ! ${+functions[precmd]} )); then
  precmd() { _coral_ti_install from-function }
fi
