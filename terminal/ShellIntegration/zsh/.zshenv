# Coral Terminal shell integration for zsh: the startup shim.
#
# coral-pty-host points ZDOTDIR at this folder, so zsh reads this file instead of the user's .zshenv. It puts
# ZDOTDIR back first (the user's own value, kept in CORAL_TERMINAL_ZDOTDIR, or none), so every file zsh reads
# after this one (.zprofile, .zshrc, .zlogin) and every shell started from this one sees the user's own setup.
# Then it loads the hooks (coral.zsh, interactive shells only) and the user's .zshenv.

typeset -g _coral_ti_dir="${ZDOTDIR}"
if (( ${+CORAL_TERMINAL_ZDOTDIR} )); then
  export ZDOTDIR="${CORAL_TERMINAL_ZDOTDIR}"
  unset CORAL_TERMINAL_ZDOTDIR
else
  unset ZDOTDIR
fi

# T1.9: the key the hooks sign their reports to Coral with. Out of the environment before anything else runs, so
# no program started from this shell inherits it.
typeset -g _coral_ti_key="${CORAL_TERMINAL_SHELL_KEY-}"
unset CORAL_TERMINAL_SHELL_KEY

# The hooks load before the user's files, so no alias of theirs can change how they parse. They install
# themselves at the first prompt, once all of the user's config has run.
if [[ -o interactive && -r "${_coral_ti_dir}/coral.zsh" ]]; then
  builtin source -- "${_coral_ti_dir}/coral.zsh"
fi
unset _coral_ti_dir
[[ -o interactive ]] || unset _coral_ti_key

if [[ -r "${ZDOTDIR:-${HOME}}/.zshenv" ]]; then
  builtin source -- "${ZDOTDIR:-${HOME}}/.zshenv"
fi
