#!/bin/bash
# AppletBuilder.skill.install - Installs the agent skill where the Install Agent Skill dialog says, asking
# first when a skill is already there (or under its earlier name, which installing removes). Done, the
# dialog closes and a notification says where the skill went; failed, the dialog stays and says why.
# The Welcome window's Agent Skill line then says what is installed.

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.skill.sh"

target="${OMC_ACTIONUI_VIEW_1101_VALUE:-claude-user}"
folder="$OMC_ACTIONUI_VIEW_1102_VALUE"
flavor="${OMC_ACTIONUI_VIEW_1104_VALUE:-capable}"

destination="$(skill_run where "$target" "$folder" "$flavor" 2>&1)"
status=$?
if [ "$status" -ne 0 ]; then
    set_status "$SKILL_STATUS_ID" "${destination#install_agent_skill.py: }"
    exit 0
fi
shown="$(skill_display_path "$destination")"
bundled="$(skill_run bundled "$target" "$folder" "$flavor" 2>/dev/null)"
installed="$(skill_run version "$target" "$folder" "$flavor" 2>/dev/null)"
skill_parse_earlier "$(skill_run earlier "$target" "$folder" "$flavor" 2>/dev/null)"
earlier_shown=""
if [ -n "$earlier_path" ]; then
    earlier_shown="$(skill_display_path "$earlier_path")"
fi

question=""
if [ -n "$installed" ]; then
    question="$(skill_installed_text "$installed") is installed as ${shown}. Install version ${bundled} in its place?"
    if [ -n "$earlier_shown" ]; then
        question="${question} The skill under its earlier name, ${earlier_shown}, is removed too."
    fi
elif [ -n "$earlier_shown" ]; then
    question="$(skill_installed_text "$earlier_version") is installed under its earlier name, as ${earlier_shown}. Install version ${bundled} as ${shown} in its place?"
fi
if [ -n "$question" ]; then
    "$OMC_OMC_SUPPORT_PATH/alert" --level caution --title "Replace the Agent Skill?" \
        --ok "Replace" --cancel "Cancel" "$question"
    choice=$?
    if [ "$choice" -ne 0 ]; then
        exit 0
    fi
fi

# Only the installer's messages: it prints the destination on stdout
result="$(skill_run install "$target" "$folder" "$flavor" 2>&1 >/dev/null)"
status=$?
if [ "$status" -ne 0 ]; then
    set_status "$SKILL_STATUS_ID" "Not installed: ${result#install_agent_skill.py: }"
    exit 0
fi

if [ "$target" = "other" ]; then
    said="Version ${bundled} is in ${shown}. Give your agent its SKILL.md; the docs and scripts it refers to are beside it."
else
    said="Version ${bundled} is in ${shown}. Claude Code finds it in its next session."
fi
# The installer prints nothing on success but a warning: an earlier copy it could not remove
if [ -n "$result" ]; then
    said="${said} Note: ${result#install_agent_skill.py: }"
fi
"$dialog_tool" "$window_uuid" omc_window omc_terminate_cancel
"$OMC_OMC_SUPPORT_PATH/notify" --title "Agent Skill Installed" "$said" > /dev/null 2>&1

welcome="$(pb_get "$PB_WELCOME_WINDOW")"
if [ -n "$welcome" ]; then
    skill_welcome_note "$welcome"
fi
exit 0
