#!/bin/bash
# make-applet-linux-release.sh - makes the Linux release file of an applet for this machine's
# architecture: builds a fresh copy of the applet with this AppletBuilder, runs the applet's tests on
# that copy, and makes the download archive (make-applet-archive.sh) with the checksums of the engine
# release's packages, then its .sha256:
#
#   <Name>-<version>-linux-<arch>.tar.gz          the applet with install.sh, which installs the
#                                                 system packages the applet needs when they are
#                                                 missing, downloading them from the engine release
#                                                 and checking them against the checksums taken here
#   <Name>-<version>-linux-<arch>.tar.gz.sha256
#
# Runs on Linux, with an AppletBuilder installed from a Command Workshop release: the applet gets that
# release's engine, and install.sh downloads the packages from the same release. Publish the archives
# of both architectures (x86_64, aarch64) side by side with the macOS files.
#
# The other architecture's archive can be made on this machine with --engine-from: an applet build
# compiles nothing, it copies AppletBuilder's engine (the program in Contents/Linux and
# Command.framework) into the applet. So after the build and the tests with this machine's engine,
# the copy gets the same release's engine for the other architecture, taken from that architecture's
# AppletBuilder (AppletBuilder-<version>-linux-<arch>.tar.gz, unpacked; nothing in it runs here). An
# applet with programs or libraries of its own (an embedded Python, a helper tool) is refused: those
# are built for this machine. The other architecture's programs are not run here, so try its archive
# on such a machine before publishing it.
#
# The applet given is not changed: a build adds this system's engine and removes the other system's,
# so it runs on a copy, in a work folder inside the output folder that is removed at the end (kept
# when a step fails, to look at). The applet's source is usually a repository's bundle: Info.plist,
# PkgInfo and Resources, which both systems' builds fill in.
#
# Usage: make-applet-linux-release.sh [--tests <folder> | --no-tests] [--release-url <url>]
#                                     [--engine-from <AppletBuilder.app>] <applet>.app <output folder>
#   --tests <folder>   the applet's tests (default: Tests beside the applet; without one, no tests run)
#   --no-tests         runs no tests
#   --release-url      where install.sh downloads the packages from, and the checksums are taken from
#                      (default: the GitHub release of the engine version, as make-applet-archive.sh)
#   --engine-from      the AppletBuilder.app of the same release for the other architecture: makes the
#                      archive for that architecture (see above)
# Exit status: 0 made, 1 a step failed, 2 bad arguments.

umask 022

tests=""
run_tests=1
release_url=""
engine_from=""
arguments=()
while [ $# -gt 0 ]; do
    case "$1" in
        --tests|--release-url|--engine-from)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                printf 'make-applet-linux-release.sh: %s needs a value\n' "$1" >&2
                exit 2
            fi
            case "$1" in
                --tests) tests="$2" ;;
                --release-url) release_url="$2" ;;
                *) engine_from="$2" ;;
            esac
            shift 2
            ;;
        --no-tests) run_tests=0; shift ;;
        -*)
            printf 'make-applet-linux-release.sh: unknown option %s\n' "$1" >&2
            exit 2
            ;;
        *) arguments+=("$1"); shift ;;
    esac
done
if [ ${#arguments[@]} -ne 2 ]; then
    printf 'Usage: %s [--tests <folder> | --no-tests] [--release-url <url>] [--engine-from <AppletBuilder.app>] <applet>.app <output folder>\n' "$0" >&2
    exit 2
fi
if [ "$run_tests" -eq 0 ] && [ -n "$tests" ]; then
    printf 'make-applet-linux-release.sh: --tests and --no-tests are alternatives\n' >&2
    exit 2
fi
system="$(/usr/bin/uname -s)"
if [ "$system" != "Linux" ]; then
    printf 'make-applet-linux-release.sh runs on Linux (this is %s)\n' "$system" >&2
    exit 1
fi

source_given="${arguments[0]}"
source="$(CDPATH= cd -P -- "$source_given" 2>/dev/null && pwd)"
if [ -z "$source" ] || [ ! -f "$source/Contents/Info.plist" ]; then
    printf 'No applet bundle at %s\n' "$source_given" >&2
    exit 1
fi
case "$source" in
    *.app) ;;
    *)
        printf 'The applet bundle %s does not end in .app\n' "$source" >&2
        exit 1
        ;;
esac
applet_name="$(/usr/bin/basename -- "$source")"
if [ "$run_tests" -eq 1 ] && [ -z "$tests" ]; then
    default_tests="$(/usr/bin/dirname -- "$source")/Tests"
    if [ -d "$default_tests" ]; then
        tests="$default_tests"
    else
        printf 'No Tests folder beside %s: no tests run\n' "$source" >&2
        run_tests=0
    fi
fi
if [ "$run_tests" -eq 1 ] && [ ! -d "$tests" ]; then
    printf 'No tests folder %s\n' "$tests" >&2
    exit 1
fi

# This AppletBuilder: the script is in AppletBuilder.app/Contents/Resources/Linux
script_folder="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
appletbuilder="$script_folder/../Agents/appletbuilder"
archive_script="$script_folder/make-applet-archive.sh"
for needed in "$appletbuilder" "$archive_script"; do
    if [ ! -f "$needed" ]; then
        printf 'No %s: run the copy of this script inside AppletBuilder.app\n' "$needed" >&2
        exit 1
    fi
done
for tool in /usr/bin/sha256sum /usr/bin/mktemp /bin/cp /bin/rm /usr/bin/od /usr/bin/cmp /usr/bin/find; do
    if [ ! -x "$tool" ]; then
        printf 'No %s\n' "$tool" >&2
        exit 1
    fi
done

# linux_program <bundle>: the program in <bundle>/Contents/Linux, the one named like the bundle, else
# the only one there besides install-applet.sh (as make-applet-archive.sh finds it); prints nothing
# when there is none
linux_program() {
    local name="$(/usr/bin/basename -- "$1" .app)"
    if [ -f "$1/Contents/Linux/$name" ] && [ -x "$1/Contents/Linux/$name" ]; then
        printf '%s\n' "$1/Contents/Linux/$name"
        return
    fi
    local found=""
    local candidate
    for candidate in "$1/Contents/Linux"/*; do
        if [ -f "$candidate" ] && [ -x "$candidate" ] && [ "${candidate##*/}" != "install-applet.sh" ]; then
            found="$candidate"
        fi
    done
    if [ -n "$found" ]; then
        printf '%s\n' "$found"
    fi
}

# elf_machine <file>: the ELF machine number (183 aarch64, 62 x86_64; e_machine, 2 bytes at offset 18)
elf_machine() {
    /usr/bin/od -An -t u2 -j 18 -N 2 -- "$1" 2>/dev/null | /usr/bin/tr -d ' '
}

if [ -n "$engine_from" ]; then
    other_builder="$(CDPATH= cd -P -- "$engine_from" 2>/dev/null && pwd)"
    other_framework="$other_builder/Contents/Frameworks/Command.framework"
    if [ -z "$other_builder" ] || [ ! -f "$other_framework/Info.plist" ] || [ ! -f "$other_framework/swift-runtime-info" ]; then
        printf 'No AppletBuilder.app with a Linux Command.framework at %s\n' "$engine_from" >&2
        exit 2
    fi
    other_program="$(linux_program "$other_builder")"
    if [ -z "$other_program" ]; then
        printf 'No program in %s/Contents/Linux\n' "$other_builder" >&2
        exit 2
    fi
    other_machine="$(elf_machine "$other_program")"
    case "$other_machine" in
        183) other_architecture="aarch64" ;;
        62) other_architecture="x86_64" ;;
        *)
            printf 'Unknown ELF machine %s in %s\n' "${other_machine:-(none)}" "$other_program" >&2
            exit 2
            ;;
    esac
    this_architecture="$(/usr/bin/uname -m)"
    if [ "$other_architecture" = "$this_architecture" ]; then
        printf 'The AppletBuilder in %s is for this machine'"'"'s architecture (%s): leave out --engine-from\n' "$engine_from" "$this_architecture" >&2
        exit 2
    fi
fi

output_given="${arguments[1]}"
# Refused before anything is made: the applet given is not changed
case "$output_given" in
    /*) output_absolute="$output_given" ;;
    *) output_absolute="$PWD/$output_given" ;;
esac
case "$output_absolute/" in
    "$source/"*)
        printf 'The output folder %s is inside the applet %s\n' "$output_given" "$source" >&2
        exit 2
        ;;
esac
/bin/mkdir -p -- "$output_given"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make %s\n' "$output_given" >&2
    exit 1
fi
output="$(CDPATH= cd -P -- "$output_given" && pwd)"
if [ -z "$output" ]; then
    printf 'Cannot enter %s\n' "$output_given" >&2
    exit 1
fi
case "$output/" in
    "$source/"*)
        printf 'The output folder %s is inside the applet %s\n' "$output" "$source" >&2
        exit 2
        ;;
esac
work="$(/usr/bin/mktemp -d "$output/applet-release.XXXXXX")"
status=$?
if [ "$status" -ne 0 ] || [ -z "$work" ]; then
    printf 'Cannot make a work folder in %s\n' "$output" >&2
    exit 1
fi
# fail <message>: says what failed and where the work folder is kept
fail() {
    printf 'make-applet-linux-release.sh: %s (the work folder is kept: %s)\n' "$1" "$work" >&2
    exit 1
}

applet="$work/$applet_name"
printf '==> Copying %s\n' "$source"
/bin/cp -a -- "$source" "$applet"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot copy $source"
fi

# --force: the copy gets this AppletBuilder's engine even when it carries a framework of the same
# version from another build (a plain build keeps that one), and no question is asked
printf '==> Building the copy with %s\n' "$appletbuilder"
/bin/bash "$appletbuilder" build --force "$applet"
status=$?
# 2: validation warnings, which do not stop a build
if [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; then
    fail "the build failed (status $status)"
fi

if [ "$run_tests" -eq 1 ]; then
    printf '==> Testing the copy with %s\n' "$tests"
    /bin/bash "$appletbuilder" test "$applet" --tests "$tests"
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "the tests failed (status $status)"
    fi
fi

if [ -n "$engine_from" ]; then
    printf '==> Putting in the %s engine from %s\n' "$other_architecture" "$other_builder"
    copy_framework="$applet/Contents/Frameworks/Command.framework"
    # The same release for the other architecture: the framework's Info.plist (the engine version)
    # and swift-runtime-info (the Swift release and runtime) are the same files on both
    /usr/bin/cmp -s -- "$copy_framework/Info.plist" "$other_framework/Info.plist"
    info_status=$?
    /usr/bin/cmp -s -- "$copy_framework/swift-runtime-info" "$other_framework/swift-runtime-info"
    runtime_status=$?
    if [ "$info_status" -ne 0 ] || [ "$runtime_status" -ne 0 ]; then
        fail "the engine in $other_builder is not the one this AppletBuilder builds with (Command.framework's Info.plist or swift-runtime-info differ): give the AppletBuilder of this release for the other architecture"
    fi
    copy_program="$(linux_program "$applet")"
    if [ -z "$copy_program" ]; then
        fail "no program in $applet/Contents/Linux after the build"
    fi
    # Only the engine is replaced: the applet's own programs and libraries stay this machine's. Any
    # ELF file but the program and Command.framework is the applet's own, also one in Contents/Linux
    own_elf=""
    while IFS= read -r -d '' file; do
        if [ "$file" = "$copy_program" ]; then
            continue
        fi
        magic="$(/usr/bin/od -An -t x1 -N 4 -- "$file" 2>/dev/null | /usr/bin/tr -d ' \n')"
        if [ "$magic" = "7f454c46" ]; then
            own_elf="$file"
            break
        fi
    done < <(/usr/bin/find "$applet/Contents" -path "$copy_framework" -prune -o -type f -print0)
    if [ -n "$own_elf" ]; then
        fail "the applet has programs or libraries of its own (${own_elf#"$applet/"}), built for this machine: make the $other_architecture archive on an $other_architecture machine"
    fi
    /bin/rm -f -- "$copy_program"
    status=$?
    if [ "$status" -eq 0 ]; then
        /bin/cp -p -- "$other_program" "$copy_program"
        status=$?
    fi
    if [ "$status" -ne 0 ]; then
        fail "cannot replace ${copy_program#"$applet/"}"
    fi
    /bin/rm -rf -- "$copy_framework"
    status=$?
    if [ "$status" -eq 0 ]; then
        /bin/cp -Rp -- "$other_framework" "$copy_framework"
        status=$?
    fi
    if [ "$status" -ne 0 ]; then
        fail "cannot replace Command.framework"
    fi
    printf 'The tests ran with this machine'"'"'s engine; the %s programs are not run here: try the archive on an %s machine before publishing it\n' "$other_architecture" "$other_architecture"
fi

printf '==> Making the archive\n'
archive_options=(--download-checksums)
if [ -n "$release_url" ]; then
    archive_options+=(--release-url "$release_url")
fi
archive_report="$(/bin/bash "$archive_script" "${archive_options[@]}" "$applet" "$work/archive")"
status=$?
printf '%s\n' "$archive_report"
if [ "$status" -ne 0 ]; then
    fail "make-applet-archive.sh failed (status $status)"
fi
archive="$(printf '%s\n' "$archive_report" | /usr/bin/sed -n 's/^The archive: //p')"
if [ -z "$archive" ] || [ ! -f "$archive" ]; then
    fail "make-applet-archive.sh named no archive"
fi
archive_name="$(/usr/bin/basename -- "$archive")"
if [ -e "$output/$archive_name" ]; then
    fail "$output/$archive_name is there already: move it away first"
fi
/bin/mv -- "$archive" "$output/$archive_name"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot move $archive_name into $output"
fi
# Written from the output folder, so the file names no folder
checksum="$(CDPATH= cd -P -- "$output" && /usr/bin/sha256sum -- "$archive_name")"
status=$?
if [ "$status" -ne 0 ] || [ -z "$checksum" ]; then
    fail "cannot compute the SHA-256 of $output/$archive_name"
fi
printf '%s\n' "$checksum" > "$output/$archive_name.sha256"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot write $output/$archive_name.sha256"
fi

/bin/rm -rf -- "$work"
printf '==> Made %s and its .sha256\n' "$output/$archive_name"
exit 0
