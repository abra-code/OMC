#!/bin/sh
# Tests/45-trust.test.sh - trust in a downloaded applet.
#
# Run, Test, Integration Test and Thin Python run the project's own scripts,
# and Build removes the quarantine attribute and signs. For an applet that
# carries macOS's quarantine attribute, AppletBuilder asks once, before the
# project first opens, and keeps those five off until the answer
# is yes; an applet that was not downloaded is never asked about. The attribute is read
# with xattr, which these tests replace by a stand-in (AB_XATTR_TOOL) that answers
# from a list, so no file here really carries it.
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

# The pane as a freshly opened project window shows it
pane_load() { # <applet>
    ui_reset
    ab_open_project "$1"
    omc_control_defaults BuildRun
    omc_run AppletBuilder.buildrun.loaded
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

pane_load "$own"
check "Build is on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "Run is on" "on" "$(turned "$BUILD_RUN_BTN_ID")"
check "the switch is on"                     "true" "$(ui_value "$BUILD_TRUST_ID")"
check "and disabled: nothing to decide"      "0"  "$(ui_enabled "$BUILD_TRUST_ID")"
check "which its line says"                  "1" \
    "$(ui_value "$BUILD_TRUST_NOTE_ID" | /usr/bin/grep -c 'Not a downloaded applet')"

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

section "3. not trusted: the five actions are off, in place, with the reason"

pane_load "$got"
check_status "the pane loaded"                    0
check "Build is off" "off" "$(turned "$BUILD_BUILD_BTN_ID")"
check "Run is off" "off" "$(turned "$BUILD_RUN_BTN_ID")"
check "Test is off" "off" "$(turned "$BUILD_TEST_BTN_ID")"
check "Integration Test is off" "off" "$(turned "$BUILD_ITEST_BTN_ID")"
check "Execute (Thin Python) is off" "off" "$(turned "$BUILD_THIN_PYTHON_BTN_ID")"
check "the switch is off"                    "false" "$(ui_value "$BUILD_TRUST_ID")"
check "and can be switched on"               "1"  "$(ui_enabled "$BUILD_TRUST_ID")"
check "its line says why"                    "1" \
    "$(ui_value "$BUILD_TRUST_NOTE_ID" | /usr/bin/grep -c 'nothing of it runs until you trust it')"

section "4. reached another way, each of the five still runs nothing"
# The buttons are off, but a menu command or a shortcut reaches the handlers too.

for handler in AppletBuilder.build AppletBuilder.test AppletBuilder.itest AppletBuilder.thin.python AppletBuilder.run; do
    pane_load "$got"
    omc_run "$handler"
    check_status "$handler refused"               1
    check "$handler says why"                "1" \
        "$(ui_value "$BUILD_LOG_ID" | /usr/bin/grep -c 'downloaded and is not trusted')"
    check "$handler left Build off" "off" "$(turned "$BUILD_BUILD_BTN_ID")"
done
check "Run opened nothing"                   "0"  "$(opened_count)"
check "Build built nothing (no signature)" "no" \
    "$([ -e "$got/Contents/_CodeSignature" ] && echo yes || echo no)"

section "5. the switch trusts the applet, and takes the trust back"

pane_load "$got"
omc_fire AppletBuilder.trust.changed "$BUILD_TRUST_ID" true
check_status "the switch handler succeeded"       0
check "switched on: recorded"                "trusted" "$(trust_answer "$got")"
check "Build is on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "Run is on" "on" "$(turned "$BUILD_RUN_BTN_ID")"
check "Test is on" "on" "$(turned "$BUILD_TEST_BTN_ID")"
check "Integration Test is on" "on" "$(turned "$BUILD_ITEST_BTN_ID")"
check "Execute follows its boxes (a plan is ticked)" "on" "$(turned "$BUILD_THIN_PYTHON_BTN_ID")"
check "the line says who trusted it"         "1" \
    "$(ui_value "$BUILD_TRUST_NOTE_ID" | /usr/bin/grep -c 'Downloaded, trusted')"

pane_load "$got"
check "a pane loaded later finds Build on" "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "and the switch on"                    "true" "$(ui_value "$BUILD_TRUST_ID")"

omc_fire AppletBuilder.trust.changed "$BUILD_TRUST_ID" false
check "switched off: recorded"               "declined" "$(trust_answer "$got")"
check "Build is off again" "off" "$(turned "$BUILD_BUILD_BTN_ID")"
check "and Execute" "off" "$(turned "$BUILD_THIN_PYTHON_BTN_ID")"

section "6. Trust in the question turns everything on from the start"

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
check "the switch is on"                     "true" "$(ui_value "$BUILD_TRUST_ID")"
check "and can be switched off"              "1"  "$(ui_enabled "$BUILD_TRUST_ID")"

section "7. a question that got no answer is asked again, and nothing runs meanwhile"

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
check "Build is off" "off" "$(turned "$BUILD_BUILD_BTN_ID")"

alerts_reset
alert_answers_reset
alert_answer $DONT_TRUST
chains_reset
ab_reset_state
omc_object "$unsure"
omc_run AppletBuilder.main
check "opened again, the user is asked again" "1" "$(alerts_count)"

section "8. the attribute on the executable alone counts, and an answer belongs to one applet"
# Some tools unpack an archive with the attribute on the files and not on the folder.

inner="$(ab_make_project Inner)"
ab_add_executable "$inner"
printf '%s\n' "$inner/Contents/MacOS/Inner" >> "$DOWNLOADED_LIST"
pane_load "$inner"
check "attribute on the executable, not on the folder: Build is off" "off" "$(turned "$BUILD_BUILD_BTN_ID")"
check "the applet trusted earlier is still trusted" "trusted" "$(trust_answer "$sure")"
check "and this one has no answer"           ""   "$(trust_answer "$inner")"

section "9. the switch is held during a run"
# Switching it on mid-run would bring the buttons back over a run in progress.

pane_load "$sure"
ab_call lib.common.sh ab_actions_enabled false > /dev/null 2>&1
check "run under way: the switch is off limits" "0" "$(ui_enabled "$BUILD_TRUST_ID")"
check "and so is Build" "off" "$(turned "$BUILD_BUILD_BTN_ID")"
ab_call lib.common.sh ab_actions_enabled true > /dev/null 2>&1
check "run over: the switch is back"         "1"  "$(ui_enabled "$BUILD_TRUST_ID")"
check "and Build" "on" "$(turned "$BUILD_BUILD_BTN_ID")"

section "10. the attribute on Info.plist alone is not a download"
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
check "Build is on"                          "on" "$(turned "$BUILD_BUILD_BTN_ID")"
check "the switch is disabled: nothing to decide" "0" "$(ui_enabled "$BUILD_TRUST_ID")"

section "11. a clone of a downloaded applet that is not trusted is asked about too"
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
check "the source is downloaded and declined" "declined" "$(trust_answer "$got")"
clone_of "$got" CloneGot
check_status "the clone was made"                 0
check "it was opened"                        "1"  "$(opened_mention "CloneGot.app")"
check "and it carries the attribute"         "0"  "$(is_quarantined "$OMCTEST_WORK/CloneGot.app")"
check "with no answer yet, so it is asked about" "" "$(trust_answer "$OMCTEST_WORK/CloneGot.app")"
clone_of "$sure" CloneSure
check_status "the clone of a trusted applet was made" 0
check "it carries no attribute"              "1"  "$(is_quarantined "$OMCTEST_WORK/CloneSure.app")"
clone_of "$own" CloneOwn
check_status "the clone of an applet made here was made" 0
check "it carries no attribute either"       "1"  "$(is_quarantined "$OMCTEST_WORK/CloneOwn.app")"

section "12. an answer follows the applet through a rename in General"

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
printf '%s\n' "$OMCTEST_WORK/Surer.app" "$OMCTEST_WORK/Gotten.app" >> "$DOWNLOADED_LIST"
rename_to "$sure" Surer
check_exists "the trusted applet was renamed" "$OMCTEST_WORK/Surer.app"
check "it is still trusted"                  "trusted" "$(trust_answer "$OMCTEST_WORK/Surer.app")"
rename_to "$got" Gotten
check_exists "the declined applet was renamed" "$OMCTEST_WORK/Gotten.app"
check "it is still declined"                 "declined" "$(trust_answer "$OMCTEST_WORK/Gotten.app")"

section "13. an answer is for one download: a later one in its place is asked about again"

check "trusted as first downloaded"          "trusted" "$(trust_answer "$OMCTEST_WORK/Surer.app")"
# Launched since: macOS changed the attribute's flags, and the answer stands
printf '%s\n' "$OMCTEST_WORK/Surer.app" >> "$DOWNLOADED_LIST.launched"
check "launched since: still trusted"        "trusted" "$(trust_answer "$OMCTEST_WORK/Surer.app")"
# Another download at the same path
printf '%s\n' "$OMCTEST_WORK/Surer.app" >> "$DOWNLOADED_LIST.again"
check "downloaded again: no answer"          ""   "$(trust_answer "$OMCTEST_WORK/Surer.app")"
pane_load "$OMCTEST_WORK/Surer.app"
check "and Build is off"                     "off" "$(turned "$BUILD_BUILD_BTN_ID")"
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
for registered in CloneGot CloneSure CloneOwn Surer Gotten; do
    "$lsregister" -u "$OMCTEST_WORK/$registered.app" > /dev/null 2>&1
done

unset AB_XATTR_TOOL

check "no undeclared ids"    "" "$(ui_unknown_writes)"
check "no harness misuse"    "" "$(ui_errors)"

omctest_end
