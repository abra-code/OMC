#!/bin/bash

# echo "[$(/usr/bin/basename "$0")]"
# env | sort

# Main command: an applet given at launch (dropped on AppletBuilder, opened with it) opens in its
# project window; with none, the Welcome window (Open, Clone, New Applet, recent applets). The
# command shows no file chooser at launch (USE_NAV_DIALOG_FOR_MISSING_FILE_CONTEXT false): a
# canceled chooser left a Linux AppletBuilder with no window, and it quit.
source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.common.sh"

app_path="${OMC_OBJ_PATH%/}"

if [ -n "$app_path" ] && [[ "$app_path" == *.app ]] && [ -d "$app_path" ] && [ -f "$app_path/Contents/Info.plist" ]; then
    # Valid .app dropped: its project window opens
    ab_open_project "$app_path"
else
    "$next_cmd" "$cmd_guid" "AppletBuilder.welcome"
fi
