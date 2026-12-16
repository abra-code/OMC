#!/bin/bash
# AppletBuilder.skill.changed - A choice or the folder changed in the Install Agent Skill dialog: where
# the skill goes, and what is installed there

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.skill.sh"

skill_refresh "${OMC_ACTIONUI_VIEW_1101_VALUE:-claude-user}" "$OMC_ACTIONUI_VIEW_1102_VALUE" \
    "${OMC_ACTIONUI_VIEW_1104_VALUE:-capable}"
