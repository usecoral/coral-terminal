# Coral Terminal shell integration for fish (3.1 and later). Written for Coral Terminal from the public specs
# (OSC 133 semantic prompts, the OSC 7 working folder convention, the fish documentation).
#
# coral-pty-host puts the folder above fish/ first in XDG_DATA_DIRS, so fish reads this file from its vendor
# conf.d, before the user's config.fish. Nothing in the user's files changes.
#
# Marks every prompt and command in the output: OSC 133 A (prompt starts), B (prompt ends, input starts),
# C (the command's output starts) and D;<exit code> (it finished; only after a command ran), and reports the
# current folder with OSC 7 at each prompt and after each cd.

status is-interactive; or exit 0
set -q __coral_terminal_loaded; and exit 0
set -g __coral_terminal_loaded 1

# Take our entry out of XDG_DATA_DIRS again, so programs and nested shells started from here don't load this.
set -l __coral_terminal_dir (string replace -r -- '/fish/vendor_conf\.d/[^/]*$' '' (status filename))
if set -q CORAL_TERMINAL_XDG_UNSET
    set -e CORAL_TERMINAL_XDG_UNSET
    set -e XDG_DATA_DIRS
else if set -q XDG_DATA_DIRS
    set -l kept
    for entry in (string split -- : $XDG_DATA_DIRS)
        if test "$entry" != "$__coral_terminal_dir"
            set -a kept $entry
        end
    end
    if set -q kept[1]
        set -gx XDG_DATA_DIRS (string join -- : $kept)
    else
        set -e XDG_DATA_DIRS
    end
end

set -g __coral_terminal_ran 0

# T1.9: for command suggestions, each command's text and folder, its exit code, and the shell's setup at each prompt
# go to Coral in a private OSC (6973) signed with this shell's key, taken out of the environment here before the
# user's config runs, so nothing a program prints can pass for them. A command typed with a leading space is never
# sent. While the app's "Grey text from: Coral" choice is on, fish's own autosuggestions are off in this shell.
set -g __coral_terminal_key "$CORAL_TERMINAL_SHELL_KEY"
set -e CORAL_TERMINAL_SHELL_KEY
set -g __coral_terminal_as_paused 0

# One signed report: a kind, then name=value fields, each value percent-encoded (`string escape --style=url`).
function __coral_terminal_report
    test -n "$__coral_terminal_key"; or return 0
    set -l out
    for field in $argv[2..-1]
        set -l name (string split -m 1 -- = $field)[1]
        set -l value (string sub -s (math (string length -- $name) + 2) -- $field)
        set -a out ";$name="(string escape --style=url -- "$value")
    end
    printf '\e]6973;%s;%s%s\e\\\\' $__coral_terminal_key $argv[1] (string join '' -- $out)
end

# The shell's setup for Coral, at each prompt.
function __coral_terminal_setup
    test -n "$__coral_terminal_key"; or return 0
    if set -q CORAL_TERMINAL_HOOKS; and test -e "$CORAL_TERMINAL_HOOKS/suggest-coral"
        if test "$fish_autosuggestion_enabled" != 0
            set -g fish_autosuggestion_enabled 0
            set -g __coral_terminal_as_paused 1
        end
    else if test "$__coral_terminal_as_paused" = 1
        set -e fish_autosuggestion_enabled
        set -g __coral_terminal_as_paused 0
    end
    # fish's own grey text, unless the user turned it off themselves.
    set -l as fish
    if test "$fish_autosuggestion_enabled" = 0; and test "$__coral_terminal_as_paused" = 0
        set as ''
    end
    set -l data ~/.local/share
    set -q XDG_DATA_HOME; and test -n "$XDG_DATA_HOME"; and set data $XDG_DATA_HOME
    set -l name fish
    set -q fish_history; and set name $fish_history
    set -l hist ''
    test "$name" != ''; and set hist "$data/fish/$name"_history
    __coral_terminal_report r shell=fish "d=$PWD" "hist=$hist" "as=$as" km=main
end
# The agent launchers (T3.5): bin/ in the integration's folder.
set -g __coral_terminal_bin $__coral_terminal_dir/bin

# T5.18 FE5: Coral's editor (the pane on the right), set at the first prompt (config.fish has run by then), only when
# the user set neither EDITOR nor VISUAL and Settings has it on. edit-on holds a path to it with no space.
function __coral_terminal_set_editor --on-event fish_prompt
    functions -e __coral_terminal_set_editor
    if not set -q EDITOR; and not set -q VISUAL; and set -q CORAL_TERMINAL_HOOKS; and test -f "$CORAL_TERMINAL_HOOKS/edit-on"
        set -l ed (cat "$CORAL_TERMINAL_HOOKS/edit-on")
        if string match -qr '^/\S+$' -- "$ed"; and test -x "$ed"
            set -gx EDITOR $ed
        end
    end
end

# T3.5: while the app's agent hooks are on, the launchers in bin/ come first on PATH, so `claude`, `codex`,
# `copilot`, `opencode` and `pi` start with Coral's hooks; they run the real agent next on PATH. Put back first at every
# prompt, after a PATH manager's own hook moved its folders ahead. Off: taken out again.
function __coral_terminal_agent_path
    set -l kept
    for entry in $PATH
        test "$entry" = "$__coral_terminal_bin"; or set -a kept $entry
    end
    if set -q CORAL_TERMINAL_HOOKS; and test -e "$CORAL_TERMINAL_HOOKS/hooks-on"; and test -d "$__coral_terminal_bin"
        set kept $__coral_terminal_bin $kept
    end
    test "$kept" = "$PATH"; or set -gx PATH $kept
end

# OSC 7: file://<host><folder>; `string escape --style=url` keeps only the RFC 3986 unreserved set and "/".
# Only when stdout is the terminal: a cd inside (...) must not put the escape bytes in what it captures.
function __coral_terminal_report_folder --on-variable PWD
    isatty stdout; or return 0
    printf '\e]7;file://%s%s\e\\\\' $hostname (string escape --style=url -- $PWD)
end

# T2.14: the saved commands' aliases, as functions (so the words after one pass on). The app writes aliases.fish in the
# guard folder: three lists, one entry per alias (its name, its project folder or '' for everywhere, its function
# body). At each prompt the file is read (the read builtin: no process starts) and compared with the text read last;
# a change empties the lists and sources the new text. Then, when the file or the folder changed, the functions follow
# $PWD: the global ones, plus those of the deepest project the folder is in, a project's own winning over a global of
# the same name. A name fish already knows (`type -q`: a function, a builtin, a command; or an abbreviation) is never
# taken, and only functions Coral defined, still as Coral defined them, are ever erased. Nothing goes in the user's
# files.
set -g __coral_terminal_al_text ''
set -g __coral_terminal_al_read 0
set -g __coral_terminal_al_pwd ''
set -g __coral_terminal_al_names
set -g __coral_terminal_al_dirs
set -g __coral_terminal_al_bodies
# Each function Coral defined: its name, the body it was made from, and its text as `functions` prints it.
set -g __coral_terminal_al_mine
set -g __coral_terminal_al_from
set -g __coral_terminal_al_defs

function __coral_terminal_al_check
    # A project alias stopped with ^C before it went back to its folder: back now.
    if set -q __coral_terminal_al_back
        builtin cd -- $__coral_terminal_al_back 2>/dev/null
        set -e __coral_terminal_al_back
    end
    set -l text ''
    # Only the shell user's own file: a root shell that kept this environment never reads a user's file.
    if set -q CORAL_TERMINAL_HOOKS; and test -f "$CORAL_TERMINAL_HOOKS/aliases.fish"; and test -O "$CORAL_TERMINAL_HOOKS/aliases.fish"
        read -z text <"$CORAL_TERMINAL_HOOKS/aliases.fish" 2>/dev/null
    end
    if test "$__coral_terminal_al_read" = 0; or test "$text" != "$__coral_terminal_al_text"
        set -g __coral_terminal_al_read 1
        set -g __coral_terminal_al_text "$text"
        set -g __coral_terminal_al_names
        set -g __coral_terminal_al_dirs
        set -g __coral_terminal_al_bodies
        # A bad file defines less, never breaks the prompt.
        printf '%s\n' "$text" | source 2>/dev/null
        set -g __coral_terminal_al_pwd ''
    end
    if test -z "$__coral_terminal_al_pwd"; or test "$PWD" != "$__coral_terminal_al_pwd"
        __coral_terminal_al_sync
    end
    return 0
end

function __coral_terminal_al_sync
    set -g __coral_terminal_al_pwd $PWD
    set -l project ''
    # Coral keeps project folders with links resolved (/private/tmp, not /tmp): the resolved folder counts too.
    set -l here (builtin realpath -- $PWD 2>/dev/null; or echo $PWD)
    for d in $__coral_terminal_al_dirs
        test -n "$d"; or continue
        test (string length -- "$d") -gt (string length -- "$project"); or continue
        for p in $PWD $here
            if test "$p" = "$d"; or test (string sub -l (math (string length -- "$d") + 1) -- "$p") = "$d/"
                set project $d
            end
        end
    end
    set -l want_names
    set -l want_bodies
    set -l total (count $__coral_terminal_al_names)
    for pass in global project
        set -l i 1
        while test $i -le $total
            set -l d "$__coral_terminal_al_dirs[$i]"
            if begin
                    test $pass = global; and test -z "$d"
                end; or begin
                    test $pass = project; and test -n "$project"; and test "$d" = "$project"
                end
                set -l n $__coral_terminal_al_names[$i]
                set -l at (contains -i -- $n $want_names)
                if test -n "$at"
                    set want_bodies[$at] "$__coral_terminal_al_bodies[$i]"
                else
                    set -a want_names $n
                    set -a want_bodies "$__coral_terminal_al_bodies[$i]"
                end
            end
            set i (math $i + 1)
        end
    end
    set -l keep_mine
    set -l keep_from
    set -l keep_defs
    set -l k 1
    while test $k -le (count $__coral_terminal_al_mine)
        set -l n $__coral_terminal_al_mine[$k]
        set -l at (contains -i -- $n $want_names)
        if test -n "$at"; and test "$want_bodies[$at]" = "$__coral_terminal_al_from[$k]"
            set -a keep_mine $n
            set -a keep_from "$__coral_terminal_al_from[$k]"
            set -a keep_defs "$__coral_terminal_al_defs[$k]"
        else if functions -q $n
            # Erased only while it is still Coral's: a function of the user's by that name stays.
            set -l def (string join \n -- (functions $n))
            test "$def" = "$__coral_terminal_al_defs[$k]"; and functions -e $n
        end
        set k (math $k + 1)
    end
    set -l i 1
    while test $i -le (count $want_names)
        set -l n $want_names[$i]
        set -l body "$want_bodies[$i]"
        set i (math $i + 1)
        contains -- $n $keep_mine; and continue
        string match -qr -- '^[A-Za-z_][A-Za-z0-9_.-]*$' $n; or continue
        type -q $n; and continue
        abbr -q $n 2>/dev/null; and continue
        printf '%s\n' "function $n" "$body" end | source 2>/dev/null
        functions -q $n; or continue
        set -a keep_mine $n
        set -a keep_from "$body"
        set -l def (string join \n -- (functions $n))
        set -a keep_defs "$def"
    end
    set -g __coral_terminal_al_mine $keep_mine
    set -g __coral_terminal_al_from $keep_from
    set -g __coral_terminal_al_defs $keep_defs
end

# Sets $status for the prompt the user's theme draws.
function __coral_terminal_status
    return $argv[1]
end

# Runs before each prompt is drawn, so after the user's config.fish: wraps their fish_prompt (again, if a theme
# replaced it since) so its output starts with A and ends with B.
function __coral_terminal_prompt --on-event fish_prompt
    __coral_terminal_agent_path
    __coral_terminal_al_check
    if not functions -q __coral_terminal_user_prompt; or not functions fish_prompt | string match -q -- '*__coral_terminal_user_prompt*'
        functions -e __coral_terminal_user_prompt
        if functions -q fish_prompt
            functions -c fish_prompt __coral_terminal_user_prompt
        else
            function __coral_terminal_user_prompt
            end
        end
        function fish_prompt
            set -l last $status
            printf '\e]133;A\e\\\\'
            __coral_terminal_status $last
            __coral_terminal_user_prompt
            printf '\e]133;B\e\\\\'
        end
    end
    __coral_terminal_report_folder
    __coral_terminal_setup
end

function __coral_terminal_preexec --on-event fish_preexec
    set -l command (string trim -- "$argv[1]")
    if test -n "$command"
        set -g __coral_terminal_ran 1
        printf '\e]133;C\e\\\\'
        string match -qr -- '^\s' "$argv[1]"; or __coral_terminal_report c "d=$PWD" "t=$argv[1]"
    end
end

function __coral_terminal_postexec --on-event fish_postexec
    set -l last $status
    if test "$__coral_terminal_ran" = 1
        set -g __coral_terminal_ran 0
        printf '\e]133;D;%s\e\\\\' $last
        __coral_terminal_report f "x=$last"
    end
end
