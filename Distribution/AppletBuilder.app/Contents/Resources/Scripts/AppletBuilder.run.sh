#!/bin/bash
# builder.run - Launch the current project applet
# echo "[$(/usr/bin/basename "$0")]"
# env | sort

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.common.sh"

project_path=$(load_project_path)

if [ -z "$project_path" ] || [ ! -d "$project_path" ]; then
    set_value "$BUILD_LOG_ID" "Error: No project loaded"
    exit 1
fi

# A downloaded applet the user has not trusted is not run (lib.common.sh)
ab_trust_required "$project_path"
trust_status=$?
if [ "$trust_status" -ne 0 ]; then
    exit 1
fi

# Scrub all OMC_ env vars so the child applet launches without AppletBuilder's context
for _omc_key in $(env | /usr/bin/grep '^OMC_' | /usr/bin/cut -d= -f1); do
    unset "$_omc_key"
done

# echo "env vars after scrubbing:"
# env | sort

# Linux: the project under development is not asked at launch whether to go on the desktop's app list
# (Platform/Linux/OMCDesktopRegistration.h); Build & Run's own button adds it. No effect on macOS.
export COMMAND_ENGINE_NO_DESKTOP_PROMPT=1

"$open_tool" "$project_path"
