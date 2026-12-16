#!/bin/sh
# Tests/70-agent-skill.test.sh - Install Agent Skill: the dialog and the Welcome window's Agent Skill line.
#
# The skill AppletBuilder carries (Resources/Skill/<flavor>/SKILL.md) is installed by
# install_agent_skill.py, with AppletBuilder's own Documentation and command verifier as its docs/ and
# scripts/: for Claude Code into ~/.claude/skills/command-workshop, for another agent into a folder.
# HOME is this file's own (omctest), so the Claude Code install goes into it.
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.appletbuilder.sh"

ab_python="$OMC_APP_BUNDLE_PATH/Contents/Library/Python/bin/python3"
bundled="$("$ab_python" -I -B "$AB_SCRIPTS/install_agent_skill.py" bundled --mode claude-user)"
skills="$HOME/.claude/skills"
user_skill="$skills/command-workshop"
work="$OMCTEST_WORK/skill"
/bin/mkdir -p "$work"
# The installer prints paths with no repeated "/", which the scratch folder's may have
work_shown="$(printf '%s' "$work" | /usr/bin/sed 's#//*#/#g')"

# The dialog's controls as the user left them: target, folder, skill flavor
choose() {
    omc_control "$SKILL_TARGET_ID" "$1"
    omc_control "$SKILL_FOLDER_ID" "$2"
    omc_control "$SKILL_FLAVOR_ID" "$3"
}

# Clean slate for a section: the window, the alerts raised and answered, the notifications
fresh() {
    ui_reset
    alerts_reset
    alert_answers_reset
}

# A skill under the name it had before 6.0, as an earlier AppletBuilder or install_skill.py left it
earlier_skill() {
    /bin/mkdir -p "$1/omc/docs"
    printf -- '---\nname: omc\nversion: "%s"\n---\n' "$2" > "$1/omc/SKILL.md"
    printf '# reference\n' > "$1/omc/docs/omc_command_reference.md"
}

closed() { ui_calls 'omc_terminate'; }

section "1. the bundle carries every flavor, named command-workshop, and a version"

check_exists "the claude flavor"  "$OMC_APP_BUNDLE_PATH/Contents/Resources/Skill/claude/SKILL.md"
check_exists "the capable flavor" "$OMC_APP_BUNDLE_PATH/Contents/Resources/Skill/capable/SKILL.md"
check_exists "the lite flavor"    "$OMC_APP_BUNDLE_PATH/Contents/Resources/Skill/lite/SKILL.md"
check "it is named command-workshop" "name: command-workshop" \
    "$(/usr/bin/sed -n 2p "$OMC_APP_BUNDLE_PATH/Contents/Resources/Skill/claude/SKILL.md")"
check "it has a version" "yes" "$([ -n "$bundled" ] && [ "$bundled" != "?" ] && echo yes || echo no)"

section "2. the dialog opens on Claude Code"

fresh
omc_run AppletBuilder.skill.init
check_status "skill.init succeeded"             0
check "Claude Code"                 "claude-user"  "$(ui_value $SKILL_TARGET_ID)"
check "the folder row is off"       "0"            "$(ui_enabled $SKILL_FOLDER_ID)"
check "and its Choose button"       "0"            "$(ui_enabled $SKILL_CHOOSE_BTN_ID)"
check "the flavor is off"           "0"            "$(ui_enabled $SKILL_FLAVOR_ID)"
check "Install is on"               "1"            "$(ui_enabled $SKILL_INSTALL_BTN_ID)"
check "it says where it goes" "Installs version $bundled as ~/.claude/skills/command-workshop." "$(ui_value $SKILL_STATUS_ID)"

section "3. another agent: a folder is needed first"

fresh
choose other "" capable
omc_run AppletBuilder.skill.changed
check "the folder row is on"        "1"  "$(ui_enabled $SKILL_FOLDER_ID)"
check "the flavor is on"            "1"  "$(ui_enabled $SKILL_FLAVOR_ID)"
check "Install waits for a folder"  "0"  "$(ui_enabled $SKILL_INSTALL_BTN_ID)"
check "and says so" "Choose the folder where your agent looks for skills." "$(ui_value $SKILL_STATUS_ID)"

/bin/mkdir -p "$work/Agent"
choose other "" capable
omc_dialog_answer choose_folder "$work/Agent/"
omc_run AppletBuilder.skill.browse
check "the chosen folder is in the field" "$work/Agent" "$(ui_value $SKILL_FOLDER_ID)"
check "Install is on"               "1"  "$(ui_enabled $SKILL_INSTALL_BTN_ID)"
check "it names the skill's folder" "Installs version $bundled as $work_shown/Agent/command-workshop." "$(ui_value $SKILL_STATUS_ID)"

fresh
choose other "$work/Agent" capable
omc_dialog_answer choose_folder ""
omc_run AppletBuilder.skill.browse
check_status "a canceled chooser is no error"   0
check "and changes nothing"         ""   "$(ui_value $SKILL_FOLDER_ID)"

section "4. installing for Claude Code: the dialog closes, a notification says where"

fresh
choose claude-user "" capable
omc_run AppletBuilder.skill.install
check_status "skill.install succeeded"          0
check "nothing was there: no question"      "0"  "$(alerts_count)"
check_exists "the skill's SKILL.md"         "$user_skill/SKILL.md"
check_exists "its docs"                     "$user_skill/docs/omc_command_reference.md"
check_exists "its scripts"                  "$user_skill/scripts/validate_command_plist.py"
check "SKILL.md is the claude flavor" "" \
    "$(/usr/bin/cmp "$OMC_APP_BUNDLE_PATH/Contents/Resources/Skill/claude/SKILL.md" "$user_skill/SKILL.md" 2>&1)"
check "no compiled Python came along"       "0"  "$(/usr/bin/find "$user_skill" -name '__pycache__' -o -name '*.pyc' | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
check "the dialog closed"                   "1"  "$(closed)"
check "the notification says where" "1" \
    "$(notify_mention "Version $bundled is in ~/.claude/skills/command-workshop. Claude Code finds it in its next session.")"

section "5. installing again asks first"

printf 'mine\n' > "$user_skill/marker"
fresh
alert_answer 1
choose claude-user "" capable
omc_run AppletBuilder.skill.install
check "the user was asked"                  "1"  "$(alerts_count)"
check "about the installed version"         "1"  "$(alerts_mention "Version $bundled of the skill is installed as ~/.claude/skills/command-workshop")"
check_exists "Cancel left the skill as it was" "$user_skill/marker"
check "and the dialog open"                 "0"  "$(closed)"

fresh
alert_answer 0
omc_run AppletBuilder.skill.install
check "Replace replaced it" "no" "$([ -e "$user_skill/marker" ] && echo yes || echo no)"
check_exists "with a whole skill"           "$user_skill/SKILL.md"
check "and nothing was left beside it" "command-workshop" "$(/bin/ls -A "$skills")"
check "the dialog closed"                   "1"  "$(closed)"

section "6. the skill under its earlier name, omc, goes"

# Only the earlier name is there: the question names it, and Replace leaves only the new name
/bin/rm -rf "$user_skill"
earlier_skill "$skills" 0.9
fresh
alert_answer 1
choose claude-user "" capable
omc_run AppletBuilder.skill.changed
check "the status says it is removed" \
    "Installs version $bundled as ~/.claude/skills/command-workshop. The skill under its earlier name, ~/.claude/skills/omc, is removed." \
    "$(ui_value $SKILL_STATUS_ID)"
omc_run AppletBuilder.skill.install
check "the user was asked" "1" \
    "$(alerts_mention "Version 0.9 of the skill is installed under its earlier name, as ~/.claude/skills/omc. Install version $bundled as ~/.claude/skills/command-workshop in its place")"
check_exists "Cancel kept it"               "$skills/omc/SKILL.md"
check "and installed nothing" "no" "$([ -e "$user_skill" ] && echo yes || echo no)"

fresh
alert_answer 0
omc_run AppletBuilder.skill.install
check_exists "Replace installed the new name" "$user_skill/SKILL.md"
check "and removed the old one" "command-workshop" "$(/bin/ls -A "$skills")"

# Both names there: one question, which says the old one goes too
earlier_skill "$skills" 0.9
fresh
alert_answer 0
omc_run AppletBuilder.skill.install
check "one question"                        "1"  "$(alerts_count)"
check "it says the old one goes too"        "1"  "$(alerts_mention "is removed too")"
check "only the new name is left" "command-workshop" "$(/bin/ls -A "$skills")"

# A link under the old name, to a skill elsewhere: the link goes, what it points to stays
/bin/mkdir -p "$work/Repository"
earlier_skill "$work/Repository" 0.8
/bin/ln -s "$work/Repository/omc" "$skills/omc"
fresh
alert_answer 0
omc_run AppletBuilder.skill.install
check "the link is gone" "command-workshop" "$(/bin/ls -A "$skills")"
check_exists "what it pointed to is kept"   "$work/Repository/omc/SKILL.md"

# Another tool's skill that is also called omc: not ours, so no question and it stays
/bin/rm -rf "$user_skill"
/bin/mkdir -p "$skills/omc"
printf -- '---\nname: omc\nversion: "3.0"\n---\n' > "$skills/omc/SKILL.md"
fresh
choose claude-user "" capable
omc_run AppletBuilder.skill.install
check "no question for another tool's omc"  "0"  "$(alerts_count)"
check_exists "it is kept"                   "$skills/omc/SKILL.md"
check_exists "beside the new skill"         "$user_skill/SKILL.md"
/bin/rm -rf "$skills/omc"

section "7. another agent: the flavor as a folder, with its docs and scripts"

fresh
choose other "$work/Agent" lite
omc_run AppletBuilder.skill.install
check_status "skill.install succeeded"          0
check "SKILL.md is the lite flavor" "" \
    "$(/usr/bin/cmp "$OMC_APP_BUNDLE_PATH/Contents/Resources/Skill/lite/SKILL.md" "$work/Agent/command-workshop/SKILL.md" 2>&1)"
check_exists "with its docs"                "$work/Agent/command-workshop/docs/omc_command_reference.md"
check_exists "and its scripts"              "$work/Agent/command-workshop/scripts/validate_command_plist.py"
check "no question: nothing was there"      "0"  "$(alerts_count)"
check "the dialog closed"                   "1"  "$(closed)"
check "the notification says what to do" "1" "$(notify_mention "Give your agent its SKILL.md")"

section "8. what is not a skill is kept; a link is replaced, never followed"

# A folder of the user's with the skill's name, but no SKILL.md, and a user's "omc" folder that is
# not the earlier skill (a path with spaces)
/bin/mkdir -p "$work/My Agent/command-workshop" "$work/My Agent/omc"
printf 'mine\n' > "$work/My Agent/command-workshop/notes.txt"
printf 'mine\n' > "$work/My Agent/omc/notes.txt"
fresh
choose other "$work/My Agent" capable
omc_run AppletBuilder.skill.install
check "no question for it"                  "0"  "$(alerts_count)"
check_exists "the user's folder is kept"    "$work/My Agent/command-workshop/notes.txt"
check "and nothing was put in it" "no" "$([ -e "$work/My Agent/command-workshop/SKILL.md" ] && echo yes || echo no)"
check "the status says why" "1" "$(ui_value $SKILL_STATUS_ID | /usr/bin/grep -c 'is not an installed skill')"
check "the dialog stays open"               "0"  "$(closed)"
check "and nothing was left beside it" "command-workshop omc" "$(/bin/ls -A "$work/My Agent" | /usr/bin/tr '\n' ' ' | /usr/bin/sed 's/ $//')"

/bin/rm -rf "$work/My Agent/command-workshop"
fresh
choose other "$work/My Agent" capable
omc_run AppletBuilder.skill.install
check_exists "installed beside it"          "$work/My Agent/command-workshop/SKILL.md"
check_exists "and the user's omc folder is kept" "$work/My Agent/omc/notes.txt"

# A link to a skill elsewhere: the question, then the link (not what it points to) is replaced
/bin/mkdir -p "$work/Linked Skills/elsewhere"
printf -- '---\nname: command-workshop\nversion: "0.1"\n---\n' > "$work/Linked Skills/elsewhere/SKILL.md"
/bin/ln -s "$work/Linked Skills/elsewhere" "$work/Linked Skills/command-workshop"
fresh
alert_answer 0
choose other "$work/Linked Skills" capable
omc_run AppletBuilder.skill.install
check "the user was asked"                  "1"  "$(alerts_mention "Version 0.1 of the skill")"
check "the link is now a folder" "no" "$([ -L "$work/Linked Skills/command-workshop" ] && echo yes || echo no)"
check_exists "with a whole skill"           "$work/Linked Skills/command-workshop/SKILL.md"
check "what the link pointed to is untouched" "SKILL.md" "$(/bin/ls -A "$work/Linked Skills/elsewhere")"

# A SKILL.md with no front matter: the question names no version it does not have
/bin/mkdir -p "$work/Plain/command-workshop"
printf 'my notes\n' > "$work/Plain/command-workshop/SKILL.md"
fresh
alert_answer 1
choose other "$work/Plain" capable
omc_run AppletBuilder.skill.changed
check "the status says what is there" "A skill with no version is installed as $work_shown/Plain/command-workshop; installing replaces it with version $bundled." \
    "$(ui_value $SKILL_STATUS_ID)"
omc_run AppletBuilder.skill.install
check "the question says the same"      "1"  "$(alerts_mention "A skill with no version is installed")"
check "Cancel kept it" "my notes" "$(/bin/cat "$work/Plain/command-workshop/SKILL.md")"

section "9. the Welcome window's Agent Skill line"

fresh
omc_run AppletBuilder.welcome.init
check_status "welcome.init succeeded"           0
check "it says Claude Code has it" "Installed for Claude Code, all projects (version $bundled)." \
    "$(ui_value $WELCOME_SKILL_NOTE_ID)"

/bin/rm -rf "$user_skill"
earlier_skill "$skills" 0.9
fresh
omc_run AppletBuilder.welcome.init
check "under its earlier name it says to install again" \
    "Claude Code has the skill under its earlier name; install it again to update it to version $bundled." \
    "$(ui_value $WELCOME_SKILL_NOTE_ID)"

/bin/rm -rf "$skills/omc"
fresh
omc_run AppletBuilder.welcome.init
check "with none installed it says what the skill is for" \
    "Teach Claude Code or another coding agent to make applets." "$(ui_value $WELCOME_SKILL_NOTE_ID)"

check "no writes to undeclared views" "" "$(ui_unknown_writes)"

omctest_end
