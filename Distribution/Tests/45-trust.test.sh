#!/bin/sh
# Tests/45-trust.test.sh - trust in a downloaded applet.
#
# Run, Test, Integration Test and Thin Python run the project's own scripts,
# and Build removes the quarantine attribute and signs. For an applet that
# carries macOS's quarantine attribute, AppletBuilder asks once, before the
# project first opens; an applet that was not downloaded is never asked about,
# and neither is one Apple notarized. Until a downloaded applet is trusted the
# four that run its code are off and the Build button reads Trust & Build: a
# click on it is the answer. The attribute is read with xattr and notarization
# with codesign, which these tests replace by stand-ins (AB_XATTR_TOOL,
# AB_NOTARIZATION_TOOL) that answer from lists, so no file here really carries
# the attribute.
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.appletbuilder.sh"

case "$(/usr/bin/uname -s)" in
    Darwin) ;;
    *)
        ab_skip_section "trust in a downloaded applet (the quarantine attribute is macOS's)"
        omctest_end
        exit $?
        ;;
esac

DONT_TRUST=0
TRUST=1
DISMISSED=2

DOWNLOADED_LIST="$OMCTEST_WORK/downloaded.list"
: > "$DOWNLOADED_LIST"
export DOWNLOADED_LIST
fake_xattr="$OMCTEST_WORK/fake-xattr"
# Called as: xattr -p com.apple.quarantine <path>, or xattr -w com.apple.quarantine <value> <path>.
# A path also listed in the .again file was downloaded a second time (another value); one in the
# .launched file has been launched since (macOS changes the value's first field, the flags).
printf '%s\n' '#!/bin/sh' \
    'if [ "$1" = "-w" ]; then printf "%s\n" "$4" >> "$DOWNLOADED_LIST"; exit 0; fi' \
    '/usr/bin/grep -q -x -F -- "$3" "$DOWNLOADED_LIST" || exit 1' \
    'flags=0081' \
    '/usr/bin/grep -q -x -F -- "$3" "$DOWNLOADED_LIST.launched" 2>/dev/null && flags=00c1' \
    'download="5f000000;Safari;AAAA"' \
    '/usr/bin/grep -q -x -F -- "$3" "$DOWNLOADED_LIST.again" 2>/dev/null && download="5f111111;Safari;BBBB"' \
    'echo "$flags;$download"' > "$fake_xattr"
/bin/chmod +x "$fake_xattr"
AB_XATTR_TOOL="$fake_xattr"
export AB_XATTR_TOOL

NOTARIZED_LIST="$OMCTEST_WORK/notarized.list"
: > "$NOTARIZED_LIST"
export NOTARIZED_LIST
fake_codesign="$OMCTEST_WORK/fake-codesign"
# Called as: codesign --verify --deep --strict -R=notarized <path>. Each call is written down, so
# a test can tell that the applet was, or was not, looked at.
printf '%s\n' '#!/bin/sh' \
    'printf "%s\n" "$*" >> "$NOTARIZED_LIST.calls"' \
    'for applet in "$@"; do :; done' \
    '/usr/bin/grep -q -x -F -- "$applet" "$NOTARIZED_LIST"' > "$fake_codesign"
/bin/chmod +x "$fake_codesign"
AB_NOTARIZATION_TOOL="$fake_codesign"
export AB_NOTARIZATION_TOOL
: > "$NOTARIZED_LIST.calls"
notarization_calls() { /usr/bin/awk 'END { print NR }' "$NOTARIZED_LIST.calls" 2>/dev/null; }

trust_answer() { ab_call lib.common.sh applet_trust_answer "$1"; }

# "on" unless a handler turned the control off: a control nobody wrote to is as
# the pane's JSON has it, which for the buttons is enabled
turned() { # <view id>
    if [ "$(ui_enabled "$1")" = "0" ]; then
        echo off
    else
        echo on
    fi
}

# What the Build button reads: nothing written to it means the pane's JSON, "Build"
build_title() {
    _title="$(ui_prop "$BUILD_BUILD_BTN_ID" title)"
    printf '%s\n' "${_title:-Build}"
}

# The pane as a freshly opened project window shows it
pane_load() { # <applet>
    ui_reset
    ab_reset_state
    ab_open_project "$1"
    omc_control_defaults BuildRun
    omc_run AppletBuilder.buildrun.loaded
}

# The Build handler's question to the library, without the build itself
build_click() { # <applet> -> prints the status
    ab_call_rc lib.common.sh ab_trust_by_build "$1"
}

if ! ab_prefs_usable; then
    ab_skip_section "trust in a downloaded applet (preferences are not writable here)"
    omctest_end
    exit $?
fi
/bin/rm -f "$AB_PREFS_DOMAIN"

section "1. an applet that was not downloaded is never asked about"

own="$(ab_make_project Own)"
chains_reset
alerts_reset
alert_answers_reset
ab_reset_state
omc_object "$own"
omc_run AppletBuilder.main
check_status "main succeeded"                     0
check "nothing was asked"                    "0"  "$(alerts_count)"
check "the project window opened"            "1"  "$(chain_asked AppletBuilder.project)"
check "and nothing was recorded"             ""   "$(trust_answer "$own")"
check "its notarization was not looked at"   "0"  "$(notarization_calls)"

pane_load "$own"
check "Build is on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "and reads Build"                      "Build" "$(build_title)"
check "its color is not touched"             ""   "$(ui_prop "$BUILD_BUILD_BTN_ID" tint)"
check "Run is on" "on" "$(turned "$BUILD_RUN_BTN_ID")"
check "Force Update Binaries is not touched" "" "$(ui_value "$BUILD_FORCE_UPDATE_ID")"
check "the line under the buttons says nothing" "" "$(ui_value "$BUILD_STATUS_ID")"
check "a click on Build is a build"          "0"  "$(build_click "$own")"
check "and records nothing"                  ""   "$(trust_answer "$own")"

section "2. a downloaded applet is asked about once, and opens whatever the answer"

got="$(ab_make_project Got)"
printf '%s\n' "$got" >> "$DOWNLOADED_LIST"
chains_reset
alerts_reset
alert_answers_reset
ab_reset_state
alert_answer $DONT_TRUST
omc_object "$got"
omc_run AppletBuilder.main
check_status "main succeeded"                     0
check "its notarization was looked at"       "1"  "$(notarization_calls)"
check "the user was asked"                   "1"  "$(alerts_count)"
check "about a downloaded applet"            "1"  "$(alerts_mention 'downloaded from the internet')"
check "the answer was recorded"              "declined" "$(trust_answer "$got")"
check "the project window opened all the same" "1" "$(chain_asked AppletBuilder.project)"
check "for that applet"                      "$got" "$(ab_pending_get)"

chains_reset
alerts_reset
ab_reset_state
omc_object "$got"
omc_run AppletBuilder.main
check "opened again, nothing is asked"       "0"  "$(alerts_count)"
check "and it opens"                         "1"  "$(chain_asked AppletBuilder.project)"

section "3. not trusted: the four that run its code are off, and Build reads Trust & Build"

pane_load "$got"
check_status "the pane loaded"                    0
check "Run is off" "off" "$(turned "$BUILD_RUN_BTN_ID")"
check "Test is off" "off" "$(turned "$BUILD_TEST_BTN_ID")"
check "Integration Test is off" "off" "$(turned "$BUILD_ITEST_BTN_ID")"
check "Execute (Thin Python) is off" "off" "$(turned "$BUILD_THIN_PYTHON_BTN_ID")"
check "Build is on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "and reads Trust & Build"              "Trust & Build" "$(build_title)"
check "in red"                               "red" "$(ui_prop "$BUILD_BUILD_BTN_ID" tint)"
check "the line under the buttons says why"  "1" \
    "$(ui_value "$BUILD_STATUS_ID" | /usr/bin/grep -c 'not trusted: Run and Test are off until you choose Trust & Build')"
check "and is shown"                         "1"  "$(ui_visible "$BUILD_STATUS_ID")"
check "Force Update Binaries is ticked"      "true" "$(ui_value "$BUILD_FORCE_UPDATE_ID")"

section "4. reached another way, each of the four still runs nothing"
# The buttons are off; a handler reached some other way refuses all the same.

for handler in AppletBuilder.test AppletBuilder.itest AppletBuilder.thin.python AppletBuilder.run; do
    pane_load "$got"
    omc_run "$handler"
    check_status "$handler refused"               1
    check "$handler says why"                "1" \
        "$(ui_value "$BUILD_LOG_ID" | /usr/bin/grep -c 'downloaded and is not trusted')"
    check "$handler left Run off" "off" "$(turned "$BUILD_RUN_BTN_ID")"
done
check "Run opened nothing"                   "0"  "$(opened_count)"
check "nothing was recorded on the way"      "declined" "$(trust_answer "$got")"

section "5. a click on Trust & Build is the answer"

pane_load "$got"
check "the click goes on to the build"       "0"  "$(build_click "$got")"
check "and is recorded"                      "trusted" "$(trust_answer "$got")"
check "the button reads Build again"         "Build" "$(build_title)"
check "in the accent color"                  "accentColor" "$(ui_prop "$BUILD_BUILD_BTN_ID" tint)"
ab_call lib.common.sh ab_actions_enabled true > /dev/null 2>&1
check "the build over: Build is on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "Run is on" "on" "$(turned "$BUILD_RUN_BTN_ID")"
check "Test is on" "on" "$(turned "$BUILD_TEST_BTN_ID")"
check "Integration Test is on" "on" "$(turned "$BUILD_ITEST_BTN_ID")"
check "Execute follows its boxes (a plan is ticked)" "on" "$(turned "$BUILD_THIN_PYTHON_BTN_ID")"

pane_load "$got"
check "a pane loaded later finds Run on" "on" "$(turned "$BUILD_RUN_BTN_ID")"
check "Build reading Build"                  "Build" "$(build_title)"
check "and Force Update Binaries not touched" "" "$(ui_value "$BUILD_FORCE_UPDATE_ID")"

section "6. a click while the button still read Build is not an answer"
# The applet was downloaded into place after the pane loaded: the click builds nothing, the
# button changes, and the next click is the answer.

late="$(ab_make_project Late)"
pane_load "$late"
check "loaded before the download: Build reads Build" "Build" "$(build_title)"
printf '%s\n' "$late" >> "$DOWNLOADED_LIST"
omc_run AppletBuilder.build
check_status "the Build handler built nothing"    1
check "no signature was made"                "no" \
    "$([ -e "$late/Contents/_CodeSignature" ] && echo yes || echo no)"
check "nothing was recorded"                 ""   "$(trust_answer "$late")"
check "the log says what to do"              "1" \
    "$(ui_value "$BUILD_LOG_ID" | /usr/bin/grep -c 'Choose Trust & Build')"
check "the button now reads Trust & Build"   "Trust & Build" "$(build_title)"
check "and is on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "Run is off" "off" "$(turned "$BUILD_RUN_BTN_ID")"
check "the next click is the answer"         "0"  "$(build_click "$late")"
check "and is recorded"                      "trusted" "$(trust_answer "$late")"

# An offer made for one applet is not an answer for another in the same window
other="$(ab_make_project Other)"
printf '%s\n' "$other" >> "$DOWNLOADED_LIST"
pane_load "$got"
ab_pb_set PB_TRUST_OFFERED "$late"
check "an offer for another applet is no answer" "1" "$(build_click "$other")"
check "and nothing is recorded"              ""   "$(trust_answer "$other")"

section "7. Trust in the question turns everything on from the start"

sure="$(ab_make_project Sure)"
printf '%s\n' "$sure" >> "$DOWNLOADED_LIST"
chains_reset
alerts_reset
alert_answers_reset
ab_reset_state
alert_answer $TRUST
omc_object "$sure"
omc_run AppletBuilder.main
check "the user was asked"                   "1"  "$(alerts_count)"
check "the answer was recorded"              "trusted" "$(trust_answer "$sure")"
pane_load "$sure"
check "Build is on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "and reads Build"                      "Build" "$(build_title)"
check "Run is on" "on" "$(turned "$BUILD_RUN_BTN_ID")"
check "Force Update Binaries is not touched" "" "$(ui_value "$BUILD_FORCE_UPDATE_ID")"

section "8. a question that got no answer is asked again, and nothing runs meanwhile"

unsure="$(ab_make_project Unsure)"
printf '%s\n' "$unsure" >> "$DOWNLOADED_LIST"
chains_reset
alerts_reset
alert_answers_reset
ab_reset_state
alert_answer $DISMISSED
omc_object "$unsure"
omc_run AppletBuilder.main
check "the user was asked"                   "1"  "$(alerts_count)"
check "nothing was recorded"                 ""   "$(trust_answer "$unsure")"
check "the project window opened"            "1"  "$(chain_asked AppletBuilder.project)"
pane_load "$unsure"
check "Run is off" "off" "$(turned "$BUILD_RUN_BTN_ID")"
check "Build reads Trust & Build"            "Trust & Build" "$(build_title)"

alerts_reset
alert_answers_reset
alert_answer $DONT_TRUST
chains_reset
ab_reset_state
omc_object "$unsure"
omc_run AppletBuilder.main
check "opened again, the user is asked again" "1" "$(alerts_count)"

section "9. the attribute on the executable alone counts, and an answer belongs to one applet"
# Some tools unpack an archive with the attribute on the files and not on the folder.

inner="$(ab_make_project Inner)"
ab_add_executable "$inner"
printf '%s\n' "$inner/Contents/MacOS/Inner" >> "$DOWNLOADED_LIST"
pane_load "$inner"
check "attribute on the executable, not on the folder: Run is off" "off" "$(turned "$BUILD_RUN_BTN_ID")"
check "the applet trusted earlier is still trusted" "trusted" "$(trust_answer "$sure")"
check "and this one has no answer"           ""   "$(trust_answer "$inner")"

section "10. during a run everything is off; after it, each applet as it stands"

pane_load "$sure"
ab_call lib.common.sh ab_actions_enabled false > /dev/null 2>&1
check "run under way: Build is off" "off" "$(turned "$BUILD_BUILD_BTN_ID")"
check "and Run" "off" "$(turned "$BUILD_RUN_BTN_ID")"
ab_call lib.common.sh ab_actions_enabled true > /dev/null 2>&1
check "run over, trusted: Build is back" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "and Run" "on" "$(turned "$BUILD_RUN_BTN_ID")"

pane_load "$unsure"
ab_call lib.common.sh ab_actions_enabled false > /dev/null 2>&1
check "not trusted, all off: Build is off" "off" "$(turned "$BUILD_BUILD_BTN_ID")"
ab_call lib.common.sh ab_actions_enabled true > /dev/null 2>&1
check "released: Build is back, as Trust & Build" "on Trust & Build" "$(turned "$BUILD_BUILD_BTN_ID") $(build_title)"
check "and Run stays off" "off" "$(turned "$BUILD_RUN_BTN_ID")"

section "11. the attribute on Info.plist alone is not a download"
# Some editors put the same attribute on a file they save, and a save by AppletBuilder writes the
# file anew without one: neither way does Info.plist say where the applet came from.

edited="$(ab_make_project Edited)"
printf '%s\n' "$edited/Contents/Info.plist" >> "$DOWNLOADED_LIST"
alerts_reset
alert_answers_reset
chains_reset
ab_reset_state
omc_object "$edited"
omc_run AppletBuilder.main
check "nothing is asked"                     "0"  "$(alerts_count)"
pane_load "$edited"
check "Run is on"                            "on" "$(turned "$BUILD_RUN_BTN_ID")"
check "Build reads Build"                    "Build" "$(build_title)"

section "12. a notarized applet is trusted without a question"
# Apple's check is the one macOS makes before a first launch; the stand-in vouches for the listed paths.

signed="$(ab_make_project Signed)"
printf '%s\n' "$signed" >> "$DOWNLOADED_LIST"
printf '%s\n' "$signed" >> "$NOTARIZED_LIST"
: > "$NOTARIZED_LIST.calls"
chains_reset
alerts_reset
alert_answers_reset
ab_reset_state
omc_object "$signed"
omc_run AppletBuilder.main
check_status "main succeeded"                     0
check "nothing was asked"                    "0"  "$(alerts_count)"
check "codesign was asked whether it is notarized and unchanged" "1" \
    "$(/usr/bin/grep -c -x -F -- "--verify --deep --strict -R=notarized $signed" "$NOTARIZED_LIST.calls")"
check "it is recorded as trusted"            "trusted" "$(trust_answer "$signed")"
check "the project window opened"            "1"  "$(chain_asked AppletBuilder.project)"
pane_load "$signed"
check "Build is on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "and reads Build"                      "Build" "$(build_title)"
check "Run is on" "on" "$(turned "$BUILD_RUN_BTN_ID")"
check "Force Update Binaries is not touched" "" "$(ui_value "$BUILD_FORCE_UPDATE_ID")"

# An answer already given stands: notarization is looked at only when there is none
check "declined in section 8"                "declined" "$(trust_answer "$unsure")"
printf '%s\n' "$unsure" >> "$NOTARIZED_LIST"
: > "$NOTARIZED_LIST.calls"
alerts_reset
chains_reset
ab_reset_state
omc_object "$unsure"
omc_run AppletBuilder.main
check "an applet already declined is not looked at again" "0" "$(notarization_calls)"
check "and stays declined"                   "declined" "$(trust_answer "$unsure")"

# Apple's check covers the applet, not a Tests folder beside it, whose scripts Test and
# Integration Test run: with one there the user is asked, notarized or not
/bin/mkdir -p "$OMCTEST_WORK/Unpacked Here/Tests"
packed="$OMCTEST_WORK/Unpacked Here/Packed.app"
/bin/cp -Rp "$signed" "$packed"
printf '%s\n' "$packed" >> "$DOWNLOADED_LIST"
printf '%s\n' "$packed" >> "$NOTARIZED_LIST"
: > "$NOTARIZED_LIST.calls"
alerts_reset
alert_answers_reset
alert_answer $DONT_TRUST
chains_reset
ab_reset_state
omc_object "$packed"
omc_run AppletBuilder.main
check "notarized, with a Tests folder beside it: the user is asked" "1" "$(alerts_count)"
check "and the answer is the user's"         "declined" "$(trust_answer "$packed")"
check "the project window opened"            "1"  "$(chain_asked AppletBuilder.project)"

section "13. a clone of a downloaded applet that is not trusted is asked about too"
# Creating an applet removes the attribute, so without this the clone would run the same code unasked.

clone_of() { # <source applet> <clone name>
    ab_reset_state
    ui_reset
    omc_control 201 "__clone__"
    omc_control 202 "$1"
    omc_control 203 "$2"
    omc_control 204 "com.omc.applet.$2"
    omc_control 206 ""
    omc_control 208 "false"
    omc_control 209 ""
    omc_dialog_answer choose_folder "$OMCTEST_WORK"
    AB_NO_CODESIGN=1
    export AB_NO_CODESIGN
    omc_run AppletBuilder.new.create
    unset AB_NO_CODESIGN
}
is_quarantined() { ab_call_rc lib.common.sh applet_is_downloaded "$1"; }
check "the source is downloaded and declined" "declined" "$(trust_answer "$unsure")"
clone_of "$unsure" CloneUnsure
check_status "the clone was made"                 0
check "it was opened"                        "1"  "$(opened_mention "CloneUnsure.app")"
check "and it carries the attribute"         "0"  "$(is_quarantined "$OMCTEST_WORK/CloneUnsure.app")"
check "with no answer yet, so it is asked about" "" "$(trust_answer "$OMCTEST_WORK/CloneUnsure.app")"
clone_of "$sure" CloneSure
check_status "the clone of a trusted applet was made" 0
check "it carries no attribute"              "1"  "$(is_quarantined "$OMCTEST_WORK/CloneSure.app")"
clone_of "$own" CloneOwn
check_status "the clone of an applet made here was made" 0
check "it carries no attribute either"       "1"  "$(is_quarantined "$OMCTEST_WORK/CloneOwn.app")"

section "14. an answer follows the applet through a rename in General"

rename_to() { # <applet> <new name>
    ab_reset_state
    ui_reset
    ab_open_project "$1"
    omc_control "$GEN_NAME_ID" "$2"
    omc_control "$GEN_BUNDLE_ID_ID" ""
    omc_control "$GEN_VERSION_ID" ""
    omc_run AppletBuilder.general.save
}
# The attribute moves with the folder, which the list has to be told
printf '%s\n' "$OMCTEST_WORK/Surer.app" "$OMCTEST_WORK/Unsurer.app" >> "$DOWNLOADED_LIST"
rename_to "$sure" Surer
check_exists "the trusted applet was renamed" "$OMCTEST_WORK/Surer.app"
check "it is still trusted"                  "trusted" "$(trust_answer "$OMCTEST_WORK/Surer.app")"
rename_to "$unsure" Unsurer
check_exists "the declined applet was renamed" "$OMCTEST_WORK/Unsurer.app"
check "it is still declined"                 "declined" "$(trust_answer "$OMCTEST_WORK/Unsurer.app")"

section "15. an answer is for one download: a later one in its place is asked about again"

check "trusted as first downloaded"          "trusted" "$(trust_answer "$OMCTEST_WORK/Surer.app")"
# Launched since: macOS changed the attribute's flags, and the answer stands
printf '%s\n' "$OMCTEST_WORK/Surer.app" >> "$DOWNLOADED_LIST.launched"
check "launched since: still trusted"        "trusted" "$(trust_answer "$OMCTEST_WORK/Surer.app")"
# Another download at the same path
printf '%s\n' "$OMCTEST_WORK/Surer.app" >> "$DOWNLOADED_LIST.again"
check "downloaded again: no answer"          ""   "$(trust_answer "$OMCTEST_WORK/Surer.app")"
pane_load "$OMCTEST_WORK/Surer.app"
check "and Run is off"                       "off" "$(turned "$BUILD_RUN_BTN_ID")"
check "with Build reading Trust & Build"     "Trust & Build" "$(build_title)"
alerts_reset
alert_answers_reset
alert_answer $DONT_TRUST
chains_reset
ab_reset_state
omc_object "$OMCTEST_WORK/Surer.app"
omc_run AppletBuilder.main
check "opened: the user is asked again"      "1"  "$(alerts_count)"

# Creating and saving register the applet with Launch Services; these go with the run
lsregister=/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister
for registered in CloneUnsure CloneSure CloneOwn Surer Unsurer; do
    "$lsregister" -u "$OMCTEST_WORK/$registered.app" > /dev/null 2>&1
done

unset AB_XATTR_TOOL
unset AB_NOTARIZATION_TOOL

section "16. an AppletBuilder that was itself downloaded does not make an applet a download"
# Its executable carries the attribute, and a build copies that executable into the applet. A build
# that stops before signing must not leave the applet not trusted. The attribute is real here.

builder="$(ab_make_project "Down Builder")"
ab_add_executable "$builder"
/usr/bin/xattr -w com.apple.quarantine "01c3;00000000;Safari;" "$builder/Contents/MacOS/Down Builder"
check "the builder is a download"            "0"  "$(is_quarantined "$builder")"
updated="$(ab_make_project "Updated Applet")"
/bin/bash -c '. "$1" > /dev/null 2>&1; OMC_APP_BUNDLE_PATH="$2"; copy_executable "$3"' _ \
    "$AB_SCRIPTS/lib.build.sh" "$builder" "$updated" > /dev/null 2>&1
check_exists "its executable was put into the applet" "$updated/Contents/MacOS/Updated Applet"
check "which is still not a download"        "1"  "$(is_quarantined "$updated")"

check "no undeclared ids"    "" "$(ui_unknown_writes)"
check "no harness misuse"    "" "$(ui_errors)"

omctest_end
