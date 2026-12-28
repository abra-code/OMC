#!/bin/bash
# Tools/write-framework-licenses.sh - the "Write licenses" build phase of the CommandFramework target
# (CommandFramework/Command.xcodeproj): writes the licenses of the code linked into Command.framework
# into its Resources/Licenses (write-licenses.sh beside this script), before Xcode signs it.
#
# Usage: Xcode runs it, with the target's build settings in the environment.
# The licenses of the Swift packages are in their checkouts, SourcePackages/checkouts in the derived
# data folder. No build setting names that folder: it is looked for from BUILD_DIR upwards, which is at
# another depth in an archive build.
# Exit status: 0 written, 1 failed.

if [ -z "$BUILD_DIR" ] || [ -z "$TARGET_BUILD_DIR" ] || [ -z "$UNLOCALIZED_RESOURCES_FOLDER_PATH" ]; then
    printf 'error: BUILD_DIR, TARGET_BUILD_DIR and UNLOCALIZED_RESOURCES_FOLDER_PATH are not set: this is a build phase, run by Xcode\n' >&2
    exit 1
fi
script_folder="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"

folder="$BUILD_DIR"
while [ "${folder%/*}" != "$folder" ] && [ -n "${folder%/*}" ] && [ ! -d "$folder/SourcePackages/checkouts" ]; do
    folder="${folder%/*}"
done
checkouts="$folder/SourcePackages/checkouts"
if [ ! -d "$checkouts" ]; then
    printf 'error: no SourcePackages/checkouts in %s or a folder above it, for the licenses of the Swift packages: build in the derived data folder, without a build location or a packages folder of your own\n' "$BUILD_DIR" >&2
    exit 1
fi

/bin/bash "$script_folder/write-licenses.sh" "$checkouts" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Licenses"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'error: the licenses of Command.framework could not be written (write-licenses.sh status %s)\n' "$status" >&2
    exit 1
fi
exit 0
