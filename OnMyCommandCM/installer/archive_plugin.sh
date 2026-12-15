#!/bin/bash
# archive_plugin.sh - archives OnMyCommandCM.plugin for the installer package.
#
# Usage: ./archive_plugin.sh [more xcodebuild arguments...]
#   Runs "xcodebuild archive" of the OnMyCommandCM scheme of CommandWorkshop.xcworkspace
#   (Release, universal) into build/OnMyCommandCM.xcarchive beside this script. That is
#   the ARTIFACTS_DIR both installer documents name, relative to themselves:
#     build/OnMyCommandCM.xcarchive/Products/Library/Contextual Menu Items
#   Further arguments go to xcodebuild as given, for example CODE_SIGN_IDENTITY=-.
#
# Signing comes from the project's Release settings (on the release Mac,
# Common/OmcDistribution.xcconfig). The script reports what it got; the
# distribution document's payload checks decide whether it is good enough.

SCRIPT_DIR="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
if [ -z "$SCRIPT_DIR" ]; then
    echo "archive_plugin.sh: cannot find the folder of this script" >&2
    exit 1
fi

REPO_DIR="$(CDPATH= cd -P -- "$SCRIPT_DIR/../.." && pwd)"
if [ -z "$REPO_DIR" ] || [ ! -d "$REPO_DIR/CommandWorkshop.xcworkspace" ]; then
    echo "archive_plugin.sh: CommandWorkshop.xcworkspace not found two folders above $SCRIPT_DIR" >&2
    exit 1
fi

ARCHIVE="$SCRIPT_DIR/build/OnMyCommandCM.xcarchive"
PLUGIN="$ARCHIVE/Products/Library/Contextual Menu Items/OnMyCommandCM.plugin"
FRAMEWORK="$PLUGIN/Contents/Frameworks/Command.framework"

# A previous archive is removed first, so a failed run cannot leave an old plug-in
# in place for the installer documents to package
if [ -e "$ARCHIVE" ]; then
    case "$ARCHIVE" in
        "$SCRIPT_DIR"/build/*.xcarchive) ;;
        *)
            echo "archive_plugin.sh: refusing to remove unexpected path $ARCHIVE" >&2
            exit 1
            ;;
    esac
    /bin/rm -rf "$ARCHIVE"
    remove_status=$?
    if [ "$remove_status" -ne 0 ] || [ -e "$ARCHIVE" ]; then
        echo "archive_plugin.sh: cannot remove the previous archive $ARCHIVE" >&2
        exit 1
    fi
fi

echo "Archiving OnMyCommandCM (Release) into $ARCHIVE"
/usr/bin/xcodebuild -workspace "$REPO_DIR/CommandWorkshop.xcworkspace" \
    -scheme OnMyCommandCM -configuration Release \
    -destination "generic/platform=macOS" \
    -archivePath "$ARCHIVE" archive "$@"
archive_status=$?
if [ "$archive_status" -ne 0 ]; then
    echo "archive_plugin.sh: xcodebuild archive failed (exit $archive_status)" >&2
    exit "$archive_status"
fi

if [ ! -f "$PLUGIN/Contents/Info.plist" ]; then
    echo "archive_plugin.sh: the archive succeeded but has no plug-in at $PLUGIN" >&2
    exit 1
fi

plugin_version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$PLUGIN/Contents/Info.plist")"
version_status=$?
if [ "$version_status" -ne 0 ] || [ -z "$plugin_version" ]; then
    echo "archive_plugin.sh: cannot read the plug-in version from $PLUGIN/Contents/Info.plist" >&2
    exit 1
fi

plugin_archs="$(/usr/bin/lipo -archs "$PLUGIN/Contents/MacOS/OnMyCommandCM")"
archs_status=$?
if [ "$archs_status" -ne 0 ] || [ -z "$plugin_archs" ]; then
    echo "archive_plugin.sh: cannot read the architectures of the plug-in executable" >&2
    exit 1
fi

/usr/bin/codesign --verify --strict --deep "$PLUGIN"
verify_status=$?
if [ "$verify_status" -ne 0 ]; then
    echo "archive_plugin.sh: the archived plug-in's code signature does not verify" >&2
    exit 1
fi

# Prints the signing authority (or ad hoc), the runtime flag and the timestamp of one bundle
report_signature() {
    local _label="$1"
    local _details
    _details="$(/usr/bin/codesign -dvv "$2" 2>&1)"
    local _details_status=$?
    if [ "$_details_status" -ne 0 ]; then
        echo "  $_label: cannot read the signature"
        return 1
    fi
    local _authority="$(printf '%s\n' "$_details" | /usr/bin/sed -n 's/^Authority=//p' | /usr/bin/head -1)"
    if [ -z "$_authority" ]; then
        _authority="ad hoc (no certificate)"
    fi
    local _runtime="no"
    case "$_details" in
        *"(runtime)"* | *"(runtime,"* | *",runtime)"* | *",runtime,"*) _runtime="yes" ;;
    esac
    local _timestamp="$(printf '%s\n' "$_details" | /usr/bin/sed -n 's/^Timestamp=//p')"
    if [ -z "$_timestamp" ]; then
        _timestamp="none"
    fi
    echo "  $_label: $_authority; hardened runtime: $_runtime; secure timestamp: $_timestamp"
    return 0
}

echo ""
echo "Archived: $PLUGIN"
echo "  version: $plugin_version"
echo "  architectures: $plugin_archs"
report_signature "plug-in" "$PLUGIN"
report_signature "Command.framework" "$FRAMEWORK"
echo ""
echo "Next, from $SCRIPT_DIR:"
echo "  local test package:   /bin/sh makepkg-local.sh"
echo "  distribution package: <pkgbuilder> build OnMyCommandCM.pkgbld --identity \"Developer ID Installer: ...\""
exit 0
