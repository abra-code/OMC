#!/bin/bash
# postinstall for the OnMyCommandCM.plugin package.
#
# Gives the user who runs the installer the example commands, when they have no
# commands file yet. Without one the plug-in offers no commands, and Shortcuts
# shows no contextual menu items for it.
#
# Installer runs this as root. Nothing here writes into a home folder as root:
# the import runs as the user, through defaults, so a link the user placed in
# ~/Library/Preferences cannot redirect a write made with root's rights. An
# existing commands file is never replaced. Every outcome is logged to
# /var/log/install.log, and the script always exits 0: the plug-in itself is
# installed whether or not this step adds anything.
#
# Arguments from Installer: $1 package path, $2 install location, $3 target volume.

# Installer starts scripts in a folder of its own; sudo -u below needs one the user can enter.
cd / || exit 0

PREFS_DOMAIN="com.abracode.OnMyCommandCMPrefs"
TARGET_VOLUME="${3:-/}"
EXAMPLE="/Library/Contextual Menu Items/OnMyCommandCM.plugin/Contents/Resources/$PREFS_DOMAIN.plist"

log() {
    printf 'OnMyCommandCM postinstall: %s\n' "$1"
}

# An install onto another volume has no logged-in user to give the commands to.
if [ "$TARGET_VOLUME" != "/" ]; then
    log "installed on $TARGET_VOLUME, not the startup volume; example commands not added"
    exit 0
fi

if [ ! -f "$EXAMPLE" ]; then
    log "example commands not found at $EXAMPLE; nothing added"
    exit 0
fi

# The commands go to the user logged in at the screen: the one running Installer,
# or, for an install over ssh or by device management, whoever is at the screen
# then. Nobody is there at the login window or in Setup Assistant.
console_user="$(/usr/bin/stat -f %Su /dev/console)"
case "$console_user" in
    ""|root|loginwindow|_mbsetupuser)
        log "no user is logged in at the screen; example commands not added"
        exit 0
        ;;
esac

console_uid="$(/usr/bin/id -u "$console_user")"
case "$console_uid" in
    ""|*[!0-9]*)
        log "could not find the user id of $console_user; example commands not added"
        exit 0
        ;;
esac

# dscl prints a value that contains a space on the next line, indented by one space.
user_home="$(/usr/bin/dscl . -read "/Users/$console_user" NFSHomeDirectory | /usr/bin/sed -n -e 's/^NFSHomeDirectory: //p' -e '/^NFSHomeDirectory:$/{n;s/^ //p;}')"
if [ -z "$user_home" ] || [ ! -d "$user_home" ]; then
    log "could not find the home folder of $console_user; example commands not added"
    exit 0
fi

# Runs a command as the console user, in their login session so that defaults
# reaches their preferences daemon. Run by hand by that user, it runs directly.
my_uid="$(/usr/bin/id -u)"
run_as_user() {
    if [ "$my_uid" = "0" ]; then
        /bin/launchctl asuser "$console_uid" /usr/bin/sudo -u "$console_user" "$@"
    elif [ "$my_uid" = "$console_uid" ]; then
        "$@"
    else
        return 1
    fi
}

# Any file at the path, even one that does not parse, is the user's: a
# hand-edited commands file with a typo must not be replaced by the examples.
prefs_file="$user_home/Library/Preferences/$PREFS_DOMAIN.plist"
if [ -e "$prefs_file" ] || [ -L "$prefs_file" ]; then
    log "$console_user already has $prefs_file; left as it is"
    exit 0
fi

run_as_user /usr/bin/defaults read "$PREFS_DOMAIN" > /dev/null 2>&1
status=$?
if [ "$status" -eq 0 ]; then
    log "$console_user already has $PREFS_DOMAIN preferences; left as they are"
    exit 0
fi

run_as_user /usr/bin/defaults import "$PREFS_DOMAIN" "$EXAMPLE"
status=$?
if [ "$status" -ne 0 ]; then
    log "importing the example commands for $console_user failed (status $status)"
    exit 0
fi

log "added the example commands for $console_user: $prefs_file"
exit 0
