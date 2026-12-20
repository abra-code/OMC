#!/bin/bash
#
# Distribution/make-mac-release.sh - builds, signs, notarizes and packs the macOS files of a Command
# Workshop release, on a Mac with the Developer ID certificates and the notary profile.
# Linux/Packaging/make-linux-release.sh makes the Linux ones.
#
# The release folder, <output root>/<version>/Command-Workshop_<version>/, holds:
#   AppletBuilder.app             the studio, with the engine, the docs, the agent skill and its Python;
#                                 Developer ID signed, notarized and stapled
#   OnMyCommandCM_<version>.pkg   the contextual menu plug-in installer (into /Library/Contextual Menu
#                                 Items, with the example commands); signed, notarized and stapled
#   README.rtf                    Distribution/README.rtf
# and it is shipped as Command-Workshop_<version>_macOS.zip, beside it with a .sha256 file, for the
# GitHub release of the tag v<version>. The Linux files of that release come from the Release
# workflow (.github/workflows/release.yml).
#
# Not released, kept in <output root>/<version>/macos-debug-symbols/: the dSYMs of the programs, which ship
# without debugging entries but with their function names. They add the source files and lines to a crash
# report, also for every applet built with this AppletBuilder, as its engine has the same UUIDs.
#
# Where each file comes from
#   AppletBuilder.app   Distribution/AppletBuilder.app, refreshed by update_appletbuilder.sh (the engine,
#                       ActionUI's tools and docs from ../ActionUI, the Python), copied and signed here
#   the .pkg            OnMyCommandCM/installer: archive_plugin.sh archives the plug-in, then
#                       PackageBuilder's pkgbuilder builds OnMyCommandCM.pkgbld, signing the plug-in with
#                       the Developer ID Application identity and the package with the Installer one
#   the skill           Skill/build_skill.py builds Skill/dist; it ships inside AppletBuilder.app
#
# Requirements
#   - Xcode; the "Developer ID Application" and "Developer ID Installer" identities of your team
#   - PackageBuilder.app in ../PackageBuilderApp (the development copy) or /Applications; OMC_PKGBUILDER
#     names another PackageBuilder.app, or the pkgbuilder tool in its Contents/Resources/Agents
#   - a notarytool keychain profile, stored once with:
#       xcrun notarytool store-credentials "notarytool-password" --apple-id <id> --team-id <team> --password <app-specific-password>
#   - ActionUI beside OMC (../ActionUI) at the tag Common/release-dependencies names, and Python-Embedding
#     beside it (update_appletbuilder.sh thins the embedded Python with it)
#   - network: the ActionUI add-ons' packages resolve from GitHub, and notarization
#
# Settings of your own, in Common/OmcDistribution.xcconfig. It is not in the repository; the Release
# configuration includes it when it exists, so it also holds the signing settings. Options and
# environment variables come first. In the file, a relative folder is relative to the repository, and a
# leading ~/ is your home folder.
#   DEVELOPMENT_TEAM = <id>              the Developer ID team (--team, OMC_TEAM)
#   OMC_DIST_ROOT = <folder>             the output root (--dist-root, OMC_DIST_ROOT)
#   OMC_RELEASE_NOTES_DIR = <folder>     optional: a folder with Release_Notes_v<version>.md or
#                                        release-notes-<version>-draft.md (6.0 for 6.0.0), copied beside the
#                                        release files for editing (OMC_RELEASE_NOTES_DIR)
#
# Style: no `set -e`. Every command's status is checked where it runs; run_step reports the command
# that failed.

SCRIPT_DIR="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -P -- "$SCRIPT_DIR/.." && pwd)"
if [ -z "$REPO_ROOT" ] || [ ! -f "$REPO_ROOT/Common/OmcVersion.xcconfig" ]; then
    printf 'error: cannot find the OMC checkout above %s\n' "${SCRIPT_DIR:-this script}" >&2
    exit 1
fi
DEV_ROOT="$(CDPATH= cd -P -- "$REPO_ROOT/.." && pwd)"

# own_setting <name>: its value in Common/OmcDistribution.xcconfig, or nothing
OWN_SETTINGS="$REPO_ROOT/Common/OmcDistribution.xcconfig"
own_setting() {
    if [ -f "$OWN_SETTINGS" ]; then
        /usr/bin/sed -n -e 's,[[:space:]]*//.*$,,' -e "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$OWN_SETTINGS" | /usr/bin/sed 's/[[:space:]]*$//' | /usr/bin/tail -n 1
    fi
}
# own_folder <name>: the same for a folder, made absolute: ~/ from the home folder, a relative one from the
# repository
own_folder() {
    local folder="$(own_setting "$1")"
    case "$folder" in
        ""|/*) printf '%s' "$folder" ;;
        "~/"*) printf '%s' "$HOME/${folder#"~/"}" ;;
        *) printf '%s' "$REPO_ROOT/$folder" ;;
    esac
}
DIST_ROOT="${OMC_DIST_ROOT:-$(own_folder OMC_DIST_ROOT)}"
NOTES_DIR="${OMC_RELEASE_NOTES_DIR:-$(own_folder OMC_RELEASE_NOTES_DIR)}"
TEAM="${OMC_TEAM:-$(own_setting DEVELOPMENT_TEAM)}"
NOTARY_PROFILE="${OMC_NOTARY_PROFILE:-notarytool-password}"
# pkgbuilder: OMC_PKGBUILDER (the tool, or a PackageBuilder.app that holds it), else the development copy
# beside OMC (../PackageBuilderApp/PackageBuilder.app), else /Applications/PackageBuilder.app.
PKGBUILDER_IN_APP="Contents/Resources/Agents/pkgbuilder"
if [ -n "$OMC_PKGBUILDER" ]; then
    PKGBUILDER="$OMC_PKGBUILDER"
    if [ -d "$PKGBUILDER" ]; then
        PKGBUILDER="${PKGBUILDER%/}/$PKGBUILDER_IN_APP"
    fi
elif [ -x "$DEV_ROOT/PackageBuilderApp/PackageBuilder.app/$PKGBUILDER_IN_APP" ]; then
    PKGBUILDER="$DEV_ROOT/PackageBuilderApp/PackageBuilder.app/$PKGBUILDER_IN_APP"
else
    PKGBUILDER="/Applications/PackageBuilder.app/$PKGBUILDER_IN_APP"
fi
PYTHON3="${OMC_PYTHON3:-/usr/bin/python3}"

APPLETBUILDER_SRC="$REPO_ROOT/Distribution/AppletBuilder.app"
# The copies that ship inside AppletBuilder.app, so the release signs as the applets it builds are signed.
CODESIGN_APPLET="$APPLETBUILDER_SRC/Contents/Resources/Scripts/codesign_applet.sh"
ENTITLEMENTS="$APPLETBUILDER_SRC/Contents/Resources/Scripts/CommandApplet.entitlements"
INSTALLER_DIR="$REPO_ROOT/OnMyCommandCM/installer"
PKG_DOCUMENT="$INSTALLER_DIR/OnMyCommandCM.pkgbld"

VERSION=""
DRY_RUN="no"
ALLOW_DIRTY="no"
STEPS=""

ALL_STEPS="check appletbuilder skill plugin package assemble symbols sign notarize staple zip verify"

# --- plumbing -----------------------------------------------------------------

say() {
    printf '\n\033[1m==> %s\033[0m\n' "$*"
}

info() {
    printf '    %s\n' "$*"
}

warn() {
    printf '\033[33mwarning:\033[0m %s\n' "$*" >&2
}

die() {
    printf '\033[31merror:\033[0m %s\n' "$*" >&2
    exit 1
}

# Runs a command whose failure must stop the release, or prints it under --dry-run. For commands whose
# output does not matter; when it does, capture it at the call site.
run_step() {
    if [ "$DRY_RUN" = "yes" ]; then
        printf '    [dry-run] %s\n' "$*"
        return 0
    fi
    "$@"
    local status=$?
    if [ "$status" -ne 0 ]; then
        die "command failed (status $status): $*"
    fi
    return 0
}

# Removes what must never ship: Finder files, Python caches, agent scratch folders, and the quarantine
# and provenance attributes that would be sealed into a signature or the zip.
scrub_dir() {
    local dir="$1"
    run_step /usr/bin/find "$dir" -name '.DS_Store' -delete
    run_step /usr/bin/find "$dir" -name '__pycache__' -type d -prune -exec /bin/rm -rf {} +
    run_step /usr/bin/find "$dir" -name '*.pyc' -delete
    run_step /usr/bin/find "$dir" -name '.claude' -type d -prune -exec /bin/rm -rf {} +
    run_step /usr/bin/xattr -cr "$dir"
}

usage() {
    /bin/cat <<'EOF'
make-mac-release.sh - builds, signs, notarizes and packs the macOS files of a Command Workshop release.

Usage:
  Distribution/make-mac-release.sh [options] [version] [step ...]

The version names the folder and the files (Command-Workshop_6.0.0_macOS.zip); it must be
OMC_BUNDLE_VERSION in Common/OmcVersion.xcconfig, and is read from there when omitted.

Steps (run in this order; "all" is the default):
  check          the version, ActionUI's tag, a clean working tree, the identities, the tools
  appletbuilder  ./update_appletbuilder.sh - refresh Distribution/AppletBuilder.app
  skill          Skill/build_skill.py - Skill/dist/{claude,capable,lite}
  plugin         OnMyCommandCM/installer/archive_plugin.sh - archive the plug-in
  package        pkgbuilder build OnMyCommandCM.pkgbld (a dry run first) - the signed .pkg
  assemble       stage <version>/Command-Workshop_<version>/: AppletBuilder.app, the .pkg, README.rtf
  symbols        <version>/macos-debug-symbols/: the dSYMs of AppletBuilder.app and of the plug-in, checked against
                 what is staged; kept privately, not released
  sign           deep-sign the staged AppletBuilder.app (hardened runtime, secure timestamp)
  notarize       notarytool submit --wait for AppletBuilder.app (zipped) and for the .pkg
  staple         stapler staple both
  zip            Command-Workshop_<version>_macOS.zip and its .sha256
  verify         codesign --verify, stapler validate, pkgutil --check-signature, spctl

Options:
  -n, --dry-run               print what would run; write nothing
      --allow-dirty           build from a working tree with uncommitted changes (a trial)
      --team <id>             the Developer ID team (default: DEVELOPMENT_TEAM, below)
      --dist-root <dir>       output root (default: OMC_DIST_ROOT, below)
      --notary-profile <p>    notarytool keychain profile (default: notarytool-password)
  -h, --help                  this help

Examples:
  Distribution/make-mac-release.sh --dry-run    # the whole plan
  Distribution/make-mac-release.sh              # everything
  Distribution/make-mac-release.sh notarize staple zip verify   # resume after a failed submission

Your own defaults go into Common/OmcDistribution.xcconfig, which is not in the repository:
DEVELOPMENT_TEAM, OMC_DIST_ROOT and, optionally, OMC_RELEASE_NOTES_DIR (see the top of this script).

Environment: OMC_DIST_ROOT, OMC_RELEASE_NOTES_DIR, OMC_TEAM, OMC_NOTARY_PROFILE, OMC_PKGBUILDER, OMC_PYTHON3
EOF
    exit 0
}

# --- arguments ----------------------------------------------------------------

while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)
            usage
            ;;
        -n|--dry-run)
            DRY_RUN="yes"
            ;;
        --allow-dirty)
            ALLOW_DIRTY="yes"
            ;;
        --team|--dist-root|--notary-profile)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                die "$1 needs a value"
            fi
            case "$1" in
                --team) TEAM="$2" ;;
                --dist-root) DIST_ROOT="$2" ;;
                --notary-profile) NOTARY_PROFILE="$2" ;;
            esac
            shift
            ;;
        -*)
            die "unknown option: $1"
            ;;
        check|appletbuilder|skill|plugin|package|assemble|symbols|sign|notarize|staple|zip|verify)
            STEPS="$STEPS $1"
            ;;
        all)
            STEPS="$STEPS $ALL_STEPS"
            ;;
        *)
            if [ -z "$VERSION" ]; then
                VERSION="$1"
            else
                die "unexpected argument: $1 (the version is already $VERSION)"
            fi
            ;;
    esac
    shift
done

# --- version and paths --------------------------------------------------------

XC_VERSION="$(/usr/bin/sed -n 's/^OMC_BUNDLE_VERSION *= *\([0-9][0-9.]*\) *$/\1/p' "$REPO_ROOT/Common/OmcVersion.xcconfig")"
if [ -z "$XC_VERSION" ]; then
    die "could not read OMC_BUNDLE_VERSION from Common/OmcVersion.xcconfig"
fi
if [ -z "$VERSION" ]; then
    VERSION="$XC_VERSION"
fi
if [ "$VERSION" != "$XC_VERSION" ]; then
    die "the version $VERSION is not OMC_BUNDLE_VERSION ($XC_VERSION) in Common/OmcVersion.xcconfig"
fi
if [ -z "$STEPS" ]; then
    STEPS="$ALL_STEPS"
fi

if [ -z "$DIST_ROOT" ]; then
    die "no output root: give --dist-root <dir>, or set OMC_DIST_ROOT in Common/OmcDistribution.xcconfig"
fi
# Absolute, and without ".." when the folder is already there (a new one is made below)
case "$DIST_ROOT" in
    /*) ;;
    *) DIST_ROOT="$PWD/$DIST_ROOT" ;;
esac
DIST_ROOT_RESOLVED="$(CDPATH= cd -P -- "$DIST_ROOT" 2>/dev/null && pwd)"
if [ -n "$DIST_ROOT_RESOLVED" ]; then
    DIST_ROOT="$DIST_ROOT_RESOLVED"
fi
if [ -z "$TEAM" ]; then
    die "no Developer ID team: give --team <id>, or set DEVELOPMENT_TEAM in Common/OmcDistribution.xcconfig"
fi

ACTIONUI_TAG="$(/usr/bin/sed -n 's/^actionui=\([^ ]*\) *$/\1/p' "$REPO_ROOT/Common/release-dependencies")"
PYTHON_PIN="$(/usr/bin/sed -n 's/^python=\([^ ]*\) *$/\1/p' "$REPO_ROOT/Common/release-dependencies")"

VER_DIR="$DIST_ROOT/$VERSION"
LOG_DIR="$VER_DIR/logs"
STAGE_NAME="Command-Workshop_$VERSION"
STAGE_DIR="$VER_DIR/$STAGE_NAME"
ZIP_PATH="$VER_DIR/${STAGE_NAME}_macOS.zip"
PKG_NAME="OnMyCommandCM_$VERSION.pkg"
PKG_BUILT="$INSTALLER_DIR/dist/$PKG_NAME"
STAGED_APP="$STAGE_DIR/AppletBuilder.app"
STAGED_PKG="$STAGE_DIR/$PKG_NAME"
# The archives the programs come from (update_appletbuilder.sh, archive_plugin.sh), with their dSYMs
ENGINE_ARCHIVE="$REPO_ROOT/.build/CommandApplet/OMC-Distribution.xcarchive"
PLUGIN_ARCHIVE="$INSTALLER_DIR/build/OnMyCommandCM.xcarchive"
# Where SwiftPM leaves the dSYMs of ActionUIViewer and actionui-verify: arm64, x86_64, verifier-arm64, ...
HELPERS_BUILD="$REPO_ROOT/.build/ActionUI"
SYMBOLS_DIR="$VER_DIR/macos-debug-symbols"
NOTARIZE_ZIP="$VER_DIR/notarize/AppletBuilder.zip"

# A pure case on a string, no tool, so it may be an if condition.
has_step() {
    case " $STEPS " in
        *" $1 "*) return 0 ;;
        *)        return 1 ;;
    esac
}

# The full name of the team's identity of a kind ("Developer ID Application" or "Developer ID
# Installer") in the keychain, looked up under the policy that lists it (codesigning or basic).
# pkgbuilder takes only a whole name. Prints nothing when there is none; dies when there are two.
APPLICATION_IDENTITY=""
INSTALLER_IDENTITY=""
resolve_identity() {
    local policy="$1"
    local kind="$2"
    local listing="$(/usr/bin/security find-identity -v -p "$policy" 2>/dev/null)"
    local names="$(printf '%s\n' "$listing" | /usr/bin/grep -F "\"$kind: " | /usr/bin/grep -F "($TEAM)\"" | /usr/bin/sed 's/.*"\(.*\)".*/\1/' | /usr/bin/awk '!seen[$0]++')"
    local count="$(printf '%s' "$names" | /usr/bin/grep -c .)"
    if [ "$count" = "0" ]; then
        return 0
    fi
    if [ "$count" != "1" ]; then
        die "more than one \"$kind\" identity of team $TEAM in the keychain: $names"
    fi
    printf '%s' "$names"
}

# A problem that stops a release but not a trial (--allow-dirty), found after the check step.
release_problem() {
    if [ "$ALLOW_DIRTY" = "yes" ]; then
        warn "$1 (going on: --allow-dirty)"
        return 0
    fi
    die "$1 (--allow-dirty builds anyway, for a trial)"
}

# Changes to tracked files in a checkout (untracked ones do not count), or nothing.
tracked_changes() {
    /usr/bin/git -C "$1" status --porcelain --untracked-files=no 2>/dev/null
}

# --- steps --------------------------------------------------------------------

step_check() {
    say "Checking before the build"
    local problems=0

    # ActionUI at the release's tag, so the macOS and Linux files hold the same ActionUI.
    if [ -z "$ACTIONUI_TAG" ]; then
        die "Common/release-dependencies names no ActionUI tag"
    fi
    local actionui_head="$(/usr/bin/git -C "$DEV_ROOT/ActionUI" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null)"
    local actionui_tagged="$(/usr/bin/git -C "$DEV_ROOT/ActionUI" rev-parse --verify --quiet "refs/tags/$ACTIONUI_TAG^{commit}" 2>/dev/null)"
    if [ -z "$actionui_tagged" ]; then
        warn "ActionUI ($DEV_ROOT/ActionUI) has no tag $ACTIONUI_TAG: fetch the tags, or release ActionUI first"
        problems=$((problems + 1))
    elif [ "$actionui_head" != "$actionui_tagged" ]; then
        warn "ActionUI is at ${actionui_head:-an unknown commit}, not at its tag $ACTIONUI_TAG: git -C ../ActionUI checkout $ACTIONUI_TAG"
        problems=$((problems + 1))
    else
        info "ActionUI:    $ACTIONUI_TAG"
    fi
    local actionui_changes="$(tracked_changes "$DEV_ROOT/ActionUI")"
    if [ -n "$actionui_changes" ]; then
        warn "ActionUI has uncommitted changes:"
        printf '%s\n' "$actionui_changes" >&2
        problems=$((problems + 1))
    fi

    local omc_changes="$(tracked_changes "$REPO_ROOT")"
    if [ -n "$omc_changes" ]; then
        warn "OMC has uncommitted changes:"
        printf '%s\n' "$omc_changes" >&2
        problems=$((problems + 1))
    fi
    local release_tag="$(/usr/bin/git -C "$REPO_ROOT" tag --points-at HEAD 2>/dev/null | /usr/bin/grep -x "v$VERSION")"
    if [ -z "$release_tag" ]; then
        warn "OMC's HEAD is not tagged v$VERSION (fine for a trial; tag it before the files are published)"
    fi

    # AppletBuilder.app is checked in, so nothing in the build sets its version.
    local ab_version="$(/usr/bin/plutil -extract CFBundleVersion raw -o - "$APPLETBUILDER_SRC/Contents/Info.plist" 2>/dev/null)"
    if [ "$ab_version" != "$VERSION" ]; then
        warn "AppletBuilder.app's CFBundleVersion is \"${ab_version:-unset}\", not $VERSION: set it in Distribution/AppletBuilder.app/Contents/Info.plist and commit"
        problems=$((problems + 1))
    fi
    local pkg_version="$(/usr/bin/sed -n 's/^ *"VERSION" : "\([0-9][0-9.]*\)",*$/\1/p' "$PKG_DOCUMENT" | /usr/bin/head -n 1)"
    if [ "$pkg_version" != "$VERSION" ]; then
        warn "OnMyCommandCM.pkgbld's version is \"${pkg_version:-unset}\", not $VERSION: pkgbuilder set it, re-export makepkg*.sh, and commit"
        problems=$((problems + 1))
    fi
    local readme_text="$(/usr/bin/textutil -convert txt -stdout "$REPO_ROOT/Distribution/README.rtf" 2>/dev/null)"
    case "$readme_text" in
        *"Command Workshop ${VERSION%.0}"*|*"Command Workshop $VERSION"*) : ;;
        *) warn "Distribution/README.rtf does not mention \"Command Workshop ${VERSION%.0}\": is it updated?" ;;
    esac

    APPLICATION_IDENTITY="$(resolve_identity codesigning "Developer ID Application")"
    INSTALLER_IDENTITY="$(resolve_identity basic "Developer ID Installer")"
    if [ -z "$APPLICATION_IDENTITY" ]; then
        warn "no \"Developer ID Application\" identity of team $TEAM in the keychain"
        problems=$((problems + 1))
    else
        info "application: $APPLICATION_IDENTITY"
    fi
    if [ -z "$INSTALLER_IDENTITY" ]; then
        warn "no \"Developer ID Installer\" identity of team $TEAM in the keychain"
        problems=$((problems + 1))
    else
        info "installer:   $INSTALLER_IDENTITY"
    fi
    if [ ! -x "$PKGBUILDER" ]; then
        warn "no pkgbuilder at $PKGBUILDER (put PackageBuilder.app in ../PackageBuilderApp or /Applications, or set OMC_PKGBUILDER to PackageBuilder.app or its $PKGBUILDER_IN_APP)"
        problems=$((problems + 1))
    else
        info "pkgbuilder:  $PKGBUILDER"
    fi
    if [ ! -x "$CODESIGN_APPLET" ] || [ ! -f "$ENTITLEMENTS" ]; then
        warn "AppletBuilder.app has no codesign_applet.sh or CommandApplet.entitlements in Contents/Resources/Scripts"
        problems=$((problems + 1))
    fi

    if [ "$problems" -ne 0 ]; then
        if [ "$ALLOW_DIRTY" = "yes" ] || [ "$DRY_RUN" = "yes" ]; then
            warn "$problems problem(s) above: going on (--allow-dirty or --dry-run); these files are not a release"
            return 0
        fi
        die "$problems problem(s) above (--allow-dirty builds anyway, for a trial)"
    fi
    return 0
}

step_appletbuilder() {
    say "Refreshing AppletBuilder.app (update_appletbuilder.sh)"
    local updater="$REPO_ROOT/update_appletbuilder.sh"
    if [ ! -x "$updater" ]; then
        die "update_appletbuilder.sh not found or not executable: $updater"
    fi
    run_step "$updater" "$REPO_ROOT"
    return 0
}

step_skill() {
    say "Building the agent skill (all flavors)"
    if [ ! -x "$PYTHON3" ]; then
        die "python3 not found at $PYTHON3 (set OMC_PYTHON3)"
    fi
    run_step "$PYTHON3" "$REPO_ROOT/Skill/build_skill.py"
    if [ "$DRY_RUN" = "yes" ]; then
        return 0
    fi
    # build_skill.py also writes the committed Skill/SKILL.md: a change means it was out of date.
    local skill_changes="$(/usr/bin/git -C "$REPO_ROOT" status --porcelain -- Skill/SKILL.md 2>/dev/null)"
    if [ -n "$skill_changes" ]; then
        warn "Skill/SKILL.md changed: the committed skill was out of date; commit it before tagging v$VERSION"
    fi
    return 0
}

step_plugin() {
    say "Archiving OnMyCommandCM.plugin (archive_plugin.sh)"
    run_step /bin/mkdir -p "$LOG_DIR"
    if [ "$DRY_RUN" = "yes" ]; then
        info "[dry-run] $INSTALLER_DIR/archive_plugin.sh > $LOG_DIR/archive_plugin.log"
        return 0
    fi
    /bin/bash "$INSTALLER_DIR/archive_plugin.sh" > "$LOG_DIR/archive_plugin.log" 2>&1
    local status=$?
    /usr/bin/tail -n 12 "$LOG_DIR/archive_plugin.log"
    if [ "$status" -ne 0 ]; then
        die "archive_plugin.sh failed (status $status, the whole log: $LOG_DIR/archive_plugin.log)"
    fi
    return 0
}

step_package() {
    say "Building $PKG_NAME (pkgbuilder)"
    if [ -z "$APPLICATION_IDENTITY" ] || [ -z "$INSTALLER_IDENTITY" ]; then
        APPLICATION_IDENTITY="$(resolve_identity codesigning "Developer ID Application")"
        INSTALLER_IDENTITY="$(resolve_identity basic "Developer ID Installer")"
    fi
    if [ "$DRY_RUN" = "yes" ]; then
        info "[dry-run] $PKGBUILDER build $PKG_DOCUMENT --dry-run, then for real, --application-identity \"${APPLICATION_IDENTITY:-?}\" --identity \"${INSTALLER_IDENTITY:-?}\""
        return 0
    fi
    if [ -z "$APPLICATION_IDENTITY" ] || [ -z "$INSTALLER_IDENTITY" ]; then
        die "the package needs both Developer ID identities of team $TEAM (see the check step)"
    fi
    # The dry run checks the payload (architectures, signature, version) before anything is written.
    # pkgbuilder exits 2 for warnings, which the real build below accepts too.
    "$PKGBUILDER" build "$PKG_DOCUMENT" --dry-run --application-identity "$APPLICATION_IDENTITY" --identity "$INSTALLER_IDENTITY"
    local dry_status=$?
    if [ "$dry_status" -ne 0 ] && [ "$dry_status" -ne 2 ]; then
        die "pkgbuilder build --dry-run failed (status $dry_status)"
    fi
    run_step /bin/rm -f "$PKG_BUILT"
    local built
    built="$("$PKGBUILDER" build "$PKG_DOCUMENT" --application-identity "$APPLICATION_IDENTITY" --identity "$INSTALLER_IDENTITY")"
    local status=$?
    if [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; then
        die "pkgbuilder build failed (status $status)"
    fi
    if [ "$status" -eq 2 ]; then
        warn "pkgbuilder build reported warnings (above)"
    fi
    if [ ! -f "$PKG_BUILT" ]; then
        die "pkgbuilder made ${built:-nothing}, not $PKG_BUILT"
    fi
    info "$PKG_BUILT"
    return 0
}

step_assemble() {
    say "Staging $STAGE_NAME"
    if [ "$DRY_RUN" != "yes" ]; then
        if [ ! -d "$APPLETBUILDER_SRC/Contents/Frameworks/Command.framework" ]; then
            die "AppletBuilder.app has no Command.framework: run the appletbuilder step first"
        fi
        if [ ! -f "$PKG_BUILT" ]; then
            die "no $PKG_BUILT: run the plugin and package steps first"
        fi
    fi
    run_step /bin/rm -rf "$STAGE_DIR"
    run_step /bin/mkdir -p "$STAGE_DIR"
    info "AppletBuilder.app <- Distribution/AppletBuilder.app"
    run_step /usr/bin/ditto "$APPLETBUILDER_SRC" "$STAGED_APP"
    info "$PKG_NAME <- OnMyCommandCM/installer/dist"
    run_step /bin/cp "$PKG_BUILT" "$STAGED_PKG"
    info "README.rtf <- Distribution/README.rtf"
    run_step /bin/cp "$REPO_ROOT/Distribution/README.rtf" "$STAGE_DIR/README.rtf"

    # Release notes are kept beside the files, not in them, and edited by hand once seeded.
    local notes_dst="$VER_DIR/Release notes.md"
    local notes_src=""
    local candidate
    for candidate in "$NOTES_DIR/Release_Notes_v$VERSION.md" "$NOTES_DIR/release-notes-${VERSION%.0}-draft.md"; do
        if [ -n "$NOTES_DIR" ] && [ -z "$notes_src" ] && [ -f "$candidate" ]; then
            notes_src="$candidate"
        fi
    done
    if [ -n "$notes_src" ] && [ ! -f "$notes_dst" ]; then
        info "Release notes <- ${notes_src#"$REPO_ROOT"/}"
        run_step /bin/cp "$notes_src" "$notes_dst"
    fi

    scrub_dir "$STAGED_APP"
    if [ "$DRY_RUN" = "yes" ]; then
        return 0
    fi

    # The embedded Python is gitignored and only update_appletbuilder.sh puts it there, so name what ships.
    local staged_python="$STAGED_APP/Contents/Library/Python/bin/python3"
    if [ ! -x "$staged_python" ]; then
        die "AppletBuilder.app has no embedded Python ($staged_python): run update_appletbuilder.sh and let it build one"
    fi
    local python_version
    python_version="$(PYTHONDONTWRITEBYTECODE=1 "$staged_python" -I -c 'import platform; print(platform.python_version())' 2>&1)"
    local python_status=$?
    if [ "$python_status" -ne 0 ]; then
        die "the embedded Python does not run (status $python_status): $python_version"
    fi
    info "embedded Python: $python_version"
    if [ -n "$PYTHON_PIN" ] && [ "$python_version" != "$PYTHON_PIN" ]; then
        release_problem "the embedded Python is $python_version, the Linux release builds $PYTHON_PIN (Common/release-dependencies): refresh AppletBuilder's Python, or change the pin for both"
    fi
    # The skill ships inside AppletBuilder (Contents/Resources/Skill).
    if [ ! -f "$STAGED_APP/Contents/Resources/Skill/claude/SKILL.md" ]; then
        release_problem "AppletBuilder.app carries no agent skill (Contents/Resources/Skill/claude/SKILL.md)"
    fi
    return 0
}

# uuids_of <program or dSYM>: prints the UUID of each of its architectures, one per line; nothing for a
# file that is neither (a script).
uuids_of() {
    /usr/bin/xcrun dwarfdump --uuid "$1" 2>/dev/null | /usr/bin/sed -n 's/^UUID: \([0-9A-F-]*\) .*$/\1/p'
}

# check_symbols <bundle> <folder of dSYMs>...: every program of ours in the bundle (its executables, the
# engine and the engine's tools, the helpers) has its dSYM in one of the folders and ships without its
# debugging entries. Dies otherwise.
check_symbols() {
    local bundle="$1"
    shift
    local known=""
    local folder dsym
    for folder in "$@"; do
        for dsym in "$folder"/*.dSYM; do
            known="$known $(uuids_of "$dsym" | /usr/bin/tr '\n' ' ')"
        done
    done
    local engine="$bundle/Contents/Frameworks/Command.framework/Versions/A"
    local checked=0
    local program uuid
    for program in "$bundle/Contents/MacOS"/* "$engine/Command" "$engine/Support"/* "$bundle/Contents/Helpers"/*; do
        local uuids="$(uuids_of "$program")"
        for uuid in $uuids; do
            case "$known" in
                *" $uuid "*) ;;
                *) die "no dSYM for $program ($uuid) in: $*. It was not made by that build" ;;
            esac
        done
        if [ -n "$uuids" ]; then
            # A program linked and not stripped still names its object files (OSO entries)
            local debug_map="$(/usr/bin/xcrun nm -arch all -ap "$program" 2>/dev/null | /usr/bin/grep -c ' OSO ')"
            if [ "$debug_map" != "0" ]; then
                die "$program is not stripped: update_appletbuilder.sh (or archive_plugin.sh) should have done it"
            fi
            checked=$((checked + 1))
        fi
    done
    # The executable, the engine and at least one tool
    if [ "$checked" -lt 3 ]; then
        die "only $checked programs found in $bundle to check against their dSYMs"
    fi
    info "$checked programs of $(/usr/bin/basename "$bundle") match their dSYMs and are stripped"
    return 0
}

step_symbols() {
    say "Saving the debug symbols (dSYMs)"
    if [ "$DRY_RUN" = "yes" ]; then
        info "[dry-run] dSYMs of $ENGINE_ARCHIVE and $PLUGIN_ARCHIVE -> $SYMBOLS_DIR"
        return 0
    fi
    local archive
    for archive in "$ENGINE_ARCHIVE" "$PLUGIN_ARCHIVE"; do
        if [ ! -d "$archive/dSYMs" ]; then
            die "no dSYMs in $archive: run the appletbuilder and plugin steps first"
        fi
    done
    if [ ! -d "$STAGED_APP" ] || [ ! -f "$STAGED_PKG" ]; then
        die "nothing staged in $STAGE_DIR: run the assemble step first"
    fi
    local arch
    local helper_dsyms=()
    for arch in arm64 x86_64; do
        helper_dsyms+=("$HELPERS_BUILD/$arch/release" "$HELPERS_BUILD/verifier-$arch/release")
    done
    check_symbols "$STAGED_APP" "$ENGINE_ARCHIVE/dSYMs" "${helper_dsyms[@]}"
    # The plug-in in the package, not the one in the archive: the archive may be newer than the package
    local expanded="$VER_DIR/symbols-check"
    run_step /bin/rm -rf "$expanded"
    run_step /usr/sbin/pkgutil --expand-full "$STAGED_PKG" "$expanded"
    check_symbols "$expanded/OnMyCommandCM.pkg/Payload/Library/Contextual Menu Items/OnMyCommandCM.plugin" "$PLUGIN_ARCHIVE/dSYMs"
    run_step /bin/rm -rf "$expanded"
    # Symbols saved before are moved aside, never removed: they may be of files already published
    if [ -e "$SYMBOLS_DIR" ]; then
        local aside="$SYMBOLS_DIR-before-$(/bin/date +%Y%m%d-%H%M%S)"
        run_step /bin/mv "$SYMBOLS_DIR" "$aside"
        info "the symbols saved before are now in $aside"
    fi
    run_step /bin/mkdir -p "$SYMBOLS_DIR"
    run_step /usr/bin/ditto "$ENGINE_ARCHIVE/dSYMs" "$SYMBOLS_DIR/engine"
    run_step /usr/bin/ditto "$PLUGIN_ARCHIVE/dSYMs" "$SYMBOLS_DIR/plugin"
    # One architecture each, under the same names
    for arch in arm64 x86_64; do
        run_step /usr/bin/ditto "$HELPERS_BUILD/$arch/release/ActionUIViewer.dSYM" "$SYMBOLS_DIR/helpers/$arch/ActionUIViewer.dSYM"
        run_step /usr/bin/ditto "$HELPERS_BUILD/verifier-$arch/release/actionui-verify.dSYM" "$SYMBOLS_DIR/helpers/$arch/actionui-verify.dSYM"
    done
    info "$SYMBOLS_DIR"
    return 0
}

step_sign() {
    say "Signing AppletBuilder.app"
    if [ -z "$APPLICATION_IDENTITY" ]; then
        APPLICATION_IDENTITY="$(resolve_identity codesigning "Developer ID Application")"
    fi
    if [ "$DRY_RUN" = "yes" ]; then
        info "[dry-run] $CODESIGN_APPLET --brief --no-entitlements-search $STAGED_APP \"${APPLICATION_IDENTITY:-?}\" CommandApplet.entitlements"
        return 0
    fi
    if [ -z "$APPLICATION_IDENTITY" ]; then
        die "no \"Developer ID Application\" identity of team $TEAM in the keychain"
    fi
    if [ ! -d "$STAGED_APP" ]; then
        die "not staged: $STAGED_APP"
    fi
    # The signer is the staged app's own copy, run from outside the bundle it signs.
    local signer="$VER_DIR/codesign_applet.sh"
    local entitlements="$VER_DIR/CommandApplet.entitlements"
    run_step /bin/cp "$CODESIGN_APPLET" "$signer"
    run_step /bin/cp "$ENTITLEMENTS" "$entitlements"
    run_step /bin/sh "$signer" --brief --no-entitlements-search "$STAGED_APP" "$APPLICATION_IDENTITY" "$entitlements"
    return 0
}

# notarize_file <file> <label>: submits and waits; shows the notary log when it is not accepted.
notarize_file() {
    local file="$1"
    local label="$2"
    local log="$LOG_DIR/notarytool-$label.log"
    /usr/bin/xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | /usr/bin/tee "$log"
    local submit_status=${PIPESTATUS[0]}
    local submission="$(/usr/bin/awk '/^ *id: /{print $2; exit}' "$log")"
    local status="$(/usr/bin/awk '/^ *status: /{print $2; exit}' "$log")"
    if [ "$submit_status" -ne 0 ] || [ "$status" != "Accepted" ]; then
        warn "$label: notarization did not succeed (submit status $submit_status, notary status ${status:-unknown})"
        if [ -n "$submission" ]; then
            say "Notary log for $submission"
            /usr/bin/xcrun notarytool log "$submission" --keychain-profile "$NOTARY_PROFILE" 2>&1 | /usr/bin/tee "$LOG_DIR/notarytool-$label-$submission.json"
        fi
        die "$label: notarization failed"
    fi
    info "$label accepted (submission $submission)"
}

step_notarize() {
    say "Notarizing (keychain profile: $NOTARY_PROFILE)"
    if [ "$DRY_RUN" = "yes" ]; then
        info "[dry-run] notarytool submit $NOTARIZE_ZIP (AppletBuilder.app) and $STAGED_PKG, each --wait"
        return 0
    fi
    if [ ! -d "$STAGED_APP" ] || [ ! -f "$STAGED_PKG" ]; then
        die "nothing staged in $STAGE_DIR: run the assemble and sign steps first"
    fi
    run_step /bin/mkdir -p "$LOG_DIR" "$(/usr/bin/dirname "$NOTARIZE_ZIP")"
    run_step /bin/rm -f "$NOTARIZE_ZIP"
    run_step /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$NOTARIZE_ZIP"
    notarize_file "$NOTARIZE_ZIP" AppletBuilder
    notarize_file "$STAGED_PKG" OnMyCommandCM
    return 0
}

step_staple() {
    say "Stapling"
    run_step /usr/bin/xcrun stapler staple "$STAGED_APP"
    run_step /usr/bin/xcrun stapler staple "$STAGED_PKG"
    return 0
}

step_zip() {
    say "Zipping ${STAGE_NAME}_macOS.zip"
    if [ ! -d "$STAGE_DIR" ] && [ "$DRY_RUN" != "yes" ]; then
        die "nothing staged at $STAGE_DIR"
    fi
    # Swept again right before the folder is sealed into the zip: Finder or an agent tool can drop a
    # .DS_Store or a .claude folder into it while it waits for the notary. Not xattr -cr: that would
    # touch the signed and stapled bundle.
    if [ "$DRY_RUN" != "yes" ]; then
        run_step /usr/bin/find "$STAGE_DIR" -name '.DS_Store' -delete
        run_step /usr/bin/find "$STAGE_DIR" -name '.claude' -type d -prune -exec /bin/rm -rf {} +
    fi
    run_step /bin/rm -f "$ZIP_PATH" "$ZIP_PATH.sha256"
    # ditto keeps the signatures that /usr/bin/zip would damage; --keepParent puts the folder in the zip.
    run_step /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$STAGE_DIR" "$ZIP_PATH"
    if [ "$DRY_RUN" = "yes" ]; then
        return 0
    fi
    local checksum
    checksum="$(CDPATH= cd -P -- "$VER_DIR" && /usr/bin/shasum -a 256 "$(/usr/bin/basename "$ZIP_PATH")")"
    local status=$?
    if [ "$status" -ne 0 ] || [ -z "$checksum" ]; then
        die "cannot compute the checksum of $ZIP_PATH"
    fi
    printf '%s\n' "$checksum" > "$ZIP_PATH.sha256" || die "cannot write $ZIP_PATH.sha256"
    info "$ZIP_PATH"
    info "$checksum"
    return 0
}

step_verify() {
    say "Verifying"
    if [ "$DRY_RUN" = "yes" ]; then
        info "[dry-run] codesign --verify, stapler validate, spctl for AppletBuilder.app; pkgutil --check-signature, stapler validate, spctl for the .pkg"
        return 0
    fi
    local problems=0

    info "AppletBuilder.app"
    /usr/bin/codesign --verify --deep --strict "$STAGED_APP"
    local status=$?
    if [ "$status" -ne 0 ]; then
        warn "AppletBuilder.app: codesign --verify failed (status $status)"
        problems=$((problems + 1))
    fi
    /usr/bin/xcrun stapler validate "$STAGED_APP"
    status=$?
    if [ "$status" -ne 0 ]; then
        warn "AppletBuilder.app: stapler validate failed (status $status)"
        problems=$((problems + 1))
    fi
    /usr/sbin/spctl -a -vv -t exec "$STAGED_APP" 2>&1 | /usr/bin/sed 's/^/        /'
    status=${PIPESTATUS[0]}
    if [ "$status" -ne 0 ]; then
        warn "AppletBuilder.app: Gatekeeper rejects it (spctl status $status)"
        problems=$((problems + 1))
    fi
    /usr/bin/codesign -dvvv "$STAGED_APP" 2>&1 | /usr/bin/grep -E '^(Authority=Developer|TeamIdentifier|Timestamp|Runtime)' | /usr/bin/sed 's/^/        /'

    info "$PKG_NAME"
    /usr/sbin/pkgutil --check-signature "$STAGED_PKG" | /usr/bin/sed 's/^/        /'
    status=${PIPESTATUS[0]}
    if [ "$status" -ne 0 ]; then
        warn "$PKG_NAME: pkgutil --check-signature failed (status $status)"
        problems=$((problems + 1))
    fi
    /usr/bin/xcrun stapler validate "$STAGED_PKG"
    status=$?
    if [ "$status" -ne 0 ]; then
        warn "$PKG_NAME: stapler validate failed (status $status)"
        problems=$((problems + 1))
    fi
    /usr/sbin/spctl -a -vv -t install "$STAGED_PKG" 2>&1 | /usr/bin/sed 's/^/        /'
    status=${PIPESTATUS[0]}
    if [ "$status" -ne 0 ]; then
        warn "$PKG_NAME: Gatekeeper rejects it (spctl status $status)"
        problems=$((problems + 1))
    fi

    if [ -f "$ZIP_PATH.sha256" ]; then
        (CDPATH= cd -P -- "$VER_DIR" && /usr/bin/shasum -a 256 -c "$(/usr/bin/basename "$ZIP_PATH").sha256")
        status=$?
        if [ "$status" -ne 0 ]; then
            warn "the zip does not match its .sha256 (zipped again after the checksum?)"
            problems=$((problems + 1))
        fi
    fi

    if [ "$problems" -ne 0 ]; then
        die "verification failed ($problems problem(s) above)"
    fi
    info "everything verified"
    return 0
}

# --- main ---------------------------------------------------------------------

say "Command Workshop $VERSION for macOS"
info "repo:        $REPO_ROOT"
info "output:      $VER_DIR"
info "team:        $TEAM"
info "steps:      $STEPS"
if [ "$DRY_RUN" = "yes" ]; then
    info "MODE:        dry run - nothing is written"
fi
run_step /bin/mkdir -p "$VER_DIR"

if has_step check; then
    step_check
fi
if has_step appletbuilder; then
    step_appletbuilder
fi
if has_step skill; then
    step_skill
fi
if has_step plugin; then
    step_plugin
fi
if has_step package; then
    step_package
fi
if has_step assemble; then
    step_assemble
fi
if has_step symbols; then
    step_symbols
fi
if has_step sign; then
    step_sign
fi
if has_step notarize; then
    step_notarize
fi
if has_step staple; then
    step_staple
fi
if has_step zip; then
    step_zip
fi
if has_step verify; then
    step_verify
fi

say "Done"
info "folder: $STAGE_DIR"
info "zip:    $ZIP_PATH"
if [ -f "$VER_DIR/Release notes.md" ]; then
    info "notes:  $VER_DIR/Release notes.md"
fi
exit 0
