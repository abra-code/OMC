#!/bin/bash
# lib.skill.sh - The Install Agent Skill dialog and the Welcome window's Agent Skill area: where the skill
# AppletBuilder carries goes, and what is installed there (install_agent_skill.py does the work).
#
# Sources lib.common.sh (the common base) so clients need only source this lib.

[ -n "$__LIB_SKILL_SH" ] && return 0
__LIB_SKILL_SH=1

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.common.sh"

skill_installer="${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/install_agent_skill.py"

# skill_run <action> <target> <folder> <flavor>: runs the installer's action (where, version, earlier,
# bundled, install) for the dialog's choices, as the picker and the folder field give them. Target:
# claude-user (Claude Code, every project; the claude flavor) or other (another agent: the flavor, capable
# or lite, in the folder). Its output on stdout, its messages on stderr, its status.
skill_run() {
    local action="$1"
    local target="$2"
    local folder="$3"
    local flavor="$4"
    if [ "$target" = "other" ]; then
        "$python3" -I -B "$skill_installer" "$action" --mode folder --in "$folder" --flavor "$flavor"
    else
        "$python3" -I -B "$skill_installer" "$action" --mode claude-user
    fi
}

# A path the installer printed, with the home folder shown as ~. The installer's paths have no
# repeated or trailing "/", which $HOME may have, so the home folder is compared in that form too.
skill_display_path() {
    local home="$(printf '%s' "$HOME" | /usr/bin/sed -e 's#//*#/#g' -e 's#\(.\)/$#\1#')"
    case "$1" in
        "$home") printf '~\n' ;;
        "$home"/*) printf '~%s\n' "${1#"$home"}" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# What is installed, as a sentence's subject: "Version 1.0 of the skill", or for a SKILL.md with no
# version in its front matter, which the installer reports as "?", "A skill with no version"
skill_installed_text() {
    if [ "$1" = "?" ]; then
        printf 'A skill with no version\n'
    else
        printf 'Version %s of the skill\n' "$1"
    fi
}

# The skill under its earlier name, from the installer's "earlier" line (<version><tab><path>): sets
# earlier_version and earlier_path, both empty when there is none
skill_parse_earlier() {
    local tab="$(printf '\t')"
    earlier_version=""
    earlier_path=""
    if [ -n "$1" ]; then
        earlier_version="${1%%"$tab"*}"
        earlier_path="${1#*"$tab"}"
    fi
}

# skill_refresh <target> <folder> <flavor>: the dialog's controls and status line for those choices:
# the folder row and the flavor picker only for another agent, Install only when there is a destination
skill_refresh() {
    local target="$1"
    local folder="$2"
    local flavor="$3"
    if [ "$target" = "other" ]; then
        set_enabled "$SKILL_FOLDER_ID" true
        set_enabled "$SKILL_CHOOSE_BTN_ID" true
        set_enabled "$SKILL_FLAVOR_ID" true
    else
        set_enabled "$SKILL_FOLDER_ID" false
        set_enabled "$SKILL_CHOOSE_BTN_ID" false
        set_enabled "$SKILL_FLAVOR_ID" false
    fi
    if [ "$target" = "other" ] && [ -z "$folder" ]; then
        set_enabled "$SKILL_INSTALL_BTN_ID" false
        set_status "$SKILL_STATUS_ID" "Choose the folder where your agent looks for skills."
        return 0
    fi
    local destination
    destination="$(skill_run where "$target" "$folder" "$flavor" 2>&1)"
    local status=$?
    if [ "$status" -ne 0 ]; then
        set_enabled "$SKILL_INSTALL_BTN_ID" false
        set_status "$SKILL_STATUS_ID" "${destination#install_agent_skill.py: }"
        return 0
    fi
    set_enabled "$SKILL_INSTALL_BTN_ID" true
    local shown="$(skill_display_path "$destination")"
    local bundled="$(skill_run bundled "$target" "$folder" "$flavor" 2>/dev/null)"
    local installed="$(skill_run version "$target" "$folder" "$flavor" 2>/dev/null)"
    skill_parse_earlier "$(skill_run earlier "$target" "$folder" "$flavor" 2>/dev/null)"
    local said
    if [ -z "$installed" ]; then
        said="Installs version ${bundled} as ${shown}."
    elif [ "$installed" = "$bundled" ]; then
        said="Version ${installed} is installed as ${shown}; installing again refreshes it."
    else
        said="$(skill_installed_text "$installed") is installed as ${shown}; installing replaces it with version ${bundled}."
    fi
    if [ -n "$earlier_path" ]; then
        said="${said} The skill under its earlier name, $(skill_display_path "$earlier_path"), is removed."
    fi
    set_status "$SKILL_STATUS_ID" "$said"
}

# The Welcome window's Agent Skill line: whether Claude Code has the skill for every project (or has it
# under its earlier name), and whether this AppletBuilder carries a different version. Sets it in the
# window <window uuid>.
skill_welcome_note() {
    local window="$1"
    local installed="$(skill_run version claude-user "" "" 2>/dev/null)"
    local bundled="$(skill_run bundled claude-user "" "" 2>/dev/null)"
    skill_parse_earlier "$(skill_run earlier claude-user "" "" 2>/dev/null)"
    local note="Teach Claude Code or another coding agent to make applets."
    if [ -n "$installed" ] && [ "$installed" = "$bundled" ]; then
        note="Installed for Claude Code, all projects (version ${installed})."
    elif [ "$installed" = "?" ]; then
        note="Claude Code has a skill with no version; this AppletBuilder has version ${bundled}."
    elif [ -n "$installed" ]; then
        note="Claude Code has version ${installed}; this AppletBuilder has version ${bundled}."
    elif [ -n "$earlier_path" ]; then
        note="Claude Code has the skill under its earlier name; install it again to update it to version ${bundled}."
    fi
    "$dialog_tool" "$window" "$WELCOME_SKILL_NOTE_ID" "$note"
}
