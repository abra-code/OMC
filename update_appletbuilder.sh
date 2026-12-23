#!/bin/bash
# update_appletbuilder.sh - Sync bundled resources in AppletBuilder.app
#
# Updates:
#   0a. ActionUI checkout next to OMC (../ActionUI) - when missing, offers to clone the latest
#      tagged release from GitHub; a checkout this script cloned is moved to a newer tag when one
#      exists; any other checkout is used as is
#   0. CommandApplet — builds universal (arm64 + x86_64) Release binary and Command.framework
#   0b. Embedded Python - when Contents/Library/Python is missing (a fresh clone), offers to build
#      the CommandPythonApplet target and copy its Python in; an existing Python is left as is
#      unless --update-python is given
#   1. ActionUIViewer — built from the Apps/ActionUIViewer aggregator package (links core + add-ons);
#      that one SPM build also produces the core and add-on documentation bundles + the Python verifier
#      schemas are copied from source (core + each Add-ons/*/Schemas)
#   1b. actionui-verify — the Swift ActionUI verifier (ActionUI's Apps/ActionUIVerifier), universal,
#      into Contents/Helpers; AppletBuilder prefers it over the Python verifier, which stays as fallback
#   2. mistune (markdown-to-HTML converter)
#   2b. Python thinning toolkit - checks AppletBuilder's own thin_applet_python.py and vendors
#      the three Python-Embedding tools it drives into Contents/Library/python_thinning
#   2c. icedit (the checkout next to OMC, ../icedit), which makes an applet's flat Linux icon from its
#      .icon, into Contents/Library/icedit
#   3. OMC documentation
#   3b. The agent skill (Skill/build_skill.py, which writes each flavor's SKILL.md into the bundle)
#   4. ActionUI documentation (from the built ActionUIDocumentation bundle)
#   4b. ActionUI add-on documentation (from each built add-on documentation bundle)
#   5. Validates ElementTemplates.json against Elements/
#   6. Thins Python distribution (strips .pyc files)
#   7. Removes build junk (.DS_Store, __pycache__, tool caches) before signing
#   8. Codesigns AppletBuilder.app (ad-hoc)
#
# Usage:
#   ./update_appletbuilder.sh [--update-python] [OMC_ROOT]
#   ./update_appletbuilder.sh --help
#
# Run ./update_appletbuilder.sh --help for the options.

print_usage() {
    /bin/cat <<'USAGE'
Usage: update_appletbuilder.sh [options] [OMC_ROOT]

Builds CommandApplet and ActionUI's tools, syncs the resources and documentation
bundled in Distribution/AppletBuilder.app, and codesigns the app (ad-hoc).

OMC_ROOT defaults to the folder that holds this script.

ActionUI is built from the checkout next to OMC (../ActionUI). When there is
none, the script offers to clone the latest tagged release from
github.com/abra-code/ActionUI there, and on later runs moves that clone to a
newer release when one exists. A checkout on a branch, or with local changes,
is used as is.

Options:
  --update-python   Rebuild the embedded Python (Contents/Library/Python) from
                    the latest stable Python release and replace the existing
                    one. Without it, Python is built only when the app has none,
                    and only after a prompt. The build compiles Python, OpenSSL
                    and liblzma from source and takes a while.
  -h, --help        Show this help and exit.
USAGE
}

# Parse options
UPDATE_PYTHON=0
while [[ "$1" == -* ]]; do
    case "$1" in
        --update-python) UPDATE_PYTHON=1; shift ;;
        -h|--help) print_usage; exit 0 ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Run $0 --help for the options." >&2
            exit 1
            ;;
    esac
done

OMC_ROOT="${1:-$(cd "$(/usr/bin/dirname "$0")" && pwd)}"
APPLET_BUILDER="$OMC_ROOT/Distribution/AppletBuilder.app"
DEST_DOCS="$APPLET_BUILDER/Contents/Resources/Documentation"
DEST_MISTUNE="$APPLET_BUILDER/Contents/Library/mistune"
DEST_PYTHON="$APPLET_BUILDER/Contents/Library/Python"
DEST_PACKAGES="$APPLET_BUILDER/Contents/Library/Packages"
DEST_HELPERS="$APPLET_BUILDER/Contents/Helpers"
ACTIONUI_BUILD="$OMC_ROOT/.build/ActionUI"

# Checkout next to OMC: Command.xcodeproj refers to it by this relative path, so it cannot live
# anywhere else. Section 0a clones it when missing.
ACTIONUI_ROOT="$OMC_ROOT/../ActionUI"
ACTIONUI_URL="https://github.com/abra-code/ActionUI.git"

ACTIONUI_DOCS="$ACTIONUI_ROOT/Documentation"
# The add-on-aware preview tool is its own aggregator package (links core + add-ons). Building it
# also builds the core + add-on documentation bundles, so OMC gets the viewer and all docs in one build.
ACTIONUI_VIEWER_PKG="$ACTIONUI_ROOT/Apps/ActionUIViewer"
OMC_DOCS="$OMC_ROOT/Documentation"
OMC_WORKSPACE="$OMC_ROOT/CommandWorkshop.xcworkspace"
COMMANDAPPLET_BUILD="$OMC_ROOT/.build/CommandApplet"
# Holds the programs copied below, without their debugging entries, and their dSYMs
COMMANDAPPLET_ARCHIVE="$COMMANDAPPLET_BUILD/OMC-Distribution.xcarchive"
# AppletBuilder signs itself with its own copy (signing changes no script file in the bundle)
CODESIGN_SCRIPT="$APPLET_BUILDER/Contents/Resources/Scripts/codesign_applet.sh"

# ── Colors ──
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m' # No Color

# Helper: compare two files, returns 0 if identical
files_match() {
    [ -f "$2" ] && /usr/bin/diff -q "$1" "$2" > /dev/null 2>&1
}

# Helper: strip the debugging entries of a program SwiftPM built, as archiving does for the programs
# Xcode builds; the function names stay. Its dSYMs stay beside the build of each architecture; keep
# those of a release. strip warns that it invalidates the signature; the app is signed at the end anyway.
strip_program() {
    local strip_output
    strip_output="$(/usr/bin/xcrun strip -S "$1" 2>&1)"
    local strip_rc=$?
    if [ "$strip_rc" -ne 0 ]; then
        echo -e "  ${RED}Failed to strip $1 (status $strip_rc):${NC}"
        printf '%s\n' "$strip_output"
    fi
    return "$strip_rc"
}

# Helper: print the directory holding a SwiftPM resource bundle's files. The swiftbuild backend
# (used by Swift 6.4 here) writes macOS-layout bundles with the files under Contents/Resources;
# the older native backend put them at the bundle root. Accept either.
bundle_resources_dir() {
    if [ -d "$1/Contents/Resources" ]; then
        printf '%s\n' "$1/Contents/Resources"
    else
        printf '%s\n' "$1"
    fi
}

# Helper: run "xcrun swift build" with the given arguments, quietly. On success nothing is printed.
# On failure prints "Failed to build $1", then the build's output (stdout and stderr, where SwiftPM
# puts dependency-resolution errors) without the progress lines, and returns the build's status.
# The remaining arguments go to swift build. Progress lines come in two forms: the native engine's
# "[n/m] Compiling ..." and the Swift Build engine's (the default under Xcode 27) bare "[n / m]",
# whose spaces are U+2009 thin spaces, so the pattern allows anything between the numbers.
quiet_swift_build() {
    local _label="$1"
    shift
    local _log
    _log="$(/usr/bin/mktemp)"
    local _mktemp_rc=$?
    if [ "$_mktemp_rc" -ne 0 ] || [ -z "$_log" ]; then
        echo -e "  ${RED}Cannot create a temporary file for the $_label build log${NC}"
        return 1
    fi
    /usr/bin/xcrun swift build "$@" > "$_log" 2>&1
    local _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo -e "  ${RED}Failed to build $_label:${NC}"
        /usr/bin/grep -v -E '^\[[0-9]+[^]]*/[^]]*[0-9]+\]( |$)' "$_log" | /usr/bin/sed 's/^/    /'
    fi
    /bin/rm -f "$_log"
    return "$_rc"
}

# Helper: download mistune $1 from PyPI and install it into $DEST_MISTUNE.
# Returns 0 on success (and sets the global 'updated'), non-zero on failure. A missing
# LICENSE returns non-zero after the code is installed, so 'updated' is set then too.
# Uses the embedded Python's pip, not /usr/bin/pip3: mistune runs on the embedded
# Python, and pip only offers releases whose requires_python the running interpreter
# meets (mistune 3.4.0 needs 3.10+, /usr/bin/pip3 is 3.9). -I ignores the user's PYTHON* variables
# and site-packages; -B keeps pip from writing
# .pyc files into the bundle.
install_mistune() {
    local version="$1"
    local bundled_python="$DEST_PYTHON/bin/python3"
    if [ ! -x "$bundled_python" ]; then
        echo -e "  ${RED}Embedded Python not found at: $bundled_python (see section 0b)${NC}"
        return 1
    fi
    local tmp_dir=$(/usr/bin/mktemp -d)
    # An empty --target makes pip install into the embedded Python's own site-packages.
    if [ -z "$tmp_dir" ] || [ ! -d "$tmp_dir" ]; then
        echo -e "  ${RED}Failed to create a temporary directory for mistune${NC}"
        return 1
    fi
    local pip_output=$("$bundled_python" -I -B -m pip install --disable-pip-version-check --no-compile \
        --target="$tmp_dir" --no-deps mistune=="$version" 2>&1)
    if [ ! -d "$tmp_dir/mistune" ]; then
        echo -e "  ${RED}Failed to download mistune $version${NC}"
        printf '%s\n' "$pip_output" | /usr/bin/sed 's/^/    /'
        /bin/rm -rf "$tmp_dir"
        return 1
    fi
    /bin/mkdir -p "$(/usr/bin/dirname "$DEST_MISTUNE")"
    /bin/rm -rf "$DEST_MISTUNE"
    /bin/cp -R "$tmp_dir/mistune" "$DEST_MISTUNE"
    local cp_rc=$?
    # mistune's BSD license has to ship with its code, but pip keeps it in the dist-info
    # folder, which is not copied above. Carry it into the package folder, where git tracks it.
    local license_src
    local license_rc
    if [ "$cp_rc" -eq 0 ]; then
        license_src=$(/usr/bin/find "$tmp_dir" -maxdepth 3 -path '*.dist-info/*' -type f -name 'LICENSE*' | /usr/bin/head -n 1)
        if [ -n "$license_src" ]; then
            /bin/cp "$license_src" "$DEST_MISTUNE/LICENSE"
            license_rc=$?
        fi
    fi
    /bin/rm -rf "$tmp_dir"
    if [ "$cp_rc" -ne 0 ]; then
        echo -e "  ${RED}Failed to copy mistune to: $DEST_MISTUNE${NC}"
        return 1
    fi
    # Clean up bytecode
    /usr/bin/find "$DEST_MISTUNE" -name "__pycache__" -type d -exec /bin/rm -rf {} + 2>/dev/null
    echo -e "  ${GREEN}Installed mistune $version${NC}"
    updated=1
    # The code is in place either way, so a license problem is reported, not rolled back.
    if [ -z "$license_src" ]; then
        echo -e "  ${RED}No LICENSE file in the mistune $version package; $DEST_MISTUNE/LICENSE is missing${NC}"
        return 1
    fi
    if [ "$license_rc" -ne 0 ]; then
        echo -e "  ${RED}Failed to copy mistune's LICENSE to: $DEST_MISTUNE${NC}"
        return 1
    fi
    return 0
}

# Helper: print the newest version tag of ActionUI on GitHub. Tags are "0.9.5" or, for older
# releases, "v0.9.1"; the "v" is ignored when comparing. Returns non-zero, with git's output on
# stderr, when the tags cannot be read.
latest_actionui_tag() {
    local refs
    refs=$(/usr/bin/git ls-remote --tags --refs "$ACTIONUI_URL" 2>&1)
    local ls_rc=$?
    if [ "$ls_rc" -ne 0 ]; then
        printf '%s\n' "$refs" | /usr/bin/sed 's/^/    /' >&2
        return 1
    fi
    local tag="$(printf '%s\n' "$refs" \
        | /usr/bin/sed -E -n 's|^[0-9a-f]+[[:space:]]+refs/tags/(v?)([0-9]+(\.[0-9]+)*)$|\2 \1\2|p' \
        | /usr/bin/sort -V -k1,1 | /usr/bin/tail -n 1 | /usr/bin/cut -d ' ' -f 2)"
    if [ -z "$tag" ]; then
        echo "    No version tags found at: $ACTIONUI_URL" >&2
        return 1
    fi
    printf '%s\n' "$tag"
}

# Helper: returns 0 when version tag $2 is newer than version tag $1 (a leading "v" is ignored).
actionui_tag_is_newer() {
    local current="${1#v}"
    local candidate="${2#v}"
    if [ "$current" = "$candidate" ]; then
        return 1
    fi
    local newest="$(printf '%s\n%s\n' "$current" "$candidate" | /usr/bin/sort -V | /usr/bin/tail -n 1)"
    [ "$newest" = "$candidate" ]
}

updated=0

echo "Updating AppletBuilder resources..."
echo ""

# ════════════════════════════════════════════════════════════
# 0a. ActionUI checkout next to OMC
# ════════════════════════════════════════════════════════════
# Command.xcodeproj (step 0) and the ActionUI tools (step 1) both build from ../ActionUI. When it
# is missing, offer to clone the latest tagged release there; it is a permanent folder outside
# this repository, so only after a prompt. A checkout this script cloned is recognized by being
# clean, detached exactly at a version tag, with GitHub's ActionUI as origin; it is moved to a
# newer tag when one exists. Any other checkout (on a branch, with local changes, or from another
# remote) is someone's working copy and is used as is, without asking GitHub anything.

echo "── Checking the ActionUI checkout ──"

if [ ! -e "$ACTIONUI_ROOT" ]; then
    echo -e "  ${YELLOW}ActionUI not found at: $ACTIONUI_ROOT${NC}"
    echo "  OMC builds against an ActionUI checkout next to it and cannot be built without one."
    latest_tag=$(latest_actionui_tag)
    tag_rc=$?
    if [ "$tag_rc" -ne 0 ]; then
        echo -e "  ${RED}Could not read ActionUI's release tags from: $ACTIONUI_URL${NC}"
        echo "  Check the network, or clone ActionUI yourself into: $ACTIONUI_ROOT"
        exit 1
    fi
    read -p "  Clone ActionUI $latest_tag from GitHub into $ACTIONUI_ROOT? [y/N] " answer
    if [ "$answer" != "y" ] && [ "$answer" != "Y" ]; then
        echo -e "  ${YELLOW}Not cloned. Run this script again and answer y, or clone ActionUI yourself into:${NC}"
        echo "  $ACTIONUI_ROOT"
        exit 1
    fi
    # Clone, then check out the tag: "clone --branch <annotated tag>" warns "is not a commit!".
    # Until the checkout is done, the clone sits on a branch with no files, and at ../ActionUI the
    # next run would take it for a working copy. So it is made in a staging folder and moved into
    # place only when complete; a failed or interrupted run leaves nothing at ../ActionUI, and the
    # staging folder (this script's own name) is removed before the next attempt.
    clone_staging="$ACTIONUI_ROOT.partial-clone"
    /bin/rm -rf "$clone_staging"
    /usr/bin/git clone --quiet --no-checkout "$ACTIONUI_URL" "$clone_staging"
    clone_rc=$?
    if [ "$clone_rc" -ne 0 ]; then
        /bin/rm -rf "$clone_staging"
        echo -e "  ${RED}Cloning ActionUI failed (status $clone_rc)${NC}"
        exit 1
    fi
    /usr/bin/git -C "$clone_staging" -c advice.detachedHead=false checkout --quiet "$latest_tag"
    checkout_rc=$?
    if [ "$checkout_rc" -ne 0 ]; then
        /bin/rm -rf "$clone_staging"
        echo -e "  ${RED}Checking out ActionUI $latest_tag failed (status $checkout_rc)${NC}"
        exit 1
    fi
    /bin/mv "$clone_staging" "$ACTIONUI_ROOT"
    mv_rc=$?
    if [ "$mv_rc" -ne 0 ]; then
        echo -e "  ${RED}Failed to move the ActionUI clone into place: $ACTIONUI_ROOT${NC}"
        echo "  The complete clone is at: $clone_staging"
        exit 1
    fi
    echo -e "  ${GREEN}Cloned ActionUI $latest_tag${NC}"
elif [ -e "$ACTIONUI_ROOT/.git" ]; then
    current_tag=$(/usr/bin/git -C "$ACTIONUI_ROOT" describe --tags --exact-match HEAD 2>/dev/null)
    describe_rc=$?
    /usr/bin/git -C "$ACTIONUI_ROOT" symbolic-ref -q HEAD > /dev/null 2>&1
    symbolic_rc=$?
    origin_url=$(/usr/bin/git -C "$ACTIONUI_ROOT" remote get-url origin 2>/dev/null)
    # A clone of a tag: HEAD exactly at a version tag and detached (symbolic-ref fails then),
    # with GitHub's ActionUI as origin.
    tag_clone=0
    if [ "$describe_rc" -eq 0 ] && [ "$symbolic_rc" -ne 0 ]; then
        if [ "$origin_url" = "$ACTIONUI_URL" ] || [ "$origin_url" = "${ACTIONUI_URL%.git}" ]; then
            tag_clone=1
        fi
    fi
    if [ "$tag_clone" -eq 1 ]; then
        local_changes=$(/usr/bin/git -C "$ACTIONUI_ROOT" status --porcelain 2>&1)
        status_rc=$?
        if [ "$status_rc" -ne 0 ] || [ -n "$local_changes" ]; then
            echo -e "  ${YELLOW}ActionUI $current_tag has local changes, so it is not updated: $ACTIONUI_ROOT${NC}"
            tag_clone=0
        fi
    else
        echo -e "  ${GREEN}Using the ActionUI working copy at: $ACTIONUI_ROOT${NC}"
    fi
    if [ "$tag_clone" -eq 1 ]; then
        latest_tag=$(latest_actionui_tag)
        tag_rc=$?
        if [ "$tag_rc" -ne 0 ]; then
            echo -e "  ${YELLOW}Could not check GitHub for a newer ActionUI; using $current_tag${NC}"
        else
            actionui_tag_is_newer "$current_tag" "$latest_tag"
            newer_rc=$?
            if [ "$newer_rc" -ne 0 ]; then
                echo -e "  ${GREEN}ActionUI $current_tag is the latest release${NC}"
            else
                echo "  Updating ActionUI from $current_tag to $latest_tag..."
                /usr/bin/git -C "$ACTIONUI_ROOT" fetch --quiet --tags origin
                fetch_rc=$?
                if [ "$fetch_rc" -ne 0 ]; then
                    echo -e "  ${RED}Fetching ActionUI's tags failed (status $fetch_rc)${NC}"
                    exit 1
                fi
                /usr/bin/git -C "$ACTIONUI_ROOT" -c advice.detachedHead=false checkout --quiet "$latest_tag"
                checkout_rc=$?
                if [ "$checkout_rc" -ne 0 ]; then
                    echo -e "  ${RED}Checking out ActionUI $latest_tag failed (status $checkout_rc): $ACTIONUI_ROOT${NC}"
                    exit 1
                fi
                echo -e "  ${GREEN}Updated ActionUI to $latest_tag${NC}"
            fi
        fi
    fi
elif [ -d "$ACTIONUI_ROOT" ]; then
    echo -e "  ${GREEN}Using the ActionUI folder at: $ACTIONUI_ROOT${NC}"
else
    echo -e "  ${RED}Not a folder: $ACTIONUI_ROOT${NC}"
    echo "  OMC builds against an ActionUI checkout at that path. Move the item away and run again."
    exit 1
fi

echo ""

# ════════════════════════════════════════════════════════════
# 0. Build CommandApplet — Command.framework + binary (universal)
# ════════════════════════════════════════════════════════════

echo "── Building CommandApplet (universal) ──"

if [ ! -d "$OMC_WORKSPACE" ]; then
    echo -e "  ${RED}OMC workspace not found at: $OMC_WORKSPACE${NC}"
    exit 1
fi

# Archived, not only built: archiving is what strips the debugging entries from the programs (they
# name every object file by its path on this Mac; the function names stay, see STRIP_STYLE in
# Common/OmcProjectRelease.xcconfig) and puts the dSYMs in the archive; keep those of a release, the
# next run replaces them. A plain build with DEPLOYMENT_POSTPROCESSING=YES strips too, but it also runs the copy
# phases meant for installing, into /usr/share/man of this Mac.
echo "  Running xcodebuild archive..."
# The previous archive goes first, so a failed run cannot leave its programs to be copied below
/bin/rm -rf "$COMMANDAPPLET_ARCHIVE"
if [ -e "$COMMANDAPPLET_ARCHIVE" ]; then
    echo -e "  ${RED}Failed to remove the previous archive: $COMMANDAPPLET_ARCHIVE${NC}"
    exit 1
fi
build_log_file=$(/usr/bin/mktemp)
/usr/bin/xcodebuild \
    -workspace "$OMC_WORKSPACE" \
    -scheme "OMC Distribution" \
    -configuration Release \
    -destination "generic/platform=macOS" \
    -derivedDataPath "$COMMANDAPPLET_BUILD" \
    -archivePath "$COMMANDAPPLET_ARCHIVE" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    archive > "$build_log_file" 2>&1
xcode_rc=$?

if [ "$xcode_rc" -ne 0 ]; then
    echo -e "  ${RED}Archiving CommandApplet failed:${NC}"
    /bin/cat "$build_log_file"
    /bin/rm -f "$build_log_file"
    exit 1
fi
/bin/rm -f "$build_log_file"

COMMANDAPPLET_APP="$COMMANDAPPLET_ARCHIVE/Products/Applications/CommandApplet.app"
if [ ! -d "$COMMANDAPPLET_APP" ]; then
    echo -e "  ${RED}Archive succeeded but CommandApplet.app not found at: $COMMANDAPPLET_APP${NC}"
    exit 1
fi

# Copy Command.framework, the archive's own copy: the one embedded in the app has no Headers
src_fw="$COMMANDAPPLET_ARCHIVE/Products/@rpath/Command.framework"
dst_fw="$APPLET_BUILDER/Contents/Frameworks/Command.framework"

if [ ! -d "$src_fw" ]; then
    echo -e "  ${RED}Command.framework not found in the archive: $src_fw${NC}"
    exit 1
fi

/bin/mkdir -p "$(/usr/bin/dirname "$dst_fw")"
# Before 6.0 the engine was Abracode.framework: a checkout updated then still has it (Frameworks is
# not in git), and nothing links it any more
/bin/rm -rf "$dst_fw" "$APPLET_BUILDER/Contents/Frameworks/Abracode.framework"
/bin/cp -Rp "$src_fw" "$dst_fw"
cp_rc=$?
if [ "$cp_rc" -ne 0 ]; then
    echo -e "  ${RED}Failed to copy Command.framework to: $dst_fw${NC}"
    exit 1
fi
echo -e "  ${GREEN}Updated: Command.framework${NC}"
updated=1

# Copy CommandApplet binary → AppletBuilder binary
src_bin="$COMMANDAPPLET_APP/Contents/MacOS/CommandApplet"
dst_bin="$APPLET_BUILDER/Contents/MacOS/AppletBuilder"

if [ ! -f "$src_bin" ]; then
    echo -e "  ${RED}CommandApplet binary not found: $src_bin${NC}"
    exit 1
fi

/bin/mkdir -p "$(/usr/bin/dirname "$dst_bin")"
/bin/cp -p "$src_bin" "$dst_bin"
cp_rc=$?
if [ "$cp_rc" -ne 0 ]; then
    echo -e "  ${RED}Failed to copy CommandApplet binary to: $dst_bin${NC}"
    exit 1
fi
echo -e "  ${GREEN}Updated: MacOS/AppletBuilder (from CommandApplet binary)${NC}"
updated=1

echo ""

# ════════════════════════════════════════════════════════════
# 0b. Embedded Python (from the CommandPythonApplet target)
# ════════════════════════════════════════════════════════════
# Contents/Library/Python is not in git, so a fresh clone has none. Several AppletBuilder pieces
# run on it, and so do the mistune install (2) and the thinning (6) below. An existing Python is
# kept as is unless --update-python is given: building one compiles Python, OpenSSL and liblzma
# from source and takes a long time, so without the option it is only offered, with a prompt,
# when the bundle has none. The CommandPythonApplet target's "Build Embedded Python" phase owns the
# build options (latest stable Python) and clones ../Python-Embedding if missing.

# Builds the CommandPythonApplet target and copies its Python into $DEST_PYTHON, replacing any
# Python there. Exits the script on failure; the existing Python is kept unless the copy itself
# fails. Sets the global 'updated' on success.
build_embedded_python() {
    local built_app="$COMMANDAPPLET_BUILD/Build/Products/Release/CommandPythonApplet.app"
    local built_python="$built_app/Contents/Library/Python"
    local python_build_log="$COMMANDAPPLET_BUILD/CommandPythonApplet-build.log"
    local staged_python="$DEST_PYTHON.new"

    /bin/mkdir -p "$COMMANDAPPLET_BUILD"
    # The build phase declares this folder as its output, so Xcode skips the phase while an
    # earlier build's Python is still there. Remove it to make the phase run and pick up the
    # latest Python release.
    /bin/rm -rf "$built_python"
    if [ -e "$built_python" ]; then
        echo -e "  ${RED}Failed to remove the previously built Python at: $built_python${NC}"
        exit 1
    fi

    echo "  Running xcodebuild (log: $python_build_log)..."
    /usr/bin/xcodebuild \
        -workspace "$OMC_WORKSPACE" \
        -scheme "CommandPythonApplet" \
        -configuration Release \
        -derivedDataPath "$COMMANDAPPLET_BUILD" \
        ARCHS="arm64 x86_64" \
        ONLY_ACTIVE_ARCH=NO \
        build > "$python_build_log" 2>&1
    local xcode_rc=$?
    if [ "$xcode_rc" -ne 0 ]; then
        echo -e "  ${RED}CommandPythonApplet build failed. Last lines of the log:${NC}"
        /usr/bin/tail -n 40 "$python_build_log"
        echo "  Full log: $python_build_log"
        exit 1
    fi

    # The phase only warns when Python-Embedding cannot be found or cloned, so the build can
    # succeed without a Python in it. Check before copying.
    if [ ! -x "$built_python/bin/python3" ]; then
        echo -e "  ${RED}CommandPythonApplet built without an embedded Python: $built_python${NC}"
        echo "  Check that ../Python-Embedding exists or can be cloned. Full log: $python_build_log"
        exit 1
    fi

    # Copy next to the destination first, so a failed copy leaves the existing Python in place.
    /bin/mkdir -p "$(/usr/bin/dirname "$DEST_PYTHON")"
    /bin/rm -rf "$staged_python"
    /usr/bin/ditto --norsrc --noextattr --clone "$built_python" "$staged_python"
    local ditto_rc=$?
    if [ "$ditto_rc" -ne 0 ]; then
        /bin/rm -rf "$staged_python"
        echo -e "  ${RED}Failed to copy the embedded Python to: $staged_python${NC}"
        exit 1
    fi
    /bin/rm -rf "$DEST_PYTHON"
    # A folder left behind would make mv put the new Python inside it, and the check below
    # would then run whatever old python3 survived.
    if [ -e "$DEST_PYTHON" ]; then
        echo -e "  ${RED}Failed to remove the existing embedded Python at: $DEST_PYTHON${NC}"
        echo "  The new one is staged at: $staged_python"
        exit 1
    fi
    /bin/mv "$staged_python" "$DEST_PYTHON"
    local mv_rc=$?
    if [ "$mv_rc" -ne 0 ]; then
        echo -e "  ${RED}Failed to move the new embedded Python into place: $DEST_PYTHON${NC}"
        exit 1
    fi

    local new_version
    new_version=$("$DEST_PYTHON/bin/python3" -B -V 2>&1)
    local new_rc=$?
    if [ "$new_rc" -ne 0 ]; then
        echo -e "  ${RED}The copied embedded Python does not run (status $new_rc): $new_version${NC}"
        exit 1
    fi
    echo -e "  ${GREEN}Installed: $new_version${NC}"
    updated=1
}

echo "── Checking embedded Python ──"

# A run interrupted during the copy leaves this staging folder in the bundle, where codesign
# would seal it in. Remove it whether or not Python is rebuilt this time.
/bin/rm -rf "$DEST_PYTHON.new"

if [ -e "$DEST_PYTHON/bin/python3" ] || [ -L "$DEST_PYTHON/bin/python3" ]; then
    python_version=$("$DEST_PYTHON/bin/python3" -B -V 2>&1)
    python_rc=$?
    if [ "$python_rc" -eq 0 ]; then
        echo -e "  ${GREEN}Present: $python_version${NC}"
    else
        echo -e "  ${YELLOW}The embedded Python does not run (status $python_rc): $python_version${NC}"
    fi
    if [ "$UPDATE_PYTHON" -eq 1 ]; then
        echo "  --update-python: rebuilding it from the latest stable Python release..."
        build_embedded_python
    elif [ "$python_rc" -ne 0 ]; then
        echo "  To rebuild it, run this script again with --update-python."
    fi
else
    echo -e "  ${YELLOW}AppletBuilder.app has no embedded Python at: $DEST_PYTHON${NC}"
    if [ "$UPDATE_PYTHON" -eq 1 ]; then
        echo "  --update-python: building it from the latest stable Python release..."
        build_embedded_python
    else
        echo "  AppletBuilder needs it: several of its tools run on Python and will not work without it."
        echo "  It is built from source by the CommandPythonApplet target (Python, OpenSSL, liblzma),"
        echo "  which downloads the sources and takes a while."
        read -p "  Build the embedded Python now? [y/N] " answer
        if [ "$answer" = "y" ] || [ "$answer" = "Y" ]; then
            build_embedded_python
        else
            echo -e "  ${YELLOW}Skipped. AppletBuilder.app will not work fully, and mistune cannot be installed.${NC}"
            echo "  Run this script again and answer y (or pass --update-python), or build the"
            echo "  CommandPythonApplet scheme in CommandWorkshop.xcworkspace and copy its Contents/Library/Python into:"
            echo "  $DEST_PYTHON"
        fi
    fi
fi

echo ""

# ════════════════════════════════════════════════════════════
# 1. ActionUI Tools (build from SPM)
# ════════════════════════════════════════════════════════════

echo "── Building ActionUI tools ──"

# Section 0a exits when there is no ActionUI folder, so this is only a guard.
if [ ! -d "$ACTIONUI_ROOT" ]; then
    echo -e "  ${RED}ActionUI not found at: $ACTIONUI_ROOT${NC}"
    echo ""
else
    # Agent scratch directories. Claude Code leaves an empty .claude/.cc-writes in every directory a
    # shell command changes into, and SwiftPM's .copy() resource rules then pack it into the built
    # documentation bundles (section 4 copies only regular files, so it does not reach AppletBuilder.app
    # today; this keeps the build output clean). Remove only that exact pattern: .cc-writes must be empty, and its
    # .claude parent goes only if nothing else is in it (rmdir), so a real .claude with settings or
    # skills stays. Build and git directories are pruned.
    # The list is captured before anything is deleted, so find never walks a tree that is changing.
    ccw_list=$(/usr/bin/find -H "$ACTIONUI_ROOT" \( -name .git -o -name .build \) -prune -o \
        -type d -path '*/.claude/.cc-writes' -empty -print 2>/dev/null)
    if [ -n "$ccw_list" ]; then
        printf '%s\n' "$ccw_list" | while IFS= read -r ccw_dir; do
            /bin/rmdir "$ccw_dir"
            /bin/rmdir "$(/usr/bin/dirname "$ccw_dir")" 2>/dev/null
        done
        ccw_before=$(printf '%s\n' "$ccw_list" | /usr/bin/wc -l | /usr/bin/tr -d ' ')
        ccw_after=$(/usr/bin/find -H "$ACTIONUI_ROOT" \( -name .git -o -name .build \) -prune -o \
            -type d -path '*/.claude/.cc-writes' -empty -print 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
        echo "  Removed $((ccw_before - ccw_after)) .claude/.cc-writes from the ActionUI checkout"
        if [ "$ccw_after" -gt 0 ]; then
            echo -e "  ${YELLOW}$ccw_after .claude/.cc-writes could not be removed from the ActionUI checkout${NC}"
        fi
    fi

    build_failed=0
    ACTIONUI_BUILD_ARM64="$ACTIONUI_BUILD/arm64"
    ACTIONUI_BUILD_X86="$ACTIONUI_BUILD/x86_64"

    # SDK stamp. Under Xcode 27 the default SwiftPM engine (Swift Build) runs the link step without
    # SDKROOT in its environment, and swiftc then records the DEPLOYMENT TARGET as the SDK version
    # in the binary (LC_BUILD_VERSION says "sdk 14.6"), although the code is compiled against the
    # current SDK. AppKit picks its design from that stamp, so such a viewer runs in the pre-Liquid
    # Glass compatibility layout and its previews do not match real applets. The viewer's own
    # Package.swift states both versions to the linker; this script only checks the result, below.
    ACTIONUI_SDK_VERSION="$(/usr/bin/xcrun --sdk macosx --show-sdk-version 2>/dev/null)"
    if [ -z "$ACTIONUI_SDK_VERSION" ]; then
        echo -e "  ${RED}Cannot determine the macOS SDK version (xcrun --sdk macosx --show-sdk-version)${NC}"
        build_failed=1
    fi

    # Executable products — built as universal binaries
    actionui_products=(ActionUIViewer)

    for product in "${actionui_products[@]}"; do
        echo "  Building $product (universal)..."

        # Build for arm64
        quiet_swift_build "$product (arm64)" --package-path "$ACTIONUI_VIEWER_PKG" --scratch-path "$ACTIONUI_BUILD_ARM64" \
            --product "$product" --configuration release --arch arm64
        rc=$?
        if [ "$rc" -ne 0 ]; then
            build_failed=1
            continue
        fi

        # Build for x86_64
        quiet_swift_build "$product (x86_64)" --package-path "$ACTIONUI_VIEWER_PKG" --scratch-path "$ACTIONUI_BUILD_X86" \
            --product "$product" --configuration release --arch x86_64
        rc=$?
        if [ "$rc" -ne 0 ]; then
            build_failed=1
            continue
        fi

        # Create universal binary with lipo
        universal="$ACTIONUI_BUILD/$product"
        /usr/bin/lipo -create \
            "$ACTIONUI_BUILD_ARM64/release/$product" \
            "$ACTIONUI_BUILD_X86/release/$product" \
            -output "$universal"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to create the universal $product${NC}"
            build_failed=1
            continue
        fi

        # Guard the stamp: every slice must say the SDK it was built with, or the tool ships
        # without the current system look (see the SDK stamp note above). A mismatch means the
        # ActionUI checkout predates the linker setting in Apps/ActionUIViewer/Package.swift, or
        # that the setting has stopped working.
        stamped_sdks="$(/usr/bin/xcrun vtool -show-build "$universal" 2>/dev/null | /usr/bin/awk '$1 == "sdk" { print $2 }' | /usr/bin/sort -u | /usr/bin/tr '\n' ' ')"
        if [ "$stamped_sdks" != "$ACTIONUI_SDK_VERSION " ]; then
            echo -e "  ${RED}$product is stamped with SDK '${stamped_sdks% }', expected '$ACTIONUI_SDK_VERSION'${NC}"
            echo "  Check with: xcrun vtool -show-build \"$universal\""
            echo "  The stamp comes from the linker setting in $ACTIONUI_VIEWER_PKG/Package.swift."
            echo "  SwiftPM relinks only when an input or the command line changed. To force it, delete"
            echo "  \"$ACTIONUI_BUILD\" and run this script again."
            build_failed=1
            continue
        fi

        strip_program "$universal"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            build_failed=1
            continue
        fi

        dst="$DEST_HELPERS/$product"
        if files_match "$universal" "$dst"; then
            echo -e "  ${GREEN}$product up to date${NC}"
        else
            /bin/mkdir -p "$DEST_HELPERS"
            /bin/cp "$universal" "$dst"
            cp_rc=$?
            if [ "$cp_rc" -ne 0 ]; then
                echo -e "  ${RED}Failed to copy $product to: $dst${NC}"
                build_failed=1
                continue
            fi
            echo -e "  ${GREEN}Updated: $product${NC}"
            updated=1
        fi
    done

    # actionui-verify - the Swift ActionUI document verifier, from ActionUI's Apps/ActionUIVerifier.
    # It is a package of its own, so it builds apart from the viewer, into its own scratch paths.
    # Only the binary is installed: AppletBuilder runs it with --schemas pointing at the Python
    # verifier's schemas/ (copied below), so both verifiers read one copy, and the tool's resource
    # bundle - a second copy of the same schemas - is left out. There is no SDK stamp check: a
    # command-line tool has no AppKit look to pick.
    ACTIONUI_VERIFY_PKG="$ACTIONUI_ROOT/Apps/ActionUIVerifier"
    ACTIONUI_VERIFY_BUILD_ARM64="$ACTIONUI_BUILD/verifier-arm64"
    ACTIONUI_VERIFY_BUILD_X86="$ACTIONUI_BUILD/verifier-x86_64"
    verify_product="actionui-verify"
    verify_ok=1
    if [ ! -d "$ACTIONUI_VERIFY_PKG" ]; then
        echo -e "  ${RED}ActionUI verifier package not found at: $ACTIONUI_VERIFY_PKG${NC}"
        build_failed=1
        verify_ok=0
    fi

    if [ "$verify_ok" -eq 1 ]; then
        echo "  Building $verify_product (universal)..."
        quiet_swift_build "$verify_product (arm64)" --package-path "$ACTIONUI_VERIFY_PKG" --scratch-path "$ACTIONUI_VERIFY_BUILD_ARM64" \
            --product "$verify_product" --configuration release --arch arm64
        rc=$?
        if [ "$rc" -ne 0 ]; then
            build_failed=1
            verify_ok=0
        fi
    fi

    if [ "$verify_ok" -eq 1 ]; then
        quiet_swift_build "$verify_product (x86_64)" --package-path "$ACTIONUI_VERIFY_PKG" --scratch-path "$ACTIONUI_VERIFY_BUILD_X86" \
            --product "$verify_product" --configuration release --arch x86_64
        rc=$?
        if [ "$rc" -ne 0 ]; then
            build_failed=1
            verify_ok=0
        fi
    fi

    if [ "$verify_ok" -eq 1 ]; then
        verify_universal="$ACTIONUI_BUILD/$verify_product"
        /usr/bin/lipo -create \
            "$ACTIONUI_VERIFY_BUILD_ARM64/release/$verify_product" \
            "$ACTIONUI_VERIFY_BUILD_X86/release/$verify_product" \
            -output "$verify_universal"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to create the universal $verify_product${NC}"
            build_failed=1
            verify_ok=0
        fi
    fi

    if [ "$verify_ok" -eq 1 ]; then
        strip_program "$verify_universal"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            build_failed=1
            verify_ok=0
        fi
    fi

    if [ "$verify_ok" -eq 1 ]; then
        verify_dst="$DEST_HELPERS/$verify_product"
        if files_match "$verify_universal" "$verify_dst"; then
            echo -e "  ${GREEN}$verify_product up to date${NC}"
        else
            /bin/mkdir -p "$DEST_HELPERS"
            /bin/cp "$verify_universal" "$verify_dst"
            cp_rc=$?
            if [ "$cp_rc" -ne 0 ]; then
                echo -e "  ${RED}Failed to copy $verify_product to: $verify_dst${NC}"
                build_failed=1
            else
                echo -e "  ${GREEN}Updated: $verify_product${NC}"
                updated=1
            fi
        fi
    fi

    # Documentation bundles — no separate build needed. The ActionUIViewer aggregator package depends
    # on every documentation product (core + each add-on), so the arm64 viewer build above already
    # produced ActionUI_ActionUIDocumentation.bundle and each ActionUI<AddOn>_..Documentation.bundle in
    # its products dir (resources only, no arch dependency). Locate them.
    ACTIONUI_DOC_BUNDLE=$(/usr/bin/find "$ACTIONUI_BUILD_ARM64" -name "ActionUI_ActionUIDocumentation.bundle" -type d 2>/dev/null | /usr/bin/head -1)
    if [ -n "$ACTIONUI_DOC_BUNDLE" ] && [ -d "$ACTIONUI_DOC_BUNDLE" ]; then
        ACTIONUI_DOCS=$(bundle_resources_dir "$ACTIONUI_DOC_BUNDLE")
        ACTIONUI_PRODUCTS_DIR=$(/usr/bin/dirname "$ACTIONUI_DOC_BUNDLE")
        echo -e "  ${GREEN}ActionUI + add-on documentation built (via ActionUIViewer)${NC}"
    else
        echo -e "  ${RED}ActionUIDocumentation bundle not found after building ActionUIViewer${NC}"
        build_failed=1
    fi

    # actionui_remote.py - the ActionUI remote bridge's client, vendored into the Packages folder
    # AppletBuilder copies into applets. Never edited here: ActionUI owns it, and PROTOCOL.md is
    # the contract it implements. omc.py sits beside it and IS ours, so it is not touched.
    echo "  Copying actionui_remote.py..."
    REMOTE_CLIENT_SRC="$ACTIONUI_ROOT/ActionUIRemote/Python/actionui_remote.py"
    REMOTE_CLIENT_DST="$DEST_PACKAGES/actionui_remote.py"
    if [ -f "$REMOTE_CLIENT_SRC" ]; then
        /bin/mkdir -p "$DEST_PACKAGES"
        /bin/cp "$REMOTE_CLIENT_SRC" "$REMOTE_CLIENT_DST"
        cp_rc=$?
        if [ "$cp_rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to copy actionui_remote.py to: $REMOTE_CLIENT_DST${NC}"
            build_failed=1
        else
            echo -e "  ${GREEN}actionui_remote.py vendored${NC}"
        fi
    else
        echo -e "  ${RED}actionui_remote.py not found at: $REMOTE_CLIENT_SRC${NC}"
        build_failed=1
    fi

    # actionui_remote.sh / .zsh - the same client for a handler written in sh or zsh, and the two
    # awk programs the .sh runs. They are vendored beside actionui_remote.py, and all four files
    # go together: the .zsh sources the .sh from its own directory, the .sh reads the two .awk
    # programs from there, and it refuses to load without them rather than failing on the first
    # reply. A shell handler is the one kind that can hold the ActionUI remote token without
    # showing it to `ps`, so these are not a convenience - see Shell/README.md in the ActionUI
    # repository. Owned by ActionUI, never edited here.
    echo "  Copying the shell clients..."
    for shell_client in actionui_remote.sh actionui_remote.zsh actionui_remote_escape.awk actionui_remote_walk.awk; do
        SHELL_CLIENT_SRC="$ACTIONUI_ROOT/ActionUIRemote/Shell/$shell_client"
        SHELL_CLIENT_DST="$DEST_PACKAGES/$shell_client"
        if [ ! -f "$SHELL_CLIENT_SRC" ]; then
            echo -e "  ${RED}$shell_client not found at: $SHELL_CLIENT_SRC${NC}"
            build_failed=1
            continue
        fi

        /bin/mkdir -p "$DEST_PACKAGES"
        /bin/cp "$SHELL_CLIENT_SRC" "$SHELL_CLIENT_DST"
        cp_rc=$?
        if [ "$cp_rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to copy $shell_client to: $SHELL_CLIENT_DST${NC}"
            build_failed=1
            continue
        fi

        # A client is sourced rather than executed, but a handler may well run one as a command;
        # either way a non-executable copy is a trap, and cp does not carry the mode across a
        # plain overwrite. An awk program is read by awk and never run, so it stays data.
        case "$shell_client" in
            *.awk) shell_client_mode=644 ;;
            *)     shell_client_mode=755 ;;
        esac
        /bin/chmod "$shell_client_mode" "$SHELL_CLIENT_DST"
        chmod_rc=$?
        if [ "$chmod_rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to set mode $shell_client_mode on: $SHELL_CLIENT_DST${NC}"
            build_failed=1
            continue
        fi

        echo -e "  ${GREEN}$shell_client vendored${NC}"
    done

    # actionui_remote_testing.py - the fake host omctest stands up for a Python applet's bridge.
    # It sits in Contents/Library, NOT in Packages: Packages is what AppletBuilder copies into
    # every applet, and test scaffolding has no business shipping inside a product.
    echo "  Copying actionui_remote_testing.py..."
    REMOTE_FAKE_SRC="$ACTIONUI_ROOT/ActionUIRemote/Python/actionui_remote_testing.py"
    REMOTE_FAKE_DST="$APPLET_BUILDER/Contents/Library/actionui_remote_testing.py"
    if [ -f "$REMOTE_FAKE_SRC" ]; then
        /bin/cp "$REMOTE_FAKE_SRC" "$REMOTE_FAKE_DST"
        cp_rc=$?
        if [ "$cp_rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to copy actionui_remote_testing.py to: $REMOTE_FAKE_DST${NC}"
            build_failed=1
        else
            echo -e "  ${GREEN}actionui_remote_testing.py vendored${NC}"
        fi
    else
        echo -e "  ${RED}actionui_remote_testing.py not found at: $REMOTE_FAKE_SRC${NC}"
        build_failed=1
    fi

    # omc.py is authored in this repo and must be present for applets to get it.
    if [ ! -f "$DEST_PACKAGES/omc.py" ]; then
        echo -e "  ${RED}omc.py missing from: $DEST_PACKAGES${NC}"
        build_failed=1
    fi

    # Python verifier — copy from Tools/verifier/ next to embedded Python
    echo "  Copying actionui_verifier..."
    VERIFIER_SRC="$ACTIONUI_ROOT/Tools/verifier"
    VERIFIER_DST="$APPLET_BUILDER/Contents/Library/actionui_verifier"
    if [ -d "$VERIFIER_SRC" ]; then
        /bin/mkdir -p "$(/usr/bin/dirname "$VERIFIER_DST")"
        /bin/rm -rf "$VERIFIER_DST"
        /bin/cp -R "$VERIFIER_SRC" "$VERIFIER_DST"
        cp_rc=$?
        if [ "$cp_rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to copy actionui_verifier to: $VERIFIER_DST${NC}"
            build_failed=1
        else
            /usr/bin/find "$VERIFIER_DST" -name "__pycache__" -type d -exec /bin/rm -rf {} + 2>/dev/null

            # Tools/verifier is copied wholesale, so its pytest suite rides along.
            # It is inert at runtime, but it still ships and gets signed into the
            # bundle. Matched by pattern rather than by the one filename that
            # happens to exist today, so an upstream conftest.py or tests/ dir is
            # caught the day it appears instead of silently shipping.
            /usr/bin/find "$VERIFIER_DST" -type d \( -name "tests" -o -name ".pytest_cache" \) -prune -exec /bin/rm -rf {} + 2>/dev/null
            /usr/bin/find "$VERIFIER_DST" -type f \( -name "test_*.py" -o -name "*_test.py" -o -name "conftest.py" -o -name "pytest.ini" \) -delete 2>/dev/null

            # Deletion errors above are discarded, so confirm the payload is
            # actually clean rather than trusting the sweep ran.
            test_left=$(/usr/bin/find "$VERIFIER_DST" \( -type d \( -name "tests" -o -name ".pytest_cache" \) \) -o \( -type f \( -name "test_*.py" -o -name "*_test.py" -o -name "conftest.py" -o -name "pytest.ini" \) \) 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
            if [ "$test_left" -ne 0 ]; then
                echo -e "  ${RED}${test_left} test artifact(s) remain in actionui_verifier and will be signed${NC}"
                build_failed=1
            fi

            # The core element schemas live in ActionUIVerifier/Schemas (shared with the Swift
            # verifier), not in Tools/verifier. The packaged verifier reads them from schemas/
            # next to validate_actionui.py; the add-on schemas go into its add-ons/ below.
            VERIFIER_SCHEMAS_SRC="$ACTIONUI_ROOT/ActionUIVerifier/Schemas"
            if [ -d "$VERIFIER_SCHEMAS_SRC" ]; then
                # A checkout from before the move can keep Tools/verifier/schemas around (git
                # leaves a folder that still holds untracked files such as .DS_Store), and the
                # copy above brings it along; cp -R would then nest Schemas inside it.
                /bin/rm -rf "$VERIFIER_DST/schemas"
                /bin/cp -R "$VERIFIER_SCHEMAS_SRC" "$VERIFIER_DST/schemas"
                cp_rc=$?
                if [ "$cp_rc" -ne 0 ]; then
                    echo -e "  ${RED}Failed to copy ActionUI verifier schemas to: $VERIFIER_DST/schemas${NC}"
                    build_failed=1
                fi
            else
                echo -e "  ${RED}ActionUI verifier schemas not found at: $VERIFIER_SCHEMAS_SRC${NC}"
                build_failed=1
            fi

            echo -e "  ${GREEN}Updated: actionui_verifier${NC}"
            updated=1
        fi
    else
        echo -e "  ${RED}ActionUI verifier source not found at: $VERIFIER_SRC${NC}"
        build_failed=1
    fi

    # ActionUI add-on verifier schemas — copy each Add-ons/*/Schemas into the bundled
    # verifier's reserved schemas/add-ons/<AddOn>/ so it validates add-on element types
    # (e.g. QuickLook) without a --schema-dir flag. The verifier auto-discovers them there.
    ADDONS_SRC="$ACTIONUI_ROOT/Add-ons"
    if [ -d "$ADDONS_SRC" ] && [ -d "$VERIFIER_DST" ]; then
        for addon_dir in "$ADDONS_SRC"/*/; do
            [ -d "$addon_dir" ] || continue
            schema_src="${addon_dir}Schemas"
            [ -d "$schema_src" ] || continue
            addon_name=$(/usr/bin/basename "$addon_dir")
            schema_dst="$VERIFIER_DST/schemas/add-ons/$addon_name"
            /bin/mkdir -p "$schema_dst"
            /bin/cp "$schema_src"/*.json "$schema_dst/" 2>/dev/null
            cp_rc=$?
            if [ "$cp_rc" -ne 0 ]; then
                echo -e "  ${RED}Failed to copy add-on verifier schemas: $addon_name${NC}"
                build_failed=1
            else
                echo -e "  ${GREEN}Add-on verifier schemas: $addon_name${NC}"
            fi
        done
    fi

    if [ "$build_failed" -eq 1 ]; then
        echo -e "  ${RED}Some ActionUI products failed to build${NC}"
        exit 1
    fi
fi

echo ""

# ════════════════════════════════════════════════════════════
# 2. Mistune
# ════════════════════════════════════════════════════════════

echo "── Checking mistune ──"

bundled_version=""
if [ -f "$DEST_MISTUNE/__init__.py" ]; then
    bundled_version=$(/usr/bin/grep '__version__' "$DEST_MISTUNE/__init__.py" | /usr/bin/sed 's/.*"\(.*\)".*/\1/')
fi
echo "  Bundled version: ${bundled_version:-not installed}"

# Check latest version from PyPI
latest_version=$(/usr/bin/curl -s "https://pypi.org/pypi/mistune/json" 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin)['info']['version'])" 2>/dev/null || echo "")

if [ -z "$latest_version" ]; then
    echo -e "  ${YELLOW}Could not check PyPI (no network?)${NC}"
    if [ -z "$bundled_version" ]; then
        echo -e "  ${RED}mistune is not installed and could not be fetched${NC}"
    fi
elif [ -z "$bundled_version" ]; then
    # Not bundled at all: install the latest version without prompting.
    echo "  Latest on PyPI:  $latest_version"
    echo "  mistune not installed; installing $latest_version..."
    install_mistune "$latest_version"
elif [ "$bundled_version" != "$latest_version" ]; then
    # Already installed but out of date: prompt before upgrading.
    echo "  Latest on PyPI:  $latest_version"
    echo -e "  ${YELLOW}Update available: $bundled_version → $latest_version${NC}"
    read -p "  Upgrade mistune to $latest_version? [y/N] " answer
    if [ "$answer" = "y" ] || [ "$answer" = "Y" ]; then
        install_mistune "$latest_version"
    else
        echo "  Skipped"
    fi
else
    echo "  Latest on PyPI:  $latest_version"
    echo -e "  ${GREEN}Up to date${NC}"
fi

echo ""

# ════════════════════════════════════════════════════════════
# 2b. Python thinning toolkit
# ════════════════════════════════════════════════════════════
#
# What the pane's Execute button and `appletbuilder thin-python` run. The front end,
# thin_applet_python.py, is AppletBuilder's own and is edited in place in the bundle;
# the three tools under it are Python-Embedding's, vendored here, which is what lets
# an applet be thinned on a machine with no checkout of that repository.
#
# A missing Python-Embedding is a WARNING, not a failure: the copies already in
# the bundle are committed, so the app keeps working with whatever it shipped
# with. A missing front end is an error - it is committed in the bundle, so its
# absence means the bundle is damaged.

echo "── Checking the Python thinning toolkit ──"

# Its own flag, not build_failed: that one belongs to the ActionUI section, which
# has already tested it and exited by the time this runs, so a 1 written into it
# here would be silently discarded.
thinning_failed=0
DEST_THINNING="$APPLET_BUILDER/Contents/Library/python_thinning"
PYTHON_EMBEDDING="$OMC_ROOT/../Python-Embedding"

/bin/mkdir -p "$DEST_THINNING"
mkdir_rc=$?
if [ "$mkdir_rc" -ne 0 ]; then
    echo -e "  ${RED}Could not create: $DEST_THINNING${NC}"
    thinning_failed=1
else
    THINNING_FRONT_END="$DEST_THINNING/thin_applet_python.py"
    if [ ! -f "$THINNING_FRONT_END" ]; then
        echo -e "  ${RED}thin_applet_python.py not found at: $THINNING_FRONT_END${NC}"
        thinning_failed=1
    else
        /bin/chmod 755 "$THINNING_FRONT_END"
        chmod_rc=$?
        if [ "$chmod_rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to set mode 755 on: $THINNING_FRONT_END${NC}"
            thinning_failed=1
        else
            echo -e "  ${GREEN}thin_applet_python.py present${NC}"
        fi
    fi

    # The generic half. All three go together: thin_with_plan.sh runs
    # thin_python_distribution.sh from its own directory and calls
    # analyze_python_deps.py for the paths a plan resolves to, and the front end
    # only accepts a directory that holds the whole set - so a partial update
    # would leave an analyzer of one version driving an applier of another.
    if [ ! -d "$PYTHON_EMBEDDING" ]; then
        echo -e "  ${YELLOW}Python-Embedding not found at: $PYTHON_EMBEDDING${NC}"
        echo "    Keeping the copies already vendored. Clone it beside OMC to update them:"
        echo "    https://github.com/abra-code/Python-Embedding"
    else
        for thinning_tool in analyze_python_deps.py thin_with_plan.sh thin_python_distribution.sh; do
            THINNING_SRC="$PYTHON_EMBEDDING/$thinning_tool"
            THINNING_DST="$DEST_THINNING/$thinning_tool"
            if [ ! -f "$THINNING_SRC" ]; then
                echo -e "  ${RED}$thinning_tool not found at: $THINNING_SRC${NC}"
                thinning_failed=1
                continue
            fi

            files_match "$THINNING_SRC" "$THINNING_DST"
            match_rc=$?
            if [ "$match_rc" -eq 0 ]; then
                # Same content is not the same as usable: thin_with_plan.sh is
                # EXECUTED by the front end and refuses to run when
                # thin_python_distribution.sh beside it is not executable, so the
                # mode is re-asserted on the unchanged file rather than only on a
                # fresh copy - and checked, like every other mode change here.
                /bin/chmod 755 "$THINNING_DST"
                chmod_rc=$?
                if [ "$chmod_rc" -ne 0 ]; then
                    echo -e "  ${RED}Failed to set mode 755 on: $THINNING_DST${NC}"
                    thinning_failed=1
                    continue
                fi
                echo -e "  ${GREEN}$thinning_tool up to date${NC}"
                continue
            fi

            /bin/cp "$THINNING_SRC" "$THINNING_DST"
            cp_rc=$?
            if [ "$cp_rc" -ne 0 ]; then
                echo -e "  ${RED}Failed to copy $thinning_tool to: $DEST_THINNING${NC}"
                thinning_failed=1
                continue
            fi

            # thin_with_plan.sh execs thin_python_distribution.sh and refuses to
            # run when it is not executable; cp does not carry the mode across an
            # overwrite.
            /bin/chmod 755 "$THINNING_DST"
            chmod_rc=$?
            if [ "$chmod_rc" -ne 0 ]; then
                echo -e "  ${RED}Failed to set mode 755 on: $THINNING_DST${NC}"
                thinning_failed=1
                continue
            fi

            echo -e "  ${GREEN}$thinning_tool vendored${NC}"
            updated=1
        done
    fi
fi

if [ "$thinning_failed" -eq 1 ]; then
    echo -e "  ${RED}The Python thinning toolkit could not be vendored${NC}"
    exit 1
fi

echo ""

# ════════════════════════════════════════════════════════════
# 2c. icedit
# ════════════════════════════════════════════════════════════
#
# The copy in the bundle is committed, so without a checkout it is kept as it is.

echo "── Checking icedit ──"

ICEDIT_SRC="$OMC_ROOT/../icedit"
DEST_ICEDIT="$APPLET_BUILDER/Contents/Library/icedit"
if [ ! -f "$ICEDIT_SRC/icedit" ] || [ ! -d "$ICEDIT_SRC/icon_editor" ] || [ ! -d "$ICEDIT_SRC/templates" ]; then
    if [ ! -f "$DEST_ICEDIT/icedit" ]; then
        echo -e "  ${RED}icedit is missing from $DEST_ICEDIT, and there is no checkout at: $ICEDIT_SRC${NC}"
        exit 1
    fi
    echo -e "  ${YELLOW}icedit not found at: $ICEDIT_SRC${NC}"
    echo "    Keeping the copy already in the app. Clone it beside OMC to update it:"
    echo "    https://github.com/abra-code/icedit"
else
    icedit_stage="$(/usr/bin/mktemp -d)"
    if [ -z "$icedit_stage" ]; then
        echo -e "  ${RED}Failed to create a temporary directory for icedit${NC}"
        exit 1
    fi
    /bin/mkdir -p "$icedit_stage/icedit/icon_editor" "$icedit_stage/icedit/templates" \
        && /bin/cp "$ICEDIT_SRC/icedit" "$ICEDIT_SRC/LICENSE" "$icedit_stage/icedit/" \
        && /bin/cp "$ICEDIT_SRC/icon_editor/"*.py "$icedit_stage/icedit/icon_editor/" \
        && /bin/cp "$ICEDIT_SRC/templates/"*.svg "$icedit_stage/icedit/templates/"
    stage_rc=$?
    if [ "$stage_rc" -ne 0 ]; then
        echo -e "  ${RED}Failed to copy icedit from: $ICEDIT_SRC${NC}"
        /bin/rm -rf "$icedit_stage"
        exit 1
    fi
    /usr/bin/diff -r -q -x __pycache__ "$icedit_stage/icedit" "$DEST_ICEDIT" > /dev/null 2>&1
    match_rc=$?
    if [ "$match_rc" -eq 0 ]; then
        echo -e "  ${GREEN}icedit up to date${NC}"
    else
        /bin/rm -rf "$DEST_ICEDIT"
        /bin/mv "$icedit_stage/icedit" "$DEST_ICEDIT"
        mv_rc=$?
        if [ "$mv_rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to copy icedit to: $DEST_ICEDIT${NC}"
            /bin/rm -rf "$icedit_stage"
            exit 1
        fi
        echo -e "  ${GREEN}icedit updated${NC}"
        updated=1
    fi
    /bin/rm -rf "$icedit_stage"
fi

echo ""

# ════════════════════════════════════════════════════════════
# 3. OMC Documentation
# ════════════════════════════════════════════════════════════

echo "── Checking OMC documentation ──"

/bin/mkdir -p "$DEST_DOCS"

# Copy all files from OMC/Documentation to AppletBuilder
omc_updated=0
for src in "$OMC_DOCS"/*; do
    [ ! -f "$src" ] && continue
    name=$(/usr/bin/basename "$src")
    dst="$DEST_DOCS/$name"
    if files_match "$src" "$dst"; then
        :
    else
        /bin/cp "$src" "$dst"
        cp_rc=$?
        if [ "$cp_rc" -ne 0 ]; then
            echo -e "  ${RED}Failed to copy OMC doc to: $dst${NC}"
            exit 1
        fi
        echo -e "  ${GREEN}Updated: $name${NC}"
        omc_updated=1
        updated=1
    fi
done

if [ "$omc_updated" -eq 0 ]; then
    echo -e "  ${GREEN}All OMC docs up to date${NC}"
fi

echo ""

# ============================================================
# 3b. Agent skill: each flavor's SKILL.md, which Install Agent Skill installs
# ============================================================

echo "-- Checking the agent skill --"

skill_dest="$APPLET_BUILDER/Contents/Resources/Skill"
skill_before="$(/bin/cat "$skill_dest"/*/SKILL.md 2>/dev/null | /usr/bin/shasum -a 256)"
# build_skill.py writes Skill/SKILL.md, Skill/dist/ and the bundle's Resources/Skill/<flavor>/SKILL.md
skill_log="$(PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 "$OMC_ROOT/Skill/build_skill.py" 2>&1)"
skill_rc=$?
if [ "$skill_rc" -ne 0 ]; then
    echo -e "  ${RED}Skill/build_skill.py failed (status $skill_rc):${NC}"
    printf '%s\n' "$skill_log"
    exit 1
fi
for flavor in claude capable lite; do
    if [ ! -f "$skill_dest/$flavor/SKILL.md" ]; then
        echo -e "  ${RED}No $skill_dest/$flavor/SKILL.md after Skill/build_skill.py${NC}"
        exit 1
    fi
done
skill_after="$(/bin/cat "$skill_dest"/*/SKILL.md 2>/dev/null | /usr/bin/shasum -a 256)"
if [ "$skill_before" != "$skill_after" ]; then
    echo -e "  ${GREEN}Updated: the agent skill${NC}"
    updated=1
else
    echo -e "  ${GREEN}The agent skill is up to date${NC}"
fi

echo ""

# ════════════════════════════════════════════════════════════
# 4. ActionUI Documentation (from built ActionUIDocumentation bundle)
# ════════════════════════════════════════════════════════════

echo "── Checking ActionUI documentation ──"

# Returns 0 if <name> is supplied by any add-on's Documentation/<subdir>. Add-on docs are
# merged into the same Schemas/ and Elements/ dirs as core, so the core prune below must not
# delete them just because they are absent from the core Documentation source.
addon_provides_doc() {
    local subdir="$1" name="$2"
    local d
    for d in "$ACTIONUI_ROOT/Add-ons"/*/Documentation/"$subdir"/"$name"; do
        [ -f "$d" ] && return 0
    done
    return 1
}

if [ ! -d "$ACTIONUI_DOCS" ]; then
    echo -e "  ${RED}ActionUI Documentation not found at: $ACTIONUI_DOCS${NC}"
    echo "  Expected ActionUI checkout at: $ACTIONUI_ROOT"
    echo ""
else
    # Files to copy from ActionUI Documentation
    actionui_doc_files=(
        "ActionUI-JSON-Guide.md"
        "ActionUI-Elements.md"
        "ActionUI-MenuBar-JSON-Guide.md"
    )

    actionui_updated=0

    # Copy top-level doc files
    for doc in "${actionui_doc_files[@]}"; do
        src="$ACTIONUI_DOCS/$doc"
        dst="$DEST_DOCS/$doc"
        if [ ! -f "$src" ]; then
            echo -e "  ${RED}ActionUI doc missing: $src${NC}"
            exit 1
        fi
        if files_match "$src" "$dst"; then
            :
        else
            /bin/cp "$src" "$dst"
            cp_rc=$?
            if [ "$cp_rc" -ne 0 ]; then
                echo -e "  ${RED}Failed to copy ActionUI doc to: $dst${NC}"
                exit 1
            fi
            echo -e "  ${GREEN}Updated: $doc${NC}"
            actionui_updated=1
            updated=1
        fi
    done

    # Copy Schemas directory
    if [ -d "$ACTIONUI_DOCS/Schemas" ]; then
        schemas_changed=0
        /bin/mkdir -p "$DEST_DOCS/Schemas"
        for src in "$ACTIONUI_DOCS/Schemas"/*; do
            [ ! -f "$src" ] && continue
            name=$(/usr/bin/basename "$src")
            dst="$DEST_DOCS/Schemas/$name"
            if files_match "$src" "$dst"; then
                :
            else
                /bin/cp "$src" "$dst"
                cp_rc=$?
                if [ "$cp_rc" -ne 0 ]; then
                    echo -e "  ${RED}Failed to copy ActionUI schema to: $dst${NC}"
                    exit 1
                fi
                schemas_changed=1
            fi
        done
        # Remove files in dest that no longer exist in source
        for dst in "$DEST_DOCS/Schemas"/*; do
            [ ! -f "$dst" ] && continue
            name=$(/usr/bin/basename "$dst")
            if [ ! -f "$ACTIONUI_DOCS/Schemas/$name" ] && ! addon_provides_doc Schemas "$name"; then
                /bin/rm "$dst"
                schemas_changed=1
            fi
        done
        if [ "$schemas_changed" -eq 1 ]; then
            echo -e "  ${GREEN}Updated: Schemas/${NC}"
            actionui_updated=1
            updated=1
        fi
    else
        echo -e "  ${RED}ActionUI Schemas missing: $ACTIONUI_DOCS/Schemas${NC}"
        exit 1
    fi

    # Copy Elements directory
    if [ -d "$ACTIONUI_DOCS/Elements" ]; then
        elements_changed=0
        /bin/mkdir -p "$DEST_DOCS/Elements"
        for src in "$ACTIONUI_DOCS/Elements"/*; do
            [ ! -f "$src" ] && continue
            name=$(/usr/bin/basename "$src")
            dst="$DEST_DOCS/Elements/$name"
            if files_match "$src" "$dst"; then
                :
            else
                /bin/cp "$src" "$dst"
                cp_rc=$?
                if [ "$cp_rc" -ne 0 ]; then
                    echo -e "  ${RED}Failed to copy ActionUI element to: $dst${NC}"
                    exit 1
                fi
                elements_changed=1
            fi
        done
        # Remove files in dest that no longer exist in source
        for dst in "$DEST_DOCS/Elements"/*; do
            [ ! -f "$dst" ] && continue
            name=$(/usr/bin/basename "$dst")
            if [ ! -f "$ACTIONUI_DOCS/Elements/$name" ] && ! addon_provides_doc Elements "$name"; then
                /bin/rm "$dst"
                elements_changed=1
            fi
        done
        if [ "$elements_changed" -eq 1 ]; then
            echo -e "  ${GREEN}Updated: Elements/${NC}"
            actionui_updated=1
            updated=1
        fi
    else
        echo -e "  ${RED}ActionUI Elements missing: $ACTIONUI_DOCS/Elements${NC}"
        exit 1
    fi

    if [ "$actionui_updated" -eq 0 ]; then
        echo -e "  ${GREEN}All ActionUI docs up to date${NC}"
    fi
fi

echo ""

# ════════════════════════════════════════════════════════════
# 4b. ActionUI Add-on documentation (from each built add-on bundle, merged into Schemas/ + Elements/)
# ════════════════════════════════════════════════════════════

echo "── Checking ActionUI add-on documentation ──"

if [ -z "$ACTIONUI_PRODUCTS_DIR" ] || [ ! -d "$ACTIONUI_PRODUCTS_DIR" ]; then
    echo -e "  ${YELLOW}No ActionUI build products dir; skipping add-on docs${NC}"
else
    addon_docs_updated=0
    # Each add-on the viewer links contributes a <Pkg>_<Product>Documentation.bundle next to the core
    # one. Harvest the add-on bundles (skip the core bundle, handled in section 4) the same way core
    # docs are harvested - so add-on docs come from a built bundle too, uniform with core.
    for addon_bundle in "$ACTIONUI_PRODUCTS_DIR"/*Documentation.bundle; do
        [ -d "$addon_bundle" ] || continue
        bundle_name=$(/usr/bin/basename "$addon_bundle")
        [ "$bundle_name" = "ActionUI_ActionUIDocumentation.bundle" ] && continue
        addon_resources=$(bundle_resources_dir "$addon_bundle")
        for subdir in Schemas Elements; do
            src_dir="$addon_resources/$subdir"
            [ -d "$src_dir" ] || continue
            /bin/mkdir -p "$DEST_DOCS/$subdir"
            for src in "$src_dir"/*; do
                [ -f "$src" ] || continue
                name=$(/usr/bin/basename "$src")
                dst="$DEST_DOCS/$subdir/$name"
                if files_match "$src" "$dst"; then
                    :
                else
                    /bin/cp "$src" "$dst"
                    cp_rc=$?
                    if [ "$cp_rc" -ne 0 ]; then
                        echo -e "  ${RED}Failed to copy add-on doc to: $dst${NC}"
                        exit 1
                    fi
                    echo -e "  ${GREEN}Updated: $subdir/$name ($bundle_name)${NC}"
                    addon_docs_updated=1
                    updated=1
                fi
            done
        done
    done
    if [ "$addon_docs_updated" -eq 0 ]; then
        echo -e "  ${GREEN}All add-on docs up to date${NC}"
    fi
fi

echo ""

# ════════════════════════════════════════════════════════════
# 5. Validate ElementTemplates.json against Elements/
# ════════════════════════════════════════════════════════════

echo "── Validating element templates ──"

TEMPLATES_JSON="$APPLET_BUILDER/Contents/Resources/Base.lproj/ElementTemplates.json"
ELEMENTS_DIR="$DEST_DOCS/Elements"
template_errors=0

if [ -f "$TEMPLATES_JSON" ] && [ -d "$ELEMENTS_DIR" ]; then
    # Extract tags from ElementTemplates.json
    template_tags=$(python3 -c "
import json, sys
with open(sys.argv[1]) as f:
    items = json.load(f)
tags = sorted(set(item['tag'] for item in items if 'tag' in item))
for t in tags:
    print(t)
" "$TEMPLATES_JSON")

    # Check each tag has a matching .json file in Elements/
    while IFS= read -r tag; do
        if [ ! -f "$ELEMENTS_DIR/${tag}.json" ]; then
            echo -e "  ${RED}ElementTemplates.json references '${tag}' but Elements/${tag}.json does not exist${NC}"
            template_errors=1
        fi
    done <<< "$template_tags"

    # Check each .json file in Elements/ has a matching tag
    for element_file in "$ELEMENTS_DIR"/*.json; do
        [ ! -f "$element_file" ] && continue
        element_name=$(/usr/bin/basename "$element_file" .json)
        echo "$template_tags" | /usr/bin/grep -qx "$element_name"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            echo -e "  ${RED}Elements/${element_name}.json exists but is not listed in ElementTemplates.json${NC}"
            template_errors=1
        fi
    done

    if [ "$template_errors" -eq 1 ]; then
        echo -e "  ${RED}ElementTemplates.json is out of sync with Elements/ directory${NC}"
        echo "  Update: $TEMPLATES_JSON"
        exit 1
    else
        echo -e "  ${GREEN}ElementTemplates.json is in sync with Elements/${NC}"
    fi
else
    if [ ! -f "$TEMPLATES_JSON" ]; then
        echo -e "  ${YELLOW}ElementTemplates.json not found${NC}"
    fi
    if [ ! -d "$ELEMENTS_DIR" ]; then
        echo -e "  ${YELLOW}Elements/ directory not found${NC}"
    fi
fi

echo ""

# ════════════════════════════════════════════════════════════
# 6. Thin Python distribution (strip .pyc files)
# ════════════════════════════════════════════════════════════

echo "── Thinning Python distribution (removing .pyc files) ──"

THIN_SCRIPT="${OMC_ROOT}/../Python-Embedding/thin_python_distribution.sh"
# Only Library/Python is a Python distribution (bin/python3 and one lib/python3.*): the thinner refuses
# any other folder. The .pyc files elsewhere in Library (mistune, the verifiers) go with the build junk
# in step 7.
PYTHON_DIST_DIR="$APPLET_BUILDER/Contents/Library/Python"

if [ -f "$THIN_SCRIPT" ]; then
    "$THIN_SCRIPT" "$PYTHON_DIST_DIR" pyc
    rc=$?
    if [ "$rc" -ne 0 ]; then
        echo -e "  ${YELLOW}thin_python_distribution.sh failed on $PYTHON_DIST_DIR (status $rc); step 7 still removes the .pyc files${NC}"
    else
        echo -e "  ${GREEN}Python distribution thinned${NC}"
    fi
else
    echo -e "  ${YELLOW}thin_python_distribution.sh not found, skipping${NC}"
fi

echo ""

# ════════════════════════════════════════════════════════════
# 7. Remove build junk
# ════════════════════════════════════════════════════════════
#
# Must run before codesigning: almost anything still here gets sealed into
# CodeResources, and deleting it afterward invalidates the signature.
# (.DS_Store is the lone exception - codesign carries an omit rule for it -
# but nothing else on these lists is forgiven.)
# Where the junk comes from: Finder (.DS_Store), the embedded Python
# interpreter byte-compiling the bundled verifier (__pycache__), tool caches
# that ride along when a repo tree is copied wholesale into the bundle
# (Tools/verifier brings .pytest_cache and .gitignore), agent scratch
# directories (.claude/.cc-writes), and KDE's .directory, which AppletBuilder
# writes at its own bundle root when it runs on Linux (its Dolphin folder icon).

echo "── Removing build junk ──"

# Every pattern is quoted individually, and that - not the array - is what keeps
# it literal: array construction globs like any other word expansion, so a bare
# *.pyc here would expand against the current directory before find saw it.
# Container directories are listed before __pycache__ so nested junk inside a
# swept container is not counted a second time.
JUNK_DIRS=( ".claude" ".idea" ".vscode" ".git" ".svn" ".pytest_cache" ".mypy_cache" ".ruff_cache" "__pycache__" )
JUNK_FILES=( ".DS_Store" "._*" "*.pyc" "*.pyo" "*.thin.tmp" ".gitignore" ".gitattributes" "Thumbs.db" ".directory" )

junk_count=0
junk_stuck=0

# Counts are the difference between a scan before and a scan after the delete,
# never the pre-scan alone: rm and -delete have their errors discarded here, so
# a sweep that fails on a locked or root-owned path would otherwise report green
# and let step 8 seal into CodeResources exactly what this step exists to remove.
for junk in "${JUNK_DIRS[@]}"; do
    # -prune keeps find from descending into a directory it is about to delete,
    # which otherwise makes it complain about paths that just vanished. -type l
    # alongside -type d because a symlink named __pycache__ or .claude is sealed
    # just like a real directory; rm -rf on it removes the link, not the target.
    before=$(/usr/bin/find "$APPLET_BUILDER" \( -type d -o -type l \) -name "$junk" -prune 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    [ "$before" -eq 0 ] && continue
    /usr/bin/find "$APPLET_BUILDER" \( -type d -o -type l \) -name "$junk" -prune -exec /bin/rm -rf {} + 2>/dev/null
    after=$(/usr/bin/find "$APPLET_BUILDER" \( -type d -o -type l \) -name "$junk" -prune 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    [ "$((before - after))" -gt 0 ] && echo "  removed $((before - after))  $junk"
    if [ "$after" -gt 0 ]; then
        echo -e "  ${RED}$junk: $after of $before could not be removed${NC}"
        junk_stuck=$((junk_stuck + after))
    fi
    junk_count=$((junk_count + before - after))
done

# -type l as well as -type f: a symlink named ._x or stale.pyc is junk that gets
# sealed just the same, and -type f alone walks straight past it. -iname because
# a Windows SMB client writes thumbs.db onto a case-insensitive volume.
for junk in "${JUNK_FILES[@]}"; do
    before=$(/usr/bin/find "$APPLET_BUILDER" \( -type f -o -type l \) -iname "$junk" 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    [ "$before" -eq 0 ] && continue
    /usr/bin/find "$APPLET_BUILDER" \( -type f -o -type l \) -iname "$junk" -delete 2>/dev/null
    after=$(/usr/bin/find "$APPLET_BUILDER" \( -type f -o -type l \) -iname "$junk" 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    [ "$((before - after))" -gt 0 ] && echo "  removed $((before - after))  $junk"
    if [ "$after" -gt 0 ]; then
        echo -e "  ${RED}$junk: $after of $before could not be removed${NC}"
        junk_stuck=$((junk_stuck + after))
    fi
    junk_count=$((junk_count + before - after))
done

# Deliberately does not set 'updated': that flag means a bundled resource was
# refreshed, which is what decides whether the generated help cache is stale.
# Sweeping junk changes nothing a user would see in the app.
# Halting matches clean_build_junk in lib.build.sh, and for the same reason:
# junk present at signing is sealed into CodeResources and cannot be removed
# afterward without invalidating the signature, so it is a permanent defect in
# the bundle rather than a warning worth carrying forward. Only reachable when
# a delete actually failed - a locked or root-owned path - never on a clean run.
if [ "$junk_stuck" -gt 0 ]; then
    echo -e "  ${RED}${junk_stuck} junk item(s) survived and would be signed into the bundle${NC}"
    echo -e "  ${RED}Fix the permissions on the paths above and re-run.${NC}"
    exit 1
elif [ "$junk_count" -eq 0 ]; then
    echo -e "  ${GREEN}Bundle already clean${NC}"
else
    echo -e "  ${GREEN}Removed $junk_count junk item(s)${NC}"
fi

echo ""

# ════════════════════════════════════════════════════════════
# 8. Codesign AppletBuilder.app (ad-hoc, for local execution)
# ════════════════════════════════════════════════════════════

echo "── Codesigning AppletBuilder.app ──"

if [ ! -f "$CODESIGN_SCRIPT" ]; then
    echo -e "  ${RED}codesign_applet.sh not found at: $CODESIGN_SCRIPT${NC}"
    exit 1
fi

"$CODESIGN_SCRIPT" "$APPLET_BUILDER" "-"
rc=$?
if [ "$rc" -ne 0 ]; then
    echo -e "  ${RED}Codesigning failed${NC}"
    exit 1
fi

echo ""

# ════════════════════════════════════════════════════════════
# Summary
# ════════════════════════════════════════════════════════════

if [ "$updated" -eq 1 ]; then
    echo -e "${GREEN}AppletBuilder resources updated.${NC}"
    # lib.help.sh moved this cache to "${TMPDIR:-/tmp}/appletbuilder_help" when the app's hardcoded
    # /tmp paths were fixed, so clearing only /tmp would leave the live cache stale. Clear both: the
    # current location, and the old one in case an earlier build left something behind.
    echo "Clearing appletbuilder_help/ to regenerate HTML help files."
    /bin/rm -rf "${TMPDIR:-/tmp}/appletbuilder_help" 2>/dev/null
    /bin/rm -rf /tmp/appletbuilder_help 2>/dev/null
else
    echo "Everything is up to date."
fi
