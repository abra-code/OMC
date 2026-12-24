#!/bin/bash
# AppletBuilder.trust.changed - the Trust This Downloaded Applet switch.
#
# Fires through the Toggle's actionID. The switch is enabled only for an applet
# that carries the quarantine attribute; it records the user's answer for that applet
# and brings the five actions that run the project's code or build it back, or takes them
# away (lib.common.sh, "Trust in a downloaded applet").

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.common.sh"

trust_on="$OMC_ACTIONUI_VIEW_425_VALUE"    # BUILD_TRUST_ID

project_path=$(load_project_path)
if [ -z "$project_path" ] || [ ! -d "$project_path" ]; then
    exit 0
fi

# Nothing to record for an applet that was not downloaded: the switch is shown
# again as it stands (disabled), whatever fired this
applet_is_downloaded "$project_path"
trust_downloaded=$?
if [ "$trust_downloaded" -eq 0 ]; then
    if is_on "$trust_on"; then
        applet_trust_record "$project_path" trusted
    else
        applet_trust_record "$project_path" declined
    fi
fi

# The switch is off limits during a run, so none is under way: the buttons follow the answer
ab_actions_enabled true
exit 0
