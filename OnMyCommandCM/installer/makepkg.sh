#!/bin/sh
# makepkg.sh - build and sign the OnMyCommandCM installer package
#
# Written by PackageBuilder.app from "OnMyCommandCM.pkgbld" on 2026-12-15.
#
# Self-contained: Apple's command line tools are the only requirement, so
# this same step runs on a CI machine with no GUI session. The pipeline is a
# transcription of the app's own: verify the payload, stage it, pkgbuild,
# patch PackageInfo, productbuild, productsign, and land the signed package
# in the output folder. It ends at a signed package: notarization is a
# separate step, and the command to run is printed at the end.
#
# Usage: sh makepkg.sh [options]
#   --version <v>        Package version. Default: 6.0.1
#   --artifacts-dir <d>  Where the payload artifacts are. Default: /Users/tkukielk/git/OMC/OnMyCommandCM/installer/build/OnMyCommandCM.xcarchive/Products/Library/Contextual Menu Items
#   --output-dir <d>     Where the signed package lands. Default: /Users/tkukielk/git/OMC/OnMyCommandCM/installer/dist
#   --identity <i>       Installer signing identity. Default: (none)
#   --application-identity <i>
#                        Developer ID Application identity that signs the staged
#                        copy of an item with no signature. Default: (none - such items are refused)
#   --project-dir <d>    Folder the installer resources are read from.
#                        Default: the folder holding this script.
#   --unsigned           Skip the identity check and productsign; the result is a
#                        test-only package that macOS will not install elsewhere.
#   -h, --help           Show this help.

set -u

# --- The document, frozen at export time --------------------------------------
project_name='OnMyCommandCM'
package_version='6.0.1'
installer_identity=''
application_identity=''
artifacts_dir='/Users/tkukielk/git/OMC/OnMyCommandCM/installer/build/OnMyCommandCM.xcarchive/Products/Library/Contextual Menu Items'
output_dir='/Users/tkukielk/git/OMC/OnMyCommandCM/installer/dist'
project_dir="$(cd "$(/usr/bin/dirname "$0")" 2>/dev/null && pwd)"
[ -n "$project_dir" ] || project_dir="$(pwd)"
do_codesign='1'
needs_artifacts=1
build_date="$(/bin/date +%Y-%m-%d)"

# fail_hint, when set, is said under the error: what would have fixed it.
fail_hint=""
fail() {
    printf '\nERROR: %s\n' "$*" >&2
    [ -z "$fail_hint" ] || printf '       %s\n' "$fail_hint" >&2
    exit 1
}

announce() {
    printf '\n== %s ==\n' "$*"
}

require_option_value() {
    case "$2" in
        ''|-*) fail "$1 requires a value, got: '$2'" ;;
    esac
}

# A relative flag value is resolved against the caller's directory.
invocation_dir="$(pwd)"
absolute_path() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        *) printf '%s/%s' "$invocation_dir" "$1" ;;
    esac
}

usage() {
    /usr/bin/sed -n '2,/^$/p' "$0" | /usr/bin/sed 's/^#//; s/^ //'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)       require_option_value "$1" "${2-}"; package_version="$2"; shift 2 ;;
        --artifacts-dir) require_option_value "$1" "${2-}"; artifacts_dir="$(absolute_path "$2")"; shift 2 ;;
        --output-dir)    require_option_value "$1" "${2-}"; output_dir="$(absolute_path "$2")"; shift 2 ;;
        --project-dir)   require_option_value "$1" "${2-}"; project_dir="$(absolute_path "$2")"; shift 2 ;;
        --identity)      require_option_value "$1" "${2-}"; installer_identity="$2"; do_codesign=1; shift 2 ;;
        --unsigned)      do_codesign=0; shift ;;
        --application-identity) require_option_value "$1" "${2-}"; application_identity="$2"; shift 2 ;;
        -h|--help)       usage; exit 0 ;;
        *)               usage >&2; fail "Unknown option: $1" ;;
    esac
done

# The same value rules the app enforces: these are
# spliced into a filename and into XML, so they are constrained before they go
# anywhere.
case "$project_name" in
    ''|*[!A-Za-z0-9._-]*) fail "Project name '$project_name' is not usable in a filename" ;;
esac
case "$package_version" in
    ''|[!0-9]*) fail "Version '$package_version' must start with a digit" ;;
esac
case "$package_version" in
    *[!0-9A-Za-z.+_-]*) fail "Version '$package_version' may hold only letters, digits, . + _ or -" ;;
esac

if [ "$needs_artifacts" = "1" ] && [ -z "$artifacts_dir" ]; then
    fail "The payload references its artifacts folder - pass --artifacts-dir"
fi
[ -n "$output_dir" ] || fail "No output folder - pass --output-dir"

if [ "$do_codesign" = "1" ]; then
    [ -n "$installer_identity" ] || fail "No signing identity - pass --identity, or --unsigned for a test build"
    case "$(/usr/bin/security find-identity -p basic -v 2>/dev/null)" in
        *"$installer_identity"*) ;;
        *) fail "Identity not in this keychain: $installer_identity" ;;
    esac
fi
# The one that signs staged artifacts, looked up where codesign looks for it.
if [ -n "$application_identity" ]; then
    case "$(/usr/bin/security find-identity -p codesigning -v 2>/dev/null)" in
        *"\"$application_identity\""*) ;;
        *) fail "Application identity not in this keychain: $application_identity" ;;
    esac
fi

staging_dir="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/makepkg-XXXXXXXX")" || fail "mktemp failed"
cleanup() { /bin/rm -rf "$staging_dir"; }
trap cleanup EXIT

component_dir="$staging_dir/component"
# Every destination staged so far, normalized - read back by stage_entry's
# nesting check. Inside the scratch, so it goes away with the trap.
# Shared by every component, deliberately: two components installing to one
# path, or one inside another, is refused here for the same reason it is refused
# within a single component. The two component packages are built independently
# and nothing downstream objects - the later one just wins at install time.
staged_destinations="$staging_dir/staged_destinations"
/bin/mkdir -p "$component_dir" || fail "Could not create the staging directory"

# --- Verify -------------------------------------------------------------------
# The checks the document asserts about each artifact, transcribed from the
# app's verify stage. The messages name the mistake, not the symptom: a binary
# from "xcodebuild build" is signed with --timestamp=none and no hardened
# runtime, one from a machine missing its distribution xcconfig is ad-hoc
# signed, and a stale artifacts folder has no symptom at all except the
# version cross-check.

# The bundle's Info.plist, or nothing. A .framework is a versioned bundle and
# keeps its Info.plist under Versions/<v>/Resources with no Contents directory
# at all, so a Contents-only test reports that a framework is not a bundle and
# every check the entry asserts is silently skipped.
info_plist_of() {
    [ -d "$1" ] || return 1
    if [ -f "$1/Contents/Info.plist" ]; then printf '%s/Contents/Info.plist' "$1"; return 0; fi
    # Current first, so a framework with several versions answers for the one
    # it publishes.
    for ip_candidate in "$1"/Versions/Current/Resources/Info.plist \
                        "$1"/Versions/*/Resources/Info.plist \
                        "$1"/Resources/Info.plist "$1"/Info.plist; do
        if [ -f "$ip_candidate" ]; then printf '%s' "$ip_candidate"; return 0; fi
    done
    return 1
}

executable_of() {
    if [ -f "$1" ]; then printf '%s' "$1"; return 0; fi
    exe_info="$(info_plist_of "$1")" || return 1
    exe_name="$(/usr/bin/plutil -extract CFBundleExecutable raw -expect string "$exe_info" 2>/dev/null)" || exe_name=""
    if [ -z "$exe_name" ]; then
        exe_name="$(/usr/bin/basename "$1")"
        exe_name="${exe_name%.*}"
    fi
    # Contents/MacOS for an ordinary bundle; for a framework the executable
    # sits in the version directory beside Resources, which is two levels up
    # from the Info.plist.
    exe_version_dir="$(/usr/bin/dirname "$(/usr/bin/dirname "$exe_info")")"
    for exe_candidate in "$1/Contents/MacOS/$exe_name" \
                         "$exe_version_dir/$exe_name" \
                         "$1/$exe_name"; do
        if [ -f "$exe_candidate" ]; then printf '%s' "$exe_candidate"; return 0; fi
    done
    return 1
}

# codesign report for one slice ("" = whatever codesign picks) into $1.
# verify first: what --display prints about a signature that does not validate
# is not evidence of anything.
check_signature() {
    sig_report="$1"; sig_path="$2"; sig_arch="$3"; sig_label="$4"
    sig_signed_by="$5"; sig_hardened="$6"; sig_timestamp="$7"
    if [ -n "$sig_arch" ]; then
        /usr/bin/codesign --verify --strict --verbose=2 --arch "$sig_arch" "$sig_path" >"$sig_report" 2>&1 \
            || fail "$sig_label: the code signature does not verify: $(/bin/cat "$sig_report")"
        /usr/bin/codesign --display --verbose=4 --arch "$sig_arch" "$sig_path" >"$sig_report" 2>&1 \
            || fail "$sig_label: codesign could not read the signature"
    else
        /usr/bin/codesign --verify --strict --verbose=2 "$sig_path" >"$sig_report" 2>&1 \
            || fail "$sig_label: the code signature does not verify: $(/bin/cat "$sig_report")"
        /usr/bin/codesign --display --verbose=4 "$sig_path" >"$sig_report" 2>&1 \
            || fail "$sig_label: codesign could not read the signature"
    fi
    if [ -n "$sig_signed_by" ]; then
        # The leaf certificate only, as a prefix, exactly as the app matches it.
        found_authority="$(/usr/bin/sed -n 's/^Authority=//p' "$sig_report" | /usr/bin/head -n 1)"
        case "$found_authority" in
            "$sig_signed_by"*) ;;
            *) fail "$sig_label: expected a signature from '$sig_signed_by', found ${found_authority:-nothing - the signature is ad-hoc}" ;;
        esac
    fi
    if [ "$sig_timestamp" = "1" ] && ! /usr/bin/grep -q '^Timestamp=' "$sig_report"; then
        fail "$sig_label: signed without a secure timestamp - notarization will reject it. A binary built with 'xcodebuild build' is signed this way; rebuild with 'xcodebuild archive'."
    fi
    if [ "$sig_hardened" = "1" ]; then
        case "$(/usr/bin/grep '^CodeDirectory ' "$sig_report" | /usr/bin/head -n 1)" in
            *"(runtime)"*|*"(runtime,"*|*",runtime)"*|*",runtime,"*) ;;
            *) fail "$sig_label: not signed with the hardened runtime - notarization will reject it. Rebuild with 'xcodebuild archive', or sign with codesign --options runtime." ;;
        esac
    fi
}

# check_artifact_signature <path> <label> <signed_by> <hardened> <timestamp>
#
# Every slice, as the app checks it. Used on a source by verify_entry and on a
# signed copy by stage_entry.
check_artifact_signature() {
    c_path="$1"; c_label="$2"
    c_report="$staging_dir/codesign.txt"
    c_executable="$(executable_of "$c_path")" || c_executable=""
    c_slices=""
    [ -z "$c_executable" ] || c_slices="$(/usr/bin/lipo -archs "$c_executable" 2>/dev/null)" || c_slices=""
    case "$c_slices" in
        *' '*) ;;
        *) c_slices="" ;;
    esac
    if [ -z "$c_slices" ]; then
        check_signature "$c_report" "$c_path" "" "$c_label" "$3" "$4" "$5"
        return 0
    fi
    # The whole file first, then every slice: an --arch pass validates the slice
    # it is aimed at and nothing else, so data appended after the signed region
    # passes every per-slice check and is refused only by the whole-file strict
    # validation.
    /usr/bin/codesign --verify --strict --verbose=2 "$c_path" >"$c_report" 2>&1 \
        || fail "$c_label: the code signature does not verify: $(/bin/cat "$c_report")"
    set -f
    for c_arch in $c_slices; do
        set +f
        check_signature "$c_report" "$c_path" "$c_arch" "$c_label" "$3" "$4" "$5"
        set -f
    done
    set +f
}

# --- Signing what arrives unsigned -------------------------------------------
# The app's staging step, transcribed. With an application identity, an item
# whose assertions ask for a signature, and that has a slice with no
# certificate's signature - none at all, or the ad-hoc one the linker writes - is signed as
# a staged copy with the hardened runtime and a secure timestamp, then checked
# against those assertions. The artifacts folder is only ever read.

# is_signable <path>: a Mach-O file, or a bundle with a Contents/Info.plist - an
# app, a plug-in, a loadable bundle - but not a framework.
is_signable() {
    g_executable="$(executable_of "$1")" || return 1
    /usr/bin/lipo -archs "$g_executable" >/dev/null 2>&1 || return 1
    [ -f "$1" ] && return 0
    case "${1%/}" in
        *.framework) return 1 ;;
        *) [ -d "$1" ] && [ -f "$1/Contents/Info.plist" ] ;;
    esac
}

# lacks_certificate <path>: succeeds when some slice has no certificate's
# signature.
lacks_certificate() {
    l_executable="$(executable_of "$1")" || l_executable=""
    l_slices=""
    [ -z "$l_executable" ] || l_slices="$(/usr/bin/lipo -archs "$l_executable" 2>/dev/null)" || l_slices=""
    case "$l_slices" in
        *' '*) ;;
        *) l_slices="native" ;;
    esac
    l_report="$staging_dir/codesign-probe.txt"
    set -f
    for l_arch in $l_slices; do
        set +f
        if [ "$l_arch" = "native" ]; then
            /usr/bin/codesign --display --verbose=4 "$1" >"$l_report" 2>&1
        else
            /usr/bin/codesign --display --verbose=4 --arch "$l_arch" "$1" >"$l_report" 2>&1
        fi
        l_status=$?
        l_unsigned="$(/usr/bin/grep -c 'code object is not signed at all' "$l_report")"
        l_authority="$(/usr/bin/grep -c '^Authority=' "$l_report")"
        [ "$l_unsigned" = "0" ] || return 0
        if [ "$l_status" = "0" ] && [ "$l_authority" = "0" ]; then
            return 0
        fi
        set -f
    done
    set +f
    return 1
}

# sign_staged <path> <label>
#
# Signing replaces a signature, so what the old one carried is handed back: its
# entitlements, and a bare executable's identifier (one with no signature is
# named after itself). A bundle goes through the signer written out below, which
# signs its nested code inside out.
sign_staged() {
    t_entitlements="$staging_dir/sign-entitlements.plist"
    t_details="$staging_dir/sign-details.txt"
    t_log="$staging_dir/sign.txt"
    /bin/rm -f "$t_entitlements"
    /usr/bin/codesign --display --verbose=2 --entitlements - --xml "$1" >"$t_entitlements" 2>"$t_details"
    [ -s "$t_entitlements" ] || /bin/rm -f "$t_entitlements"
    # Except get-task-allow, a debug build's, which the notary service refuses.
    [ ! -f "$t_entitlements" ] || /usr/bin/plutil -remove 'com\.apple\.security\.get-task-allow' "$t_entitlements" >/dev/null 2>&1
    if [ -d "$1" ]; then
        [ -f "$staging_dir/codesign_applet.sh" ] \
            || fail "$2 is a bundle with no signature, and this script was exported from a document with no application identity, so it has no signer for bundles. Export it again after choosing one, or sign $2 before running this script."
        if [ -f "$t_entitlements" ]; then
            /bin/sh "$staging_dir/codesign_applet.sh" --brief --no-entitlements-search "$1" "$application_identity" "$t_entitlements" >"$t_log" 2>&1
        else
            /bin/sh "$staging_dir/codesign_applet.sh" --brief --no-entitlements-search "$1" "$application_identity" >"$t_log" 2>&1
        fi
        t_status=$?
        # The signer registers what it signed with Launch Services, which is
        # wrong for a copy in a scratch folder.
        /System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister -u "$1" >/dev/null 2>&1
        [ "$t_status" = "0" ] || fail "Could not sign $2 with $application_identity: $(/bin/cat "$t_log")"
        return 0
    fi
    t_identifier="$(/usr/bin/sed -n 's/^Identifier=//p' "$t_details" | /usr/bin/head -n 1)"
    [ -n "$t_identifier" ] || t_identifier="$(/usr/bin/basename "$1")"
    /bin/chmod u+w "$1"
    if [ -f "$t_entitlements" ]; then
        /usr/bin/codesign --force --options runtime --timestamp --identifier "$t_identifier" \
            --entitlements "$t_entitlements" --sign "$application_identity" "$1" >"$t_log" 2>&1
    else
        /usr/bin/codesign --force --options runtime --timestamp --identifier "$t_identifier" \
            --sign "$application_identity" "$1" >"$t_log" 2>&1
    fi
    t_status=$?
    [ "$t_status" = "0" ] || fail "Could not sign $2 with $application_identity: $(/bin/cat "$t_log")"
}

# verify_entry <source> <archs> <signed_by> <hardened> <timestamp> <version_flag>
verify_entry() {
    v_source="$1"; v_archs="$2"; v_signed_by="$3"
    v_hardened="$4"; v_timestamp="$5"; v_version_flag="$6"
    v_label="$(/usr/bin/basename "$v_source")"
    # The app's rule, transcribed: a link would be staged as a copy of what it
    # points to, so it is refused before -e, which follows it. Every trailing
    # slash is dropped, as the app does: "[ -L link/ ]" follows the link.
    v_link="$v_source"
    while [ "$v_link" != "/" ] && [ "${v_link%/}" != "$v_link" ]; do v_link="${v_link%/}"; done
    [ ! -L "$v_link" ] || fail "$v_label is a symbolic link: $v_source - point the source at what it links to, or make the link in a postinstall script"
    [ -e "$v_source" ] || fail "$v_label is not on disk: $v_source"
    [ -r "$v_source" ] || fail "$v_label cannot be read: $v_source"

    if [ -z "$v_archs" ] && [ -z "$v_signed_by" ] && [ "$v_hardened" != "1" ] \
        && [ "$v_timestamp" != "1" ] && [ -z "$v_version_flag" ]; then
        printf '  %s: nothing asserted, nothing checked\n' "$v_label"
        return 0
    fi

    v_executable="$(executable_of "$v_source")" || v_executable=""

    if [ -n "$v_archs" ]; then
        [ -n "$v_executable" ] || fail "$v_label: no Mach-O executable to read architectures from"
        v_found="$(/usr/bin/lipo -archs "$v_executable" 2>/dev/null)" || v_found=""
        # Globbing off around the loop: architecture names are bare tokens, but
        # a glob character in a hand-edited list would otherwise produce one
        # refusal per matching filename in the working directory.
        set -f
        for v_arch in $v_archs; do
            case " $v_found " in
                *" $v_arch "*) ;;
                *) set +f; fail "$v_label: not built for $v_arch - lipo reports [$v_found]. arm64e is a separate architecture, not a superset of arm64." ;;
            esac
        done
        set +f
        printf '  %s: built for %s\n' "$v_label" "$v_found"
    fi

    if [ -n "$v_signed_by" ] || [ "$v_hardened" = "1" ] || [ "$v_timestamp" = "1" ]; then
        if [ -n "$application_identity" ] && is_signable "$v_source" && lacks_certificate "$v_source"; then
            # Signed later, as a staged copy, and checked then. Whether the
            # identity is one the entry accepts is known now, before anything
            # is signed.
            if [ -n "$v_signed_by" ]; then
                case "$application_identity" in
                    "$v_signed_by"*) ;;
                    *) fail "$v_label: it would be signed with '$application_identity', but it has to be signed by '$v_signed_by'" ;;
                esac
            fi
            printf '  %s: no signature of its own - the staged copy will be signed with %s\n' "$v_label" "$application_identity"
        else
            # Said only where signing the staged copy would have fixed it.
            if [ -z "$application_identity" ] && is_signable "$v_source" && lacks_certificate "$v_source"; then
                fail_hint="It has no signature, or only an ad-hoc one: pass --application-identity and this script signs the copy it packages."
            fi
            check_artifact_signature "$v_source" "$v_label" "$v_signed_by" "$v_hardened" "$v_timestamp"
            printf '  %s: signature ok\n' "$v_label"
            fail_hint=""
        fi
    fi

    if [ -n "$v_version_flag" ]; then
        v_info="$(info_plist_of "$v_source")" || v_info=""
        if [ -n "$v_info" ]; then
            # A bundle answers from its Info.plist rather than by being run.
            v_reported="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -expect string "$v_info" 2>/dev/null)" || v_reported=""
        else
            v_line="$("$v_source" "$v_version_flag" </dev/null 2>/dev/null | /usr/bin/head -n 1)" || v_line=""
            v_reported="$(printf '%s' "$v_line" | /usr/bin/grep -oE '[0-9]+(\.[0-9]+)+([0-9A-Za-z.+_-]*)?' 2>/dev/null | /usr/bin/head -n 1)" || v_reported=""
        fi
        [ -n "$v_reported" ] || fail "$v_label: reports no version to compare against $component_version"
        if [ "$v_reported" != "$component_version" ]; then
            fail "$v_label: reports version $v_reported, but this is being built as $component_version. The artifacts folder may be stale."
        fi
        printf '  %s: reports version %s\n' "$v_label" "$v_reported"
    fi
    return 0
}

# pb_normalize_path <path>
#
# Collapse runs of slashes, drop "." components, and drop any trailing slash.
# Deliberately does NOT resolve "..", which is refused outright instead:
# resolving it lexically is wrong wherever a symlink is involved.
#
# The trailing slash is not cosmetic. Without this, "dirname" on a destination
# ending in "/" returns the symlink's PARENT rather than the symlink, so the
# containment test below inspects the wrong node and passes; and "[ -L x/ ]" is
# FALSE, because a trailing slash makes the kernel resolve the link - while
# "ditto" still writes straight through it.
pb_normalize_path() {
    n_path="$1"; n_leading=""; n_rest="$n_path"; n_result=""
    case "$n_path" in
        /*) n_leading="/" ;;
    esac
    while [ -n "$n_rest" ]; do
        n_part="${n_rest%%/*}"
        case "$n_rest" in
            */*) n_rest="${n_rest#*/}" ;;
            *) n_rest="" ;;
        esac
        case "$n_part" in
            ''|.) continue ;;
        esac
        n_result="$n_result/$n_part"
    done
    if [ -z "$n_result" ]; then
        printf '%s' "${n_leading:-.}"
    elif [ -n "$n_leading" ]; then
        printf '%s' "$n_result"
    else
        printf '%s' "${n_result#/}"
    fi
}

# pb_assert_inside <path-that-must-exist> <root> <destination-for-the-message>
pb_assert_inside() {
    a_real="$(cd -P "$1" 2>/dev/null && /bin/pwd -P)"
    a_root="$(cd -P "$2" 2>/dev/null && /bin/pwd -P)"
    if [ -z "$a_real" ] || [ -z "$a_root" ]; then
        fail "Could not resolve the staging path for $3"
    fi
    case "$a_real" in
        "$a_root"|"$a_root"/*) ;;
        *) fail "Destination $3 resolves outside the payload root" ;;
    esac
}

# stage_entry <source> <destination> <mode> <signed_by> <hardened> <timestamp>
#
# This carries its own copy of the app's payload-root containment guard rather
# than calling into a library, because it runs on a build machine where no
# library exists. It must stay in step with stage_payload_root in
# lib.packagebuilder.build.sh: a document the app refuses to build must not be
# buildable by the script the app exported from it.
stage_entry() {
    s_source="$1"; s_destination="$2"; s_mode="$3"
    s_signed_by="${4-}"; s_hardened="${5-}"; s_timestamp="${6-}"
    # Refused outright rather than resolved: resolving ".." lexically is wrong
    # wherever a symlink is involved.
    case "/$s_destination/" in
        */../*) fail "Destination $s_destination must not contain \"..\"" ;;
    esac
    # A newline would be recorded as its first line only in the line-oriented
    # record file below, so the nesting check would compare a truncated string
    # and let a nesting document through - which is exactly the invariant this
    # helper's header promises. Refused rather than escaped: a newline in an
    # install path is not something to guess the intent of.
    if [ "$s_destination" != "$(printf '%s' "$s_destination" | /usr/bin/tr -d '\n')" ]; then
        fail "Destination contains a line break, which cannot be installed"
    fi
    s_destination="$(pb_normalize_path "$s_destination")"
    case "$s_destination" in
        "$install_location"|"${install_location%/}/"*) ;;
        *) fail "Destination $s_destination is not under the install location $install_location" ;;
    esac
    s_relative="${s_destination#"${install_location%/}"}"
    s_relative="${s_relative#/}"
    [ -n "$s_relative" ] || fail "Destination $s_destination stages to nothing"

    # Two destinations may not nest, and neither may repeat - the same
    # precondition the app applies before it stages anything. This was the last
    # guard the app had and this copy did not, which made the comment above
    # false: the app refused a nesting document and then handed you a script
    # that built it. Compared against the destinations already staged in THIS
    # run, read from a file so the loop does not run in a subshell.
    if [ -f "$staged_destinations" ]; then
        while IFS= read -r s_prev; do
            [ -n "$s_prev" ] || continue
            if [ "$s_prev" = "$s_destination" ]; then
                fail "Destination $s_destination is installed to twice"
            fi
            case "$s_destination/" in
                "$s_prev"/*) fail "Destination $s_destination installs inside $s_prev" ;;
            esac
            case "$s_prev/" in
                "$s_destination"/*) fail "Destination $s_prev installs inside $s_destination" ;;
            esac
        done < "$staged_destinations"
    fi
    printf '%s\n' "$s_destination" >> "$staged_destinations"

    s_target="$payload_root/$s_relative"
    s_parent="$(/usr/bin/dirname "$s_target")"

    # BEFORE mkdir, not after. "mkdir -p" follows symlink components, so by the
    # time the parent exists the escape has already happened - the refusal would
    # be accurate and too late, with directories already created outside. Climb
    # to the deepest ancestor that exists and check that one; if it resolves
    # outside, everything mkdir would create beneath it does too.
    s_ancestor="$s_parent"
    while [ ! -d "$s_ancestor" ]; do
        s_next="$(/usr/bin/dirname "$s_ancestor")"
        [ "$s_next" != "$s_ancestor" ] || break
        s_ancestor="$s_next"
    done
    pb_assert_inside "$s_ancestor" "$payload_root" "$s_destination"

    /bin/mkdir -p "$s_parent" || fail "Could not create the staging path for $s_relative"
    # And again once it exists, as the backstop. This is the check that sees what
    # the file system sees, and the reason the string comparisons above are not
    # enough on their own: APFS folds case and folds NFD to NFC, so two
    # destinations that compare unequal as strings can name one directory.
    pb_assert_inside "$s_parent" "$payload_root" "$s_destination"

    # And the leaf, which the parent check cannot cover: "ditto" of a directory
    # onto an existing symlink writes through it, and "chmod" without -h follows
    # it. The payload root is this script's own, so a symlink already sitting
    # here was put there by an earlier entry.
    if [ -L "$s_target" ]; then
        fail "Destination $s_destination is a symlink staged by an earlier item"
    fi
    /usr/bin/ditto "$s_source" "$s_target" || fail "Could not copy $s_source"
    # Signed before the mode is applied: signing rewrites the file, and a mode
    # such as 0555 would forbid it. Decided on the source, with the test
    # verify_entry used to leave the signature checks to this step: the staged
    # copy can carry another name, is_signable reads the name, and the copy
    # would ship unsigned and unchecked.
    if [ -n "$application_identity" ] &&
       { [ -n "$s_signed_by" ] || [ "$s_hardened" = "1" ] || [ "$s_timestamp" = "1" ]; } &&
       is_signable "$s_source" && lacks_certificate "$s_source"; then
        sign_staged "$s_target" "$s_relative"
        check_artifact_signature "$s_target" "$s_relative" "$s_signed_by" "$s_hardened" "$s_timestamp"
        printf '  signed %s with %s\n' "$s_relative" "$application_identity"
    fi
    /bin/chmod "$s_mode" "$s_target" || fail "Could not set mode $s_mode on $s_relative"
    printf '  staged %s\n' "$s_relative"
}

identifier='com.abracode.pkg.OnMyCommandCM'
component_version="$package_version"
install_location='/'
overwrite_permissions='false'
payload_root="$staging_dir"/'root'
/bin/mkdir -p "$payload_root" || fail "Could not create the staging directory"

announce "VERIFY the payload against what the document asserts"
verify_entry ''"$artifacts_dir"'/OnMyCommandCM.plugin' 'x86_64 arm64 ' 'Developer ID Application' '1' '1' '--version'

announce "STAGE the payload"
stage_entry ''"$artifacts_dir"'/OnMyCommandCM.plugin' '/Library/Contextual Menu Items/OnMyCommandCM.plugin' '0755' 'Developer ID Application' '1' '1'

scripts_dir="$staging_dir"/'scripts'
/bin/rm -rf "$scripts_dir"
/bin/mkdir -p "$scripts_dir" || fail "Could not create the scripts directory"
/bin/cp ''"$project_dir"'/scripts/postinstall.sh' "$scripts_dir/postinstall" || fail "postinstall script is not there"
/bin/chmod 755 "$scripts_dir/postinstall"

announce "PKGBUILD component package"
component_package="$component_dir"/'OnMyCommandCM.pkg'
bundle_relocatable=NO
# Bundles are not relocatable unless the document asks: a
# relocatable bundle makes Installer follow Spotlight to any existing copy of
# the bundle identifier - a stale copy in ~/Downloads silently becomes the
# install target. pkgbuild --analyze writes a component plist, and every
# entry's BundleIsRelocatable is set to $bundle_relocatable, never left to
# pkgbuild: up to macOS 26 it made bundles relocatable, on macOS 27 it makes
# none. No entries means no bundles, and the plist is not passed at all.
component_plist="$staging_dir/component.plist"
/usr/bin/pkgbuild --analyze --root "$payload_root" "$component_plist" >/dev/null 2>&1 \
    || fail "pkgbuild --analyze failed"
# Treating an unreadable plist as "no bundles" would drop --component-plist and
# ship pkgbuild's default for relocation, whatever this macOS makes it - the
# exact hazard this block exists to prevent, with nothing printed. And
# "readable" is not enough: plutil reads a file of garbage as an old-style plist holding one bare string. So the
# file is converted to XML, and the root must be an array, which is what
# --analyze always writes - "<array/>" when there are no bundles. Only then is a
# missing entry 0 taken to mean there are no bundles. The root element is the
# only one at column 0; everything inside it is indented.
component_xml="$staging_dir/component.xml"
/usr/bin/plutil -convert xml1 -o "$component_xml" "$component_plist" >/dev/null 2>&1
converted=$?
if [ "$converted" -ne 0 ]; then
    fail "Could not read the component plist that pkgbuild --analyze wrote: $component_plist"
fi
/usr/bin/grep -q '^<array' "$component_xml"
is_array=$?
if [ "$is_array" -ne 0 ]; then
    fail "The component plist that pkgbuild --analyze wrote is not an array: $component_plist"
fi

reloc_index=0
while true; do
    /usr/bin/plutil -extract "$reloc_index" xml1 -o /dev/null "$component_plist" >/dev/null 2>&1
    entry_present=$?
    if [ "$entry_present" -ne 0 ]; then
        break
    fi
    # "-replace" creates the key when --analyze left it out, which it does for
    # a bundle it does not consider relocatable, and on macOS 27 for every one.
    /usr/bin/plutil -replace "$reloc_index.BundleIsRelocatable" -bool "$bundle_relocatable" "$component_plist" \
        || fail "Could not set relocation for bundle $reloc_index"
    reloc_index=$((reloc_index + 1))
done
if [ "$reloc_index" -eq 0 ]; then
    component_plist=""
fi
if [ -n "$component_plist" ]; then
    /usr/bin/pkgbuild --root "$payload_root" --identifier "$identifier" --version "$component_version" \
        --install-location "$install_location" --ownership recommended \
        --scripts "$scripts_dir" --component-plist "$component_plist" "$component_package" \
        || fail "pkgbuild failed"
else
    /usr/bin/pkgbuild --root "$payload_root" --identifier "$identifier" --version "$component_version" \
        --install-location "$install_location" --ownership recommended \
        --scripts "$scripts_dir" "$component_package" \
        || fail "pkgbuild failed"
fi

# pkgbuild always writes overwrite-permissions="true", which tells Installer to
# apply the BOM's root:wheel owner and mode to directories that already exist -
# with a payload under /usr/local that resets a Homebrew user's /usr/local.
# pkgbuild has no option for it, so PackageInfo is patched through an
# expand/flatten round trip; --expand keeps Payload and Bom opaque. The grep is
# not decoration: a silently failed sed would ship the harmful package.
expand_dir="$staging_dir/expand"
# Removed first. pkgutil --expand refuses a directory that already exists, and
# with several components this block runs once per component into the same
# scratch path - so the second one failed outright until this line was here.
/bin/rm -rf "$expand_dir"
/usr/sbin/pkgutil --expand "$component_package" "$expand_dir" || fail "pkgutil --expand failed"
[ -f "$expand_dir/PackageInfo" ] || fail "The component package has no PackageInfo"
/usr/bin/sed -i '' "s/overwrite-permissions=\"[a-z]*\"/overwrite-permissions=\"$overwrite_permissions\"/" "$expand_dir/PackageInfo"
/usr/bin/grep -q "overwrite-permissions=\"$overwrite_permissions\"" "$expand_dir/PackageInfo" \
    || fail "Could not set overwrite-permissions to $overwrite_permissions"
/bin/rm -f "$component_package"
/usr/sbin/pkgutil --flatten "$expand_dir" "$component_package" || fail "pkgutil --flatten failed"
printf 'overwrite-permissions set to %s\n' "$overwrite_permissions"

announce "PRODUCTBUILD distribution package"
dist_xml="$staging_dir/Distribution.xml"
: > "$dist_xml" || fail "Could not write the Distribution XML"
printf '%s' '<?xml version="1.0" encoding="UTF-8"?>' >> "$dist_xml"
printf '%s' '<installer-gui-script minSpecVersion="2">' >> "$dist_xml"
printf '%s' '    <options hostArchitectures="arm64,x86_64" customize="never" require-scripts="false"/>' >> "$dist_xml"
printf '%s' '    <volume-check>' >> "$dist_xml"
printf '%s' '        <allowed-os-versions>' >> "$dist_xml"
printf '%s' '            <os-version min="14.6"/>' >> "$dist_xml"
printf '%s' '        </allowed-os-versions>' >> "$dist_xml"
printf '%s' '    </volume-check>' >> "$dist_xml"
printf '%s' '    <title>Command Workshop Contextual Menu Plug-in</title>' >> "$dist_xml"
printf '%s' '    <license file="license.txt"/>' >> "$dist_xml"
printf '%s' '    <welcome file="welcome.txt"/>' >> "$dist_xml"
printf '%s' '    <conclusion file="conclusion.txt"/>' >> "$dist_xml"
printf '%s' '    <choices-outline>' >> "$dist_xml"
printf '%s' '        <line choice="com_abracode_pkg_OnMyCommandCM_choice"/>' >> "$dist_xml"
printf '%s' '    </choices-outline>' >> "$dist_xml"
printf '%s' '    <choice id="com_abracode_pkg_OnMyCommandCM_choice" title="OnMyCommandCM.plugin" description="">' >> "$dist_xml"
printf '%s' '        <pkg-ref id="com.abracode.pkg.OnMyCommandCM"/>' >> "$dist_xml"
printf '%s' '    </choice>' >> "$dist_xml"
printf '%s%s%s' '    <pkg-ref id="com.abracode.pkg.OnMyCommandCM" version="' "$package_version" '" auth="Root">#OnMyCommandCM.pkg</pkg-ref>' >> "$dist_xml"
printf '%s' '</installer-gui-script>' >> "$dist_xml"

resources_dir="$staging_dir/Resources"
/bin/mkdir -p "$resources_dir" || fail "Could not create the resources directory"
/usr/bin/ditto ''"$project_dir"'/resources/license.txt' "$resources_dir/"'license.txt' || fail "LICENSE resource is not there"
/usr/bin/ditto ''"$project_dir"'/resources/welcome.txt' "$resources_dir/"'welcome.txt' || fail "WELCOME resource is not there"
/usr/bin/ditto ''"$project_dir"'/resources/conclusion.txt' "$resources_dir/"'conclusion.txt' || fail "CONCLUSION resource is not there"

unsigned_package="$staging_dir/$project_name-unsigned.pkg"
/usr/bin/productbuild --distribution "$staging_dir/Distribution.xml" \
    --resources "$resources_dir" --package-path "$component_dir" "$unsigned_package" \
    || fail "productbuild failed"

package_name=''"$project_name"'_'"$package_version"'.pkg'
# A path separator here would put every write below outside --output-dir
# entirely: "../elsewhere.pkg" lands one directory above it and reports
# success. The app refuses the same value in its signing preconditions, and
# the exported script has to refuse it too, since --version reaches this name.
case "$package_name" in
    ''|*/*) fail "The package file name '$package_name' must not be empty or contain a path separator" ;;
esac
case "$package_name" in
    *.pkg|*.PKG|*.Pkg) unsigned_name="${package_name%.*}-unsigned.pkg" ;;
    *) unsigned_name="$package_name-unsigned.pkg"; package_name="$package_name.pkg" ;;
esac
/bin/mkdir -p "$output_dir" || fail "Could not create the output folder $output_dir"

if [ "$do_codesign" = "1" ]; then
    announce "PRODUCTSIGN installer package"
    # Signed in the staging directory and verified there, then landed through a
    # sibling temp file and a rename, so the output folder never holds an
    # unsigned or half-written package under a real name.
    staged_signed="$staging_dir/signed.pkg"
    /usr/bin/productsign --sign "$installer_identity" "$unsigned_package" "$staged_signed" \
        || fail "productsign failed; the output folder was not touched"
    /usr/sbin/pkgutil --check-signature "$staged_signed" \
        || fail "The signed package did not verify; the output folder was not touched"
    landing="$output_dir/.$package_name.$$.makepkg"
    /bin/cp "$staged_signed" "$landing" || fail "Could not write into $output_dir"
    /bin/mv -f "$landing" "$output_dir/$package_name" \
        || { /bin/rm -f "$landing"; fail "Could not put the signed package in place"; }
    final_package="$output_dir/$package_name"
else
    announce "UNSIGNED build - skipping productsign"
    # Landed the same way the signed package is, for the same reason: a copy
    # written straight onto the final name leaves a truncated .pkg under that
    # name if it is interrupted, and a truncated package looks like a finished
    # one until something tries to expand it.
    landing="$output_dir/.$unsigned_name.$$.makepkg"
    /bin/cp "$unsigned_package" "$landing" || fail "Could not write into $output_dir"
    /bin/mv -f "$landing" "$output_dir/$unsigned_name" \
        || { /bin/rm -f "$landing"; fail "Could not put the package in place"; }
    final_package="$output_dir/$unsigned_name"
fi

announce "DONE"
printf 'Package:    %s\n' "$final_package"
printf 'Version:    %s\n' "$package_version"
printf 'Identifier: %s\n' 'com.abracode.pkg.OnMyCommandCM'
printf '\n'
if [ "$do_codesign" = "1" ]; then
    printf 'This package is signed but NOT notarized. Notarize and staple it with:\n'
    printf '  xcrun notarytool submit "%s" --keychain-profile <profile> --wait\n' "$final_package"
    printf '  xcrun stapler staple "%s"\n' "$final_package"
    printf 'where <profile> was made once with: xcrun notarytool store-credentials\n'
    printf 'Or open it in Notarize.app, with "Sign before submitting" turned off.\n'
else
    printf 'NOT signed and NOT notarized. Do not distribute this package.\n'
fi
