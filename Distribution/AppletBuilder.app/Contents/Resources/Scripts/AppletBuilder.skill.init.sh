#!/bin/bash
# AppletBuilder.skill.init - The Install Agent Skill dialog's first state: Claude Code, and for another
# agent the full skill

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.skill.sh"

set_value "$SKILL_TARGET_ID" "claude-user"
set_value "$SKILL_FLAVOR_ID" "capable"
skill_refresh "claude-user" "" "capable"
