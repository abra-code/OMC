#!/bin/bash
# lib.common.sh - Common base for AppletBuilder
#
# This is the foundation sourced by (almost) every AppletBuilder script:
# tool/env setup, control IDs, private-pasteboard state, and the core UI
# setters. Feature-specific helpers live in sibling libs that a script
# sources on top of this one only when it needs them:
#
#   lib.errors.sh    show_errors / show_reference output windows
#   lib.prefs.sh     defaults-domain preferences (bundle prefix, editor)
#   lib.tables.sh    refresh_{commands,scripts,uifiles}_table
#   lib.help.sh      ensure_help_docs_converted (Markdown -> HTML)
#   lib.plist.sh     plist_read / plist_write / plist_edit / unique_command_id
#   lib.validate.sh  validate_script_file
#   lib.build.sh     applet_* build / rename / icon / codesign pipeline
#
# echo "loading lib.common.sh"

[ -n "$__LIB_COMMON_SH" ] && return 0
__LIB_COMMON_SH=1

# ──────────────────────────────────────────────────────────────
# Dialog tool setup
# ──────────────────────────────────────────────────────────────

dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
next_cmd="$OMC_OMC_SUPPORT_PATH/omc_next_command"
pasteboard_tool="$OMC_OMC_SUPPORT_PATH/pasteboard"
# The engine's tools that work on macOS and Linux alike (Linux has no plutil, and its settings are
# not macOS's defaults): the run's support folder under the engine, else (the appletbuilder command
# line sets no support folder) the one in AppletBuilder's own framework, versioned on macOS, not on
# Linux. plister reads and writes plists and JSON; defaults keeps settings (lib.prefs.sh), in the
# test's private home when a test runner sets OMC_DEFAULTS_PATH.
own_support_tools="${OMC_APP_BUNDLE_PATH}/Contents/Frameworks/Command.framework/Versions/A/Support"
if [ ! -d "$own_support_tools" ]; then
    own_support_tools="${OMC_APP_BUNDLE_PATH}/Contents/Frameworks/Command.framework/Support"
fi
support_tools="${OMC_OMC_SUPPORT_PATH:-$own_support_tools}"
plister_tool="$support_tools/plister"
defaults_tool="$support_tools/defaults"
open_tool="$support_tools/open"
# The appletbuilder command line run from a handler of an applet built before OMC 6 inherits that
# engine's support folder, which has no defaults or open tool: AppletBuilder's own then
if [ ! -x "$defaults_tool" ]; then
    defaults_tool="$own_support_tools/defaults"
fi
if [ ! -x "$open_tool" ]; then
    open_tool="$own_support_tools/open"
fi
python3="${OMC_APP_BUNDLE_PATH}/Contents/Library/Python/bin/python3"
window_uuid="${OMC_ACTIONUI_WINDOW_UUID:-$OMC_NIB_DLG_GUID}"
cmd_guid="$OMC_CURRENT_COMMAND_GUID"

# Python writes __pycache__ next to every module it imports. Left alone that
# means AppletBuilder scribbles into its own bundle whenever it runs the
# bundled verifiers, mistune, or even a stdlib module: Contents/Library gains
# directories the code-signature seal does not cover, and the app stays dirty
# until the next build sweeps them. Point the cache outside the bundle.
#
# An inherited value always wins, and that is a requirement rather than
# politeness. The engine sets a per-user prefix for any applet that bundles its
# own Python, and omctest points this into its per-run scratch precisely so a test
# can never dirty the bundle under test - overruling either would defeat an
# isolation guarantee that is not ours to break. What is left is the gap
# nothing else covers: the agent CLI, which runs with no engine under it.
#
# The fallback is deliberately not /tmp. $TMPDIR is per-user and set under
# launchd and in any login shell, so this branch is reached only from a
# stripped environment (cron, `env -i`, `sudo` without -E) - but what lands
# here is executable bytecode, not the help viewer's HTML, and CPython
# validates a .pyc only against its source's mtime and size. Both are trivial
# to reproduce for anyone who can read the bundle, so a predictable path under
# a world-writable parent that someone else can create first is code execution
# in the user's account.
PYTHONPYCACHEPREFIX="${PYTHONPYCACHEPREFIX:-${TMPDIR:-$HOME/Library/Caches/com.abracode.applet-builder}/appletbuilder_pyc}"
export PYTHONPYCACHEPREFIX

# ──────────────────────────────────────────────────────────────
# Control IDs
# ──────────────────────────────────────────────────────────────

# Project window (TabView)
TAB_VIEW_ID=10
GENERAL_TAB_VIEW_ID=101
BUILD_RUN_TAB_VIEW_ID=102
COMMANDS_TAB_VIEW_ID=103
SCRIPTS_TAB_VIEW_ID=104
UI_FILES_TAB_VIEW_ID=105

# New Applet form
NEW_TYPE_PICKER_ID=201
NEW_TEMPLATE_PATH_ID=202
NEW_NAME_ID=203
NEW_BUNDLE_ID_ID=204
NEW_ICON_ID=206
NEW_CLONE_SOURCE_ROW_ID=207
NEW_PYTHON_TOGGLE_ID=208
NEW_ICON_PICKER_ID=209
NEW_CUSTOM_ICON_ROW_ID=210
NEW_HEADER_IMAGE_ID=211
NEW_HEADER_NAME_ID=212
NEW_STATUS_ID=220
NEW_CREATE_BTN_ID=221

# Welcome window (Welcome.json)
WELCOME_ICON_ID=1001
WELCOME_NAME_ID=1002
WELCOME_VERSION_ID=1003
WELCOME_RECENT_LIST_ID=1020
WELCOME_NOTE_ID=1021
WELCOME_SKILL_NOTE_ID=1031
# The open Welcome window's UUID (one at a time; a project window closes it), and how the next
# New Applet dialog starts ("clone": set to clone, asking for the applet to copy)
PB_WELCOME_WINDOW="appletbuilder_welcome_window"
PB_NEW_MODE="appletbuilder_new_mode"

# General form
GEN_NAME_ID=302
GEN_BUNDLE_ID_ID=303
GEN_VERSION_ID=305
GEN_MIN_OS_ID=306
# The Min macOS row, absent on Linux ("type:apple" in General.json)
GEN_MIN_OS_ROW_ID=309
# "Allow plain http pages in web views", absent on Linux like the Min macOS row: the setting
# is macOS's App Transport Security, which Linux does not have
GEN_WEB_HTTP_ID=310
GEN_ICON_IMAGE_ID=307
GEN_HEADER_NAME_ID=308
GEN_STATUS_ID=320

# Commands tab
CMD_TABLE_ID=501
CMD_DETAIL_ID=502
CMD_ADD_BTN_ID=511
CMD_REMOVE_BTN_ID=512
CMD_REVEAL_BTN_ID=514
CMD_VALIDATE_BTN_ID=520
CMD_SAVE_BTN_ID=523
CMD_EDITED_LABEL_ID=524
CMD_EXT_EDIT_BTN_ID=525
CMD_TOOLBAR_ID=526

# Scripts tab
SCRIPTS_TABLE_ID=601
SCRIPTS_DETAIL_ID=602
SCRIPTS_ADD_BTN_ID=611
SCRIPTS_REMOVE_BTN_ID=612
SCRIPTS_REVEAL_BTN_ID=614
SCRIPTS_VALIDATE_BTN_ID=620
SCRIPTS_SAVE_BTN_ID=623
SCRIPTS_EDITED_LABEL_ID=624
SCRIPTS_EXT_EDIT_BTN_ID=625
SCRIPTS_TOOLBAR_ID=626

# UI Files tab
UI_TABLE_ID=701
UI_DETAIL_ID=702
UI_ADD_BTN_ID=711
UI_REMOVE_BTN_ID=712
UI_REVEAL_BTN_ID=714
UI_VALIDATE_BTN_ID=720
UI_PRETTIFY_BTN_ID=721
UI_PREVIEW_BTN_ID=722
UI_SAVE_BTN_ID=723
UI_EDITED_LABEL_ID=724
UI_EXT_EDIT_BTN_ID=725
UI_TOOLBAR_ID=726
UI_TEMPLATE_PICKER_ID=728

# Services (in General tab)
SVC_TABLE_ID=330
SVC_MENU_TITLE_ID=331
SVC_COMMAND_PICKER_ID=332
SVC_INPUT_PICKER_ID=333
SVC_ADD_BTN_ID=334
SVC_REMOVE_BTN_ID=335
SVC_SAVE_BTN_ID=336
SVC_STATUS_ID=337
# The Services area's three parts (divider, header, split view), on both systems: NSServices is macOS's
# Services menu, and on Linux its file services go to the file managers' Services menu
# (command-services.py, when the applet is on the desktop); text services are macOS's only
SVC_DIVIDER_ID=339
SVC_HEADER_ID=340
SVC_SPLIT_ID=341

# New Command dialog
NEWCMD_NAME_ID=801
NEWCMD_COMMAND_ID_ID=802
NEWCMD_EXECUTION_ID=803
NEWCMD_ACTIVATION_ID=804
NEWCMD_SCRIPT_ID=805
NEWCMD_STATUS_ID=810
NEWCMD_CREATE_BTN_ID=811

# New Script dialog
NEWSCRIPT_NAME_ID=821
NEWSCRIPT_TYPE_ID=822
NEWSCRIPT_STATUS_ID=830
NEWSCRIPT_CREATE_BTN_ID=831

# New UI File dialog
NEWUI_NAME_ID=841
NEWUI_STATUS_ID=850
NEWUI_CREATE_BTN_ID=851

# Settings dialog
SETTINGS_EDITOR_PATH_ID=861
SETTINGS_EDITOR_NAME_ID=862

# Install Agent Skill dialog
SKILL_TARGET_ID=1101
SKILL_FOLDER_ID=1102
SKILL_CHOOSE_BTN_ID=1103
SKILL_FLAVOR_ID=1104
SKILL_STATUS_ID=1106
SKILL_INSTALL_BTN_ID=1107

# Help Viewer
HELP_BACK_BTN_ID=901
HELP_FORWARD_BTN_ID=902
HELP_WEBVIEW_ID=910

# Build & Run
BUILD_IDENTITY_PICKER_ID=402
BUILD_THIN_PICKER_ID=404
# The Signing Identity and Thin Universal Executables rows, absent on Linux ("type:apple" in BuildRun.json)
BUILD_IDENTITY_ROW_ID=421
BUILD_THIN_ROW_ID=422
BUILD_WARNINGS_AS_ERRORS_ID=405
BUILD_LOG_ID=401
BUILD_SPINNER_ID=407
BUILD_STATUS_ID=408
BUILD_BUILD_BTN_ID=409
BUILD_TEST_BTN_ID=410
BUILD_RUN_BTN_ID=411
BUILD_ITEST_BTN_ID=420
BUILD_THIN_PYTHON_BTN_ID=413
BUILD_THIN_PLAN_ID=412
BUILD_THIN_APPLY_ID=414
BUILD_THIN_DRY_RUN_ID=415
BUILD_THIN_NOTE_ID=416
BUILD_THIN_GROUP_ID=417
BUILD_ENGINE_VERSION_ID=418
BUILD_PYTHON_VERSION_ID=419
# Linux's Add To Desktop / Remove From Desktop button, after Show ("type:linux" in BuildRun.json)
BUILD_DESKTOP_BTN_ID=424
BUILD_FORCE_UPDATE_ID=403

# ──────────────────────────────────────────────────────────────
# State management (private pasteboards keyed by window UUID)
# ──────────────────────────────────────────────────────────────

# Pasteboard key names (suffixed with window_uuid)
PB_PROJECT_PATH="project_path_${window_uuid}"
PB_UIFILES_SELECTED="uifiles_selected_path_${window_uuid}"
PB_SCRIPTS_SELECTED="scripts_selected_path_${window_uuid}"
PB_CMD_SELECTED="cmd_selected_index_${window_uuid}"
PB_SVC_SELECTED="svc_selected_index_${window_uuid}"
PB_HELP_NAV_COUNT="help_nav_count_${window_uuid}"
PB_HELP_WENT_BACK="help_went_back_${window_uuid}"
PB_SCRIPTS_HASH="scripts_file_hash_${window_uuid}"
PB_CMD_HASH="cmd_file_hash_${window_uuid}"
PB_UIFILES_HASH="uifiles_file_hash_${window_uuid}"
PB_SCRIPTS_DIRTY="scripts_dirty_${window_uuid}"
PB_CMD_DIRTY="cmd_dirty_${window_uuid}"
PB_UIFILES_DIRTY="uifiles_dirty_${window_uuid}"
PB_PLIST_HASH="plist_hash_${window_uuid}"
PB_TRUST_OFFERED="trust_offered_${window_uuid}"

pb_set() {
    "$pasteboard_tool" "$1" set "$2"
}

pb_get() {
    "$pasteboard_tool" "$1" get
}

save_project_path() {
    pb_set "$PB_PROJECT_PATH" "$1"
}

load_project_path() {
    pb_get "$PB_PROJECT_PATH"
}

# Open an applet in a project window once this handler ends (main.sh's way: the path waits on the
# pending pasteboard for project.init)
ab_open_project() { # <applet bundle>
    # A downloaded applet is asked about once, before its window first opens
    # ("Trust in a downloaded applet", below); whatever the answer, it opens
    ab_trust_ask_once "$1"
    "$pasteboard_tool" "appletbuilder_pending_project" set "$1"
    "$next_cmd" "$cmd_guid" "AppletBuilder.project"
}

# Close the Welcome window if one is open (a project window has opened). Its UUID may name a
# window the user already closed; the tool then fails, quietly.
ab_welcome_close() {
    local welcome="$(pb_get "$PB_WELCOME_WINDOW")"
    if [ -z "$welcome" ]; then
        return 0
    fi
    pb_set "$PB_WELCOME_WINDOW" ""
    "$dialog_tool" "$welcome" omc_window omc_terminate_cancel > /dev/null 2>&1
    return 0
}

# Resolve a project's command description file.
# OMC reads either Command.json or Command.plist, preferring Command.json when
# both exist; this mirrors that resolution. When neither file exists yet, the
# Command.json path is returned (the format new applets are created in), so
# callers that create the file land on the modern default.
# Usage: cmd_file=$(command_file_path "$project_path")
command_file_path() {
    local resources="$1/Contents/Resources"
    if [ -f "$resources/Command.json" ]; then
        echo "$resources/Command.json"
    elif [ -f "$resources/Command.plist" ]; then
        echo "$resources/Command.plist"
    else
        echo "$resources/Command.json"
    fi
}

# True on macOS, where an applet is code signed, thinned with lipo and registered with Launch
# Services; none of that exists on Linux (skipped there). The same test as
# applet_executable_folder: Linux by OSTYPE (the shell's own, no tool needed), macOS otherwise.
ab_on_macos() {
    case "${OSTYPE:-}" in
        linux*) return 1 ;;
    esac
    return 0
}

# The mark in front of an editor's state label ("$(ab_mark ok)Valid"), with its space: an emoji on
# macOS; on Linux a plain text symbol, since a desktop without a color emoji font draws an emoji
# as a box. Adwaita Sans (GNOME 48+, Fedora, Ubuntu) has all four; Cantarell (Debian 13's GNOME)
# has the circle, and GTK takes the check mark, warning sign and ballot X from DejaVu Sans there.
ab_mark() { # <ok|modified|warning|error>
    if ab_on_macos; then
        case "$1" in
            ok) printf '%s' "✅ " ;;
            modified) printf '%s' "🔴 " ;;
            warning) printf '%s' "⚠️ " ;;
            error) printf '%s' "🛑 " ;;
        esac
        return 0
    fi
    case "$1" in
        ok) printf '%s' "✓ " ;;
        modified) printf '%s' "● " ;;
        warning) printf '%s' "⚠ " ;;
        error) printf '%s' "✗ " ;;
    esac
    return 0
}

# The flat Linux SVG that AppletBuilder ships for one of its own icons (Icons/<Name>.svg beside
# Icons/<Name>.icon and .icns), or nothing. Only AppletBuilder's Icons folder: beside a user's own
# .icon, an SVG of the same name is more likely the glyph's source than a finished Linux icon.
ab_shipped_icon_svg() { # <.icon or .icns path>
    case "$1" in
        *.icon|*.icns) ;;
        *) return 0 ;;
    esac
    local icons_dir="$(CDPATH= cd -P -- "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Icons" 2>/dev/null && pwd)"
    local source_dir="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$1")" 2>/dev/null && pwd)"
    if [ -n "$icons_dir" ] && [ "$source_dir" = "$icons_dir" ] && [ -f "${1%.*}.svg" ]; then
        printf '%s\n' "${1%.*}.svg"
    fi
    return 0
}

# The flat SVG a Linux applet carries for an .icon or .icns, or nothing: the one AppletBuilder ships for
# its own icons, else for an .icon one that icedit composes into the given folder. What icedit says (what
# it left out, or why it made none) is in icedit.log there.
ab_linux_icon_svg() { # <.icon or .icns path> <temporary folder>
    local shipped="$(ab_shipped_icon_svg "$1")"
    if [ -n "$shipped" ]; then
        printf '%s\n' "$shipped"
        return 0
    fi
    case "$1" in
        *.icon) ;;
        *) return 0 ;;
    esac
    local composed="$2/$(/usr/bin/basename -- "${1%.icon}").svg"
    "$python3" "${OMC_APP_BUNDLE_PATH}/Contents/Library/icedit/icedit" compose_linux "$1" --output "$composed" > /dev/null 2> "$2/icedit.log"
    local compose_status=$?
    if [ "$compose_status" -eq 0 ] && [ -f "$composed" ]; then
        printf '%s\n' "$composed"
    fi
    return 0
}

# The file that shows an applet's icon in AppletBuilder's windows, or nothing: Resources/<name>.icns
# on macOS; on Linux, whose GTK reads no .icns, the SVG, else the PNG (the SVG first, as an earlier
# install may have left a PNG of the same name beside the SVG installed now; applet_install_icon)
applet_icon_preview() { # <applet bundle> <CFBundleIconFile>
    local resources="$1/Contents/Resources"
    local candidate
    if ab_on_macos; then
        candidate="$resources/$2.icns"
        [ -f "$candidate" ] && printf '%s\n' "$candidate"
        return 0
    fi
    for candidate in "$resources/$2.svg" "$resources/$2.png"; do
        if [ -f "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 0
}

# The folder of an applet bundle's executable: the bundle layout is the same on both systems,
# the executable is in Contents/MacOS on macOS and in Contents/Linux on Linux (as omcitest.sh's
# _omcitest_executable_folder)
applet_executable_folder() { # <applet bundle>
    case "${OSTYPE:-}" in
        linux*) printf '%s\n' "$1/Contents/Linux" ;;
        *) printf '%s\n' "$1/Contents/MacOS" ;;
    esac
}

# Command.framework's Info.plist: Resources/Info.plist in the versioned macOS framework, at the
# framework's top in the flat one on Linux
framework_info_plist() { # <framework folder>
    if [ -f "$1/Resources/Info.plist" ]; then
        printf '%s\n' "$1/Resources/Info.plist"
    else
        printf '%s\n' "$1/Info.plist"
    fi
}

# Edits a file in place with one sed expression. macOS's sed takes the backup suffix as a
# separate argument (-i ''); GNU sed on Linux takes it attached, and reads '' as the name of a
# file to edit (and fails).
sed_in_place() { # <sed expression> <file>
    case "${OSTYPE:-}" in
        darwin*) /usr/bin/sed -i '' "$1" "$2" ;;
        *) /usr/bin/sed -i "$1" "$2" ;;
    esac
}

# True (rc 0) when the given command file is JSON (by extension).
is_json_command_file() {
    case "$1" in
        *.json) return 0 ;;
        *) return 1 ;;
    esac
}

# True (rc 0) when a basename is the reserved command-description file.
# OMC reads the command list from Command.json (preferred) or Command.plist;
# neither is a UI file, so callers that enumerate Resources for UI use this to
# skip them. Usage: is_command_file_name "$(basename "$f")"
is_command_file_name() {
    case "$1" in
        Command.json|Command.plist) return 0 ;;
        *) return 1 ;;
    esac
}

cleanup_state() {
    pb_set "$PB_PROJECT_PATH" ""
    pb_set "$PB_UIFILES_SELECTED" ""
    pb_set "$PB_SCRIPTS_SELECTED" ""
    pb_set "$PB_CMD_SELECTED" ""
    pb_set "$PB_SVC_SELECTED" ""
    pb_set "$PB_HELP_NAV_COUNT" ""
    pb_set "$PB_HELP_WENT_BACK" ""
    pb_set "$PB_SCRIPTS_HASH" ""
    pb_set "$PB_CMD_HASH" ""
    pb_set "$PB_UIFILES_HASH" ""
    pb_set "$PB_SCRIPTS_DIRTY" ""
    pb_set "$PB_CMD_DIRTY" ""
    pb_set "$PB_UIFILES_DIRTY" ""
    pb_set "$PB_PLIST_HASH" ""
    pb_set "$PB_TRUST_OFFERED" ""
}

# Compute SHA-256 hash of a file (just the hash, no filename)
file_hash() {
    /usr/bin/shasum -a 256 "$1" 2>/dev/null | /usr/bin/cut -d ' ' -f 1
}

# Check if a file was modified externally since it was loaded.
# Usage: check_file_modified "$file_path" "$hash_pb_key"
# Returns: 0 = no conflict or user chose "Save Anyway"
#          1 = user chose "Reload from Disk"
#          2 = user chose "Cancel"
check_file_modified() {
    local file_path="$1"
    local hash_pb_key="$2"
    local stored_hash=$(pb_get "$hash_pb_key")
    if [ -z "$stored_hash" ]; then
        return 0
    fi
    local current_hash=$(file_hash "$file_path")
    if [ "$stored_hash" = "$current_hash" ]; then
        return 0
    fi
    local alert_tool="$OMC_OMC_SUPPORT_PATH/alert"
    "$alert_tool" --level caution \
        --title "File Modified Externally" \
        --ok "Save Anyway" \
        --cancel "Reload from Disk" \
        --other "Cancel" \
        "This file has been modified by another application since it was loaded into the editor."
    local choice=$?
    case $choice in
        0) return 0 ;;  # Save Anyway
        1) return 1 ;;  # Reload from Disk
        *)  return 2 ;;  # Cancel (or timeout)
    esac
}

# ──────────────────────────────────────────────────────────────
# UI helpers
# ──────────────────────────────────────────────────────────────

set_value() {
    local view_id="$1"
    local value="$2"
    "$dialog_tool" "$window_uuid" "$view_id" "$value"
}

set_status() {
    local view_id="$1"
    local message="$2"
    set_value "$view_id" "$message"
}

set_window_title() {
    local title="$1"
    "$dialog_tool" "$window_uuid" omc_window "$title"
}

set_enabled() {
    local view_id="$1"
    local enabled="$2"
    if [ "$enabled" = "1" ] || [ "$enabled" = "true" ]; then
        "$dialog_tool" "$window_uuid" "$view_id" omc_enable
    else
        "$dialog_tool" "$window_uuid" "$view_id" omc_disable
    fi
}

# Is a control's reported value ON? The engine exports a Toggle as "true"/"false"
# (Bool.description), but this also reads values that never came from the engine -
# a pasteboard round trip, a state file, a test driving a handler with "1" - which
# would read as off if only one spelling were tested.
#
# Setting one is NOT symmetric: setElementValueFromString accepts only "true" and
# "false" for a Bool view and logs a warning for anything else, so a set_value of
# 0 or 1 on a Toggle is silently dropped.
is_on() { # <value>
    case "$1" in
        1|true|TRUE|True|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

set_visible() {
    local view_id="$1"
    local visible="$2"
    if [ "$visible" = "1" ] || [ "$visible" = "true" ]; then
        "$dialog_tool" "$window_uuid" "$view_id" omc_show
    else
        "$dialog_tool" "$window_uuid" "$view_id" omc_hide
    fi
}

# ──────────────────────────────────────────────────────────────
# Reporting (output indirection)
# ──────────────────────────────────────────────────────────────
#
# Shared pipeline code (lib.build.sh / lib.create.sh) reports through these three
# functions instead of touching the UI directly, so the same logic serves two
# front ends:
#
#   • GUI command handlers override them (after sourcing) to write to dialog
#     controls / show_errors windows / the alert tool — preserving exact UI behavior.
#   • The agent CLI leaves the defaults in place, so everything lands on stderr
#     (progress + error reports) and decisions are taken non-interactively.
#
# Override pattern (in a caller, AFTER sourcing the libs, BEFORE invoking a
# pipeline function — last definition wins):
#
#   ab_log()     { set_value "$SOME_LOG_ID" "$1"; }
#   ab_report()  { show_errors "$1"; }
#   ab_confirm() { "$alert_tool" --ok Yes --cancel No "$1"; }   # rc 0 = yes
#
# ab_log        — a progress / status line.
# ab_report     — a detailed (often multi-line) error or warning block.
# ab_confirm    — a yes/no question; return 0 for "yes", non-zero for "no".
#                 The agent default answers from $AB_ASSUME_YES (set by --force).
# ab_log_stream — a whole subprocess's line stream, read from stdin. Used for
#                 tools that report for themselves (the omctest runner) instead
#                 of calling ab_log per line.

ab_log() {
    printf '%s\n' "$1" >&2
}

ab_report() {
    printf '%s\n' "$1" >&2
}

ab_confirm() {
    [ "$AB_ASSUME_YES" = "1" ]
}

ab_log_stream() {
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        printf '%s\n' "$line" >&2
    done
}

# ──────────────────────────────────────────────────────────────
# Appending log control (GUI reporters)
# ──────────────────────────────────────────────────────────────
#
# Point ab_log / ab_log_stream at a read-only TextEditor used as a running log
# (the Build & Run pane's). omc_dialog_control replaces a control's whole text on
# every call, so the transcript has to be kept somewhere and re-sent in full.
#
# It is kept in a FILE, not a shell variable, on purpose: ab_log_stream is fed by
# a pipeline and therefore runs in a subshell, so a variable appended to there
# would be lost the moment the pipeline ended - and the next ab_log in the parent
# would blank the control back to its pre-pipeline text.
#
# Usage, in a GUI handler after sourcing the libs:  ab_log_to_control "$BUILD_LOG_ID"
# It returns non-zero if it cannot create the file, and installs EXIT/INT/TERM
# traps to delete it - so a handler that wants its own traps must set them
# afterwards and call ab_log_control_cleanup itself.

# How many streamed lines to buffer before refreshing the control. One update per
# line would cost a fork and a full-text replace per line, and a test suite emits
# one line per check - hundreds - so the pane would crawl.
AB_LOG_FLUSH_LINES=20

ab_log_control_cleanup() {
    if [ -n "$AB_LOG_FILE" ]; then
        /bin/rm -f "$AB_LOG_FILE"
    fi
}

# Append one line to the transcript, newline-SEPARATED rather than
# newline-terminated: the file then holds exactly the text the control should
# show, with no trailing blank line - byte for byte what the older in-variable
# accumulator produced, including its "an empty first line stays empty" case.
ab_log_append() {
    if [ -s "$AB_LOG_FILE" ]; then
        printf '\n%s' "$1" >> "$AB_LOG_FILE"
    else
        printf '%s' "$1" >> "$AB_LOG_FILE"
    fi
}

# Push the transcript to the control through STDIN rather than argv. A whole test
# transcript as a command-line argument would eventually cross ARG_MAX, and the
# failure mode is silent: omc_dialog_control fails with E2BIG, every later flush
# fails identically, and the log just stops updating mid-run.
ab_log_flush() {
    "$dialog_tool" "$window_uuid" "$AB_LOG_VIEW_ID" omc_set_value_from_stdin < "$AB_LOG_FILE"
}

ab_log_to_control() {
    AB_LOG_VIEW_ID="$1"
    AB_LOG_FILE=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/appletbuilder.log.XXXXXX") || return 1
    # INT/TERM as well as EXIT: a test run lasts minutes, and a handler that is
    # signaled away (the window closed, the app quit) would otherwise leave the
    # file behind.
    trap 'ab_log_control_cleanup' EXIT
    trap 'ab_log_control_cleanup; exit 130' INT
    trap 'ab_log_control_cleanup; exit 143' TERM

    ab_log() {
        ab_log_append "$1"
        ab_log_flush
    }

    ab_log_stream() {
        local line
        local pending=0
        while IFS= read -r line || [ -n "$line" ]; do
            ab_log_append "$line"
            pending=$((pending + 1))
            if [ "$pending" -ge "$AB_LOG_FLUSH_LINES" ]; then
                ab_log_flush
                pending=0
            fi
        done
        if [ "$pending" -gt 0 ]; then
            ab_log_flush
        fi
        return 0
    }
}

# ──────────────────────────────────────────────────────────────
# Build & Run status row (spinner + verdict)
# ──────────────────────────────────────────────────────────────
#
# A build and especially a test suite run for minutes, and the log control alone
# is a poor progress indicator: text arrives in 20-line batches, a slow phase
# looks identical to a finished one, and the verdict ends up scrolled out of
# sight at the bottom. The row under the buttons answers both questions at a
# glance - the spinner says "still working", the label says how it ended, in
# green or red, and stays there after the log has moved on.
#
# The label's icon and color are properties, not text, so they are set through
# omc_set_property; its title is the element's runtime value, so plain set_value
# updates it (see ActionUI's Label: valueType is String).
#
# Starting a run also disables the pane's action buttons, because the row is the
# PANE's status and there is only one of it. Clicking Build during a long test
# run would otherwise finish in seconds and paint a green "Build succeeded" over
# a suite still minutes from done - precisely the "looks finished when it isn't"
# state this row exists to remove. The buttons come back in ab_status_result, and
# again in the cleanup trap for the paths that never reach it.

AB_BUILDRUN_ACTIVE=0

# The defaults domain holding AppletBuilder's own settings (lib.prefs.sh says why
# a test can point it at a file)
prefs_domain="${AB_PREFS_DOMAIN:-com.abracode.applet-builder}"

# --------------------------------------------------------------
# Trust in a downloaded applet
# --------------------------------------------------------------
#
# Run, Test, Integration Test and Thin Python run the project's own scripts with
# the user's rights. Build does not run them: it checks their syntax, and for an
# applet with an embedded Python it starts that interpreter once to read its
# version (update_python). But Build removes the quarantine extended attribute
# (com.apple.quarantine) that makes macOS check an applet before its first launch,
# signs the applet with the user's identity and registers it, so what it builds
# starts unchecked. For an
# applet the user wrote, that is the point of the tool, and nothing is asked. For
# one that was downloaded, AppletBuilder asks once, before the project first
# opens (ab_open_project); the applet opens either way, to be read and edited.
# Until it is trusted the four that run its code are off, and the Build button
# reads Trust & Build: a click on it is the answer, and the build goes on. An
# applet Apple notarized, unchanged since it was signed, has passed the check
# macOS makes before a first launch, and is trusted without a question. The
# answer is kept in AppletBuilder's settings for the applet at that path as that
# download, so a later download put in its place is asked about again.
#
# The attribute is macOS's; on Linux nothing is downloaded in this sense and
# nothing is asked.

# Prints the applet's quarantine attribute; returns 1 when it has none. The tests give a
# stand-in for xattr in AB_XATTR_TOOL.
applet_quarantine_attribute() { # <applet bundle>
    if ! ab_on_macos; then
        return 1
    fi
    local _ab_xattr="${AB_XATTR_TOOL:-/usr/bin/xattr}"
    # Some tools unpack an archive with the attribute on the files and not on the folder, so
    # the executable is looked at too: only a build replaces it. Not Info.plist
    # or the scripts: a save writes those anew, which drops the attribute, and some
    # editors put one of their own on what they save, which is not a download.
    local _ab_item
    local _ab_status
    for _ab_item in "$1" "$1/Contents/MacOS"/*; do
        "$_ab_xattr" -p com.apple.quarantine "$_ab_item" 2>/dev/null
        _ab_status=$?
        if [ "$_ab_status" -eq 0 ]; then
            return 0
        fi
    done
    return 1
}

applet_is_downloaded() { # <applet bundle>
    applet_quarantine_attribute "$1" > /dev/null
}

# True when the applet is signed, nothing in it has changed since, and Apple has
# notarized it: what macOS itself requires before it launches a downloaded app.
# Asks this Mac only (a ticket stapled to the applet, or one macOS already
# holds), never the network; an applet it cannot vouch for is asked about. The
# tests give a stand-in for codesign in AB_NOTARIZATION_TOOL.
applet_is_notarized() { # <applet bundle>
    "${AB_NOTARIZATION_TOOL:-/usr/bin/codesign}" --verify --deep --strict -R="notarized" "$1" > /dev/null 2>&1
}

# The settings key of an applet's answer: its path and its quarantine attribute, so the
# answer is for that download at that place. As a digest, because a settings key
# may not hold a "/". The attribute's value goes in without its first field, the flags, which
# macOS changes when the applet is first launched.
applet_trust_key() { # <applet bundle> [the bundle to read the attribute from, when it has moved]
    local _ab_quarantine="$(applet_quarantine_attribute "${2:-$1}")"
    local _ab_digest="$(printf '%s\n%s' "$1" "${_ab_quarantine#*;}" | /usr/bin/shasum -a 256 | /usr/bin/cut -d ' ' -f 1)"
    printf 'AppletTrust:%s\n' "$_ab_digest"
}

# What the user answered for this applet: "trusted", "declined", or nothing yet
applet_trust_answer() { # <applet bundle>
    "$defaults_tool" read "$prefs_domain" "$(applet_trust_key "$1")" 2>/dev/null
}

applet_trust_record() { # <applet bundle> <trusted|declined>
    "$defaults_tool" write "$prefs_domain" "$(applet_trust_key "$1")" "$2"
}

# A rename in AppletBuilder moves the applet to another path; its answer goes with it
applet_trust_moved() { # <old path> <new path>
    applet_is_downloaded "$2"
    local _ab_downloaded=$?
    if [ "$_ab_downloaded" -ne 0 ]; then
        return 0
    fi
    # The old path is gone; its key is made with the attribute, which moved with the folder
    local _ab_answer="$("$defaults_tool" read "$prefs_domain" "$(applet_trust_key "$1" "$2")" 2>/dev/null)"
    if [ -n "$_ab_answer" ]; then
        applet_trust_record "$2" "$_ab_answer"
    fi
}

# Creating an applet removes the quarantine attribute from the copy. The clone of a
# downloaded applet that is not trusted runs the same code, so it gets the attribute
# back, and is asked about when it opens. Returns 1 when it could not be set.
applet_trust_cloned() { # <source applet> <clone>
    applet_runs_allowed "$1"
    local _ab_allowed=$?
    if [ "$_ab_allowed" -eq 0 ]; then
        return 0
    fi
    "${AB_XATTR_TOOL:-/usr/bin/xattr}" -w com.apple.quarantine "$(applet_quarantine_attribute "$1")" "$2"
}

# True when the five actions (Build, Run, Test, Integration Test, Thin Python) may go ahead
# unasked: the applet was not downloaded, or it is trusted
applet_runs_allowed() { # <applet bundle>
    applet_is_downloaded "$1"
    local _ab_downloaded=$?
    if [ "$_ab_downloaded" -ne 0 ]; then
        return 0
    fi
    local _ab_answer="$(applet_trust_answer "$1")"
    [ "$_ab_answer" = "trusted" ]
}

# The line under the buttons, for a downloaded applet that is not trusted
AB_TRUST_OFF_TEXT="Downloaded, not trusted: Run and Test are off until you choose Trust & Build"

# The buttons as the applet stands, outside a run. Allowed: all on. A downloaded
# applet that is not trusted: the four that run its code off, Build on, red and
# reading Trust & Build, and the line under the buttons saying why. That the
# button reads so is kept for the window (PB_TRUST_OFFERED), so the Build
# handler knows the click was an answer.
ab_trust_buttons() { # <applet bundle> <0 when its actions are allowed>
    local _ab_offered="$(pb_get "$PB_TRUST_OFFERED")"
    if [ "$2" -eq 0 ]; then
        ab_action_controls true
        if [ -n "$_ab_offered" ]; then
            ab_trust_offer_end
        fi
        return 0
    fi
    ab_action_controls false
    set_enabled "$BUILD_BUILD_BTN_ID" true
    "$dialog_tool" "$window_uuid" "$BUILD_BUILD_BTN_ID" omc_set_property "title" "Trust & Build"
    "$dialog_tool" "$window_uuid" "$BUILD_BUILD_BTN_ID" omc_set_property "tint" "red"
    pb_set "$PB_TRUST_OFFERED" "$1"
    ab_status_set "lock.fill" "orange" "$AB_TRUST_OFF_TEXT"
}

# The Build button reads Build again, in the accent color every prominent button has
ab_trust_offer_end() {
    "$dialog_tool" "$window_uuid" "$BUILD_BUILD_BTN_ID" omc_set_property "title" "Build"
    "$dialog_tool" "$window_uuid" "$BUILD_BUILD_BTN_ID" omc_set_property "tint" "accentColor"
    pb_set "$PB_TRUST_OFFERED" ""
}

# The pane as the applet stands, for when it loads. Never switches the actions on
# for an applet that may run - a run in another handler may have them off - which
# ab_actions_enabled does when a run ends.
ab_trust_apply() { # <applet bundle>
    # No project yet (the pane can load before one is open): nothing to say
    if [ -z "$1" ]; then
        return 0
    fi
    applet_runs_allowed "$1"
    local _ab_allowed=$?
    if [ "$_ab_allowed" -eq 0 ]; then
        return 0
    fi
    ab_trust_buttons "$1" "$_ab_allowed"
    # Force Update Binaries starts ticked, so the build that trusts the applet
    # replaces the engine and the executable it came with by AppletBuilder's own.
    # What else it brought (helper programs, an embedded Python) stays as it came.
    set_value "$BUILD_FORCE_UPDATE_ID" true
}

# For the Build handler. For a downloaded applet that is not trusted the button
# reads Trust & Build, and a click on it is the user's answer: it is recorded,
# and the build goes on. A click that came while the button still read Build
# (the applet was downloaded into place after the pane loaded) builds nothing:
# the button changes, and the next click is the answer. Returns 1 then.
ab_trust_by_build() { # <applet bundle>
    applet_runs_allowed "$1"
    local _ab_allowed=$?
    if [ "$_ab_allowed" -eq 0 ]; then
        return 0
    fi
    local _ab_offered="$(pb_get "$PB_TRUST_OFFERED")"
    if [ "$_ab_offered" = "$1" ]; then
        applet_trust_record "$1" trusted
        ab_trust_offer_end
        ab_log "Downloaded applet: trusted with Trust & Build"
        return 0
    fi
    ab_trust_buttons "$1" "$_ab_allowed"
    set_value "$BUILD_LOG_ID" "Not built: this applet was downloaded and is not trusted. Choose Trust & Build to trust it and build it."
    return 1
}

# For a handler that is about to run the project's code: says why not and
# returns 1 when the applet is not trusted. The buttons are off then, so this is
# reached only by another route.
ab_trust_required() { # <applet bundle>
    applet_runs_allowed "$1"
    local _ab_allowed=$?
    if [ "$_ab_allowed" -eq 0 ]; then
        return 0
    fi
    set_value "$BUILD_LOG_ID" "Not done: this applet was downloaded and is not trusted. Choose Trust & Build in Build & Run first."
    ab_status_set "lock.fill" "orange" "Not trusted - nothing was done"
    return 1
}

# Asks about a downloaded applet nobody has answered for yet; any other applet
# opens without a question. A notarized one is trusted without asking: macOS has
# checked it, and would launch it. Not with a Tests folder beside it: Test and
# Integration Test run the scripts in there, which no signature covers.
ab_trust_ask_once() { # <applet bundle>
    applet_is_downloaded "$1"
    local _ab_downloaded=$?
    if [ "$_ab_downloaded" -ne 0 ]; then
        return 0
    fi
    if [ -n "$(applet_trust_answer "$1")" ]; then
        return 0
    fi
    local _ab_tests="$(/usr/bin/dirname "$1")/Tests"
    local _ab_notarized=1
    if [ ! -e "$_ab_tests" ]; then
        applet_is_notarized "$1"
        _ab_notarized=$?
    fi
    if [ "$_ab_notarized" -eq 0 ]; then
        applet_trust_record "$1" trusted
        return 0
    fi
    ab_trust_ask "$1"
}

# The question. The default button is the one that runs nothing; a dialog that
# is dismissed some other way records nothing, and the applet is asked about again.
ab_trust_ask() { # <applet bundle>
    local _ab_name="$(/usr/bin/basename "$1")"
    "$OMC_OMC_SUPPORT_PATH/alert" --level caution \
        --title "Trust \"$_ab_name\"?" \
        --ok "Don't Trust" \
        --cancel "Trust" \
        "This applet was downloaded from the internet. Run, Test, Integration Test and Thin Python run its scripts with your rights. Build does not run them, but it removes the quarantine attribute that makes macOS check the applet, and signs it. Trust it only if you know where it came from. Without trust you can still read and edit it, and trust it later with Trust & Build in Build & Run."
    local _ab_choice=$?
    case "$_ab_choice" in
        0) applet_trust_record "$1" declined ;;
        1) applet_trust_record "$1" trusted ;;
    esac
}

# On when a run ends, off when one starts; for a downloaded applet that is not
# trusted, only Build comes on, as Trust & Build
ab_actions_enabled() { # <true|false>
    if [ "$1" != "true" ] && [ "$1" != "1" ]; then
        ab_action_controls false
        return 0
    fi
    local _ab_project="$(load_project_path)"
    applet_runs_allowed "$_ab_project"
    local _ab_allowed=$?
    ab_trust_buttons "$_ab_project" "$_ab_allowed"
}

ab_action_controls() { # <true|false>
    set_enabled "$BUILD_BUILD_BTN_ID" "$1"
    set_enabled "$BUILD_TEST_BTN_ID" "$1"
    set_enabled "$BUILD_RUN_BTN_ID" "$1"
    set_enabled "$BUILD_ITEST_BTN_ID" "$1"
    # Linux's Add To Desktop / Remove From Desktop too: a click during a build would
    # report over the build's status. macOS has no such button ("type:linux").
    if ! ab_on_macos; then
        set_enabled "$BUILD_DESKTOP_BTN_ID" "$1"
    fi
    # The thinning checkboxes go with the buttons. They are live controls with a
    # handler of their own (AppletBuilder.thin.python.changed), which re-enables
    # Execute - so leaving them clickable during a run means a click on Write
    # Thinning Plan re-arms Execute mid-apply, and a second thinning starts over
    # the first, sharing one .thinbak.
    set_enabled "$BUILD_THIN_PLAN_ID" "$1"
    set_enabled "$BUILD_THIN_APPLY_ID" "$1"
    if [ "$1" = "true" ] || [ "$1" = "1" ]; then
        ab_thin_boxes_release
    else
        set_enabled "$BUILD_THIN_DRY_RUN_ID" false
        set_enabled "$BUILD_THIN_PYTHON_BTN_ID" false
    fi
}

# Dry Run and Execute are not simply "on" when a run ends: Dry Run follows Apply
# Plan, and Execute needs at least one box ticked. Re-enabling them flat would
# undo both rules - most visibly by reviving Execute after a build on a pane
# where the user had cleared both boxes.
#
# The values are the ones the engine exported when this handler was dispatched,
# which is still what the boxes hold: they were disabled for the run. Read as
# literals with the id in a comment, the way the handlers read them, because the
# name is what the engine exports, not something built from the id variable.
ab_thin_boxes_release() {
    local _ab_plan="$OMC_ACTIONUI_VIEW_412_VALUE"     # BUILD_THIN_PLAN_ID
    local _ab_apply="$OMC_ACTIONUI_VIEW_414_VALUE"    # BUILD_THIN_APPLY_ID

    if is_on "$_ab_apply"; then
        set_enabled "$BUILD_THIN_DRY_RUN_ID" true
    else
        set_enabled "$BUILD_THIN_DRY_RUN_ID" false
    fi

    if is_on "$_ab_plan" || is_on "$_ab_apply"; then
        set_enabled "$BUILD_THIN_PYTHON_BTN_ID" true
    else
        set_enabled "$BUILD_THIN_PYTHON_BTN_ID" false
    fi
}

# Enable first, clear the flag last. The other order has a hole: a signal landing
# between the clear and the last set_enabled would run the trap, which would see
# a cleared flag, skip the enables, and leave a subset of the controls dead. This
# way the trap's worst case is re-enabling controls that are already enabled.
ab_actions_release() {
    if [ "$AB_BUILDRUN_ACTIVE" = "1" ]; then
        ab_actions_enabled true
        AB_BUILDRUN_ACTIVE=0
    fi
}

ab_spinner_on() {
    set_visible "$BUILD_SPINNER_ID" true
}

ab_spinner_off() {
    set_visible "$BUILD_SPINNER_ID" false
}

# <systemImage> <foregroundStyle> <message>
# Icon and color are set before the row is shown so a new run never flashes the
# previous run's verdict under the new text.
ab_status_set() {
    "$dialog_tool" "$window_uuid" "$BUILD_STATUS_ID" omc_set_property "systemImage" "$1"
    "$dialog_tool" "$window_uuid" "$BUILD_STATUS_ID" omc_set_property "foregroundStyle" "$2"
    set_value "$BUILD_STATUS_ID" "$3"
    set_visible "$BUILD_STATUS_ID" true
}

# <systemImage> <message> - work has started; spin, and disable the buttons.
#
# The disable is a mitigation, not a lock: it lands a fraction of a second into
# the handler, so two runs started inside that window both proceed, and nothing
# here serializes handlers. Real mutual exclusion would need a window-keyed
# on-disk lock. Do not build on an assumption that only one can be running.
ab_status_busy() {
    AB_BUILDRUN_ACTIVE=1
    ab_actions_enabled false
    ab_status_set "$1" "secondary" "$2"
    ab_spinner_on
}

# <systemImage> <foregroundStyle> <message> - work has ended; stop spinning.
# The spinner goes off first so the two are never on screen together, and the
# buttons come back last so the row is final before anything can be clicked.
ab_status_result() {
    ab_spinner_off
    ab_status_set "$1" "$2" "$3"
    ab_actions_release
}

# Everything a Build & Run handler must undo however it exits. Only reached with
# AB_BUILDRUN_ACTIVE still set when the handler died between ab_status_busy and
# ab_status_result - a signal, or an exit path that forgot the verdict - which is
# exactly when the pane would otherwise be left spinning, with its buttons
# disabled, over a process that no longer exists.
#
# The file goes first: /bin/rm cannot block, while a UI write to a window that is
# already going away conceivably could, and a leaked transcript is the worse of
# the two things to strand.
ab_buildrun_cleanup() {
    ab_log_control_cleanup
    if [ "$AB_BUILDRUN_ACTIVE" = "1" ]; then
        ab_spinner_off
        ab_actions_enabled true
        AB_BUILDRUN_ACTIVE=0
    fi
}

# Install the cleanup above. Call AFTER ab_log_to_control, whose own traps this
# deliberately replaces (they cover the temp file only).
ab_buildrun_traps() {
    trap 'ab_buildrun_cleanup' EXIT
    trap 'ab_buildrun_cleanup; exit 130' INT
    trap 'ab_buildrun_cleanup; exit 143' TERM
}
