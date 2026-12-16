#!/bin/bash
# AppletBuilder.skill.browse - The folder chosen for another agent's skill; a canceled chooser changes
# nothing

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.skill.sh"

folder="${OMC_DLG_CHOOSE_FOLDER_PATH%/}"
if [ -z "$folder" ]; then
    exit 0
fi
set_value "$SKILL_FOLDER_ID" "$folder"
skill_refresh "${OMC_ACTIONUI_VIEW_1101_VALUE:-claude-user}" "$folder" "${OMC_ACTIONUI_VIEW_1104_VALUE:-capable}"
