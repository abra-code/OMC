#!/bin/bash
# AppletBuilder.build - GUI front end for the build pipeline.
#
# The pipeline itself lives in lib.build.sh (applet_build + phases), shared with
# the agent CLI. This handler only wires the Build & Run pane to it: it routes the
# reporters to the log control / error window / alert, and reads the build options
# from the form controls into the AB_* variables the pipeline expects.

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.errors.sh"
source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.build.sh"

alert_tool="$OMC_OMC_SUPPORT_PATH/alert"

# ── UI reporters (override the stderr defaults from lib.common.sh) ──

# Accumulate into the Build & Run log control (see ab_log_to_control). Refusing
# to build without it is deliberate: ab_log would fall back to stderr, which no
# one sees here, leaving the pane showing the PREVIOUS run's log while a build
# silently ran.
if ! ab_log_to_control "$BUILD_LOG_ID"; then
    set_value "$BUILD_LOG_ID" "Error: could not create a log file in ${TMPDIR:-/tmp}"
    # The status row too, or the previous run's verdict would sit next to this
    # error describing a build that never happened.
    ab_status_result "exclamationmark.triangle.fill" "orange" "Could not start - no writable ${TMPDIR:-/tmp}"
    exit 1
fi
# Replaces the traps ab_log_to_control just installed: this handler also drives
# the spinner, which must stop however the build ends.
ab_buildrun_traps

ab_report() {
    show_errors "$1"
}

# Only the Python major-version upgrade asks for confirmation; present it as the
# original caution alert (rc 0 = "Upgrade").
ab_confirm() {
    "$alert_tool" --level caution \
        --title "Python Version Change" \
        --ok "Upgrade" --cancel "Keep Current" \
        "$1"
}

# ── Build options from the Build & Run controls ──

AB_IDENTITY="$OMC_ACTIONUI_VIEW_402_VALUE"        # signing identity ("" → ad-hoc)
AB_FORCE_UPDATE="$OMC_ACTIONUI_VIEW_403_VALUE"     # force framework/exe refresh
AB_THIN_ARCH="$OMC_ACTIONUI_VIEW_404_VALUE"        # thin to arch ("" / none → skip)
AB_WARNINGS_AS_ERRORS=0
__wae="$OMC_ACTIONUI_VIEW_405_VALUE"
if [ "$__wae" = "1" ] || [ "$__wae" = "true" ]; then
    AB_WARNINGS_AS_ERRORS=1
fi

# Replacing a working embedded Python is opt-in (off by default) — it overwrites
# Contents/Library/Python wholesale, wiping anything pip-installed into its
# site-packages. A missing/broken runtime is always (re)installed regardless.
AB_UPDATE_PYTHON=0
__upd="$OMC_ACTIONUI_VIEW_406_VALUE"
if [ "$__upd" = "1" ] || [ "$__upd" = "true" ]; then
    AB_UPDATE_PYTHON=1
fi

# ── Run ──

project_path=$(load_project_path)
if [ -z "$project_path" ] || [ ! -d "$project_path" ]; then
    set_value "$BUILD_LOG_ID" "Error: No project loaded"
    ab_status_result "exclamationmark.triangle.fill" "orange" "No project loaded"
    exit 1
fi

# A downloaded applet the user has not trusted: the button reads Trust & Build,
# and the click is the answer (lib.common.sh)
ab_trust_by_build "$project_path"
trust_status=$?
if [ "$trust_status" -ne 0 ]; then
    exit 1
fi

ab_status_busy "hammer" "Building $(/usr/bin/basename "$project_path")..."

applet_build "$project_path"
status=$?

if [ "$status" -eq 0 ]; then
    ab_status_result "checkmark.circle.fill" "green" "Build succeeded"
else
    ab_status_result "xmark.octagon.fill" "red" "Build failed"
fi

# update_python installs a runtime into any applet with Python handlers that has
# none, so an applet that could not be thinned when this pane loaded may be
# thinnable now. Re-asked after the verdict, not before: it only touches the
# Embedded Python group.
ab_thin_python_availability "$project_path"
# The framework and the runtime are the two things a build updates.
ab_applet_versions "$project_path"

exit $status
