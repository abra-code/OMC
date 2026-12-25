#!/bin/bash
# make-applet-archive.sh - makes the download archive of a Linux Command Engine applet: the applet
# bundle and, beside it, install.sh, the installer that brings everything the applet needs on a machine
# that may not have the system packages Command Engine applets need yet. Runs on Linux, on an applet
# bundle made for Linux (by AppletBuilder or make-applet-bundle.sh), on a machine where the applet runs
# (the plister in its framework reads the plists). An applet made for the other architecture (see
# make-applet-linux-release.sh --engine-from) is read with the plister of the AppletBuilder this script
# is in; so is one on macOS, where the script runs in the macOS AppletBuilder.
#
# The archive, <Name>-<applet version>-linux-<architecture>.tar.gz, holds one folder of the same name:
#   <Name>.app       the applet
#   install.sh       the installer (this folder's install.sh); the user runs ./install.sh
#   install-info     what install.sh needs to know: the applet's name and identifier, its engine
#                    version, the Swift release its programs were built with and the Swift runtime
#                    version they load (6.4: the command-engine-swift-6.4 package, which takes the
#                    compatible 6.4.x releases), the architecture, the address the packages are
#                    downloaded from, what the applet declares it needs from the system
#                    (CommandAppletLinuxDependencies, a dependency= line each, as its
#                    install-applet.sh --dependencies prints them) and whether it has file services
#   packages.sha256  with --packages or --download-checksums: the SHA-256 of each package install.sh
#                    may use; install.sh refuses a package that does not match
#   packages/        with --include-packages: those packages themselves, so nothing is downloaded
#   README.txt       how to install
#
# Usage: make-applet-archive.sh [--packages <folder> | --download-checksums] [--include-packages]
#                               [--release-url <url>] [--allow-debug-engine] [--installer <install.sh>]
#                               <applet>.app <output folder>
#   --packages          a folder holding the packages of the applet's engine release (command-engine
#                       and command-engine-swift-<runtime version>, .deb and/or .rpm, as OMC's
#                       release publishes them; also the file managers' plug-ins,
#                       command-engine-files-*, where the folder has them); their checksums go into
#                       the archive
#   --download-checksums  takes the checksums from the release instead: <file>.sha256 beside each
#                       package at the release address, as OMC's release publishes them; every
#                       package install.sh may use must have one. Pins the packages as they are
#                       when the archive is made, without downloading them
#   --include-packages  also copies those packages into the archive (needs --packages)
#   --release-url       where install.sh downloads the packages from (default: OMC's GitHub release
#                       of the engine version, https://github.com/abra-code/OMC/releases/download/v<version>)
#   --allow-debug-engine  makes the archive even when the applet's engine is a debug build (for
#                       testing on your own machines only). Without it the script refuses one: a
#                       debug engine has the integration-test surface built in, which lets a process
#                       that starts the applet drive it, and the build machine's toolchain folder on
#                       its library search path.
#   --installer         the install.sh to put in the archive (default: the one beside this script); the
#                       release script on macOS gives the Linux AppletBuilder's, of the engine's release
# Exit status: 0 made, 1 failed, 2 bad arguments.

umask 022

# SHA-256: sha256sum on Linux, shasum on macOS; both print "<sum>  <file>"
host_system="$(/usr/bin/uname -s)"
if [ "$host_system" = "Darwin" ]; then
    sha256_command=(/usr/bin/shasum -a 256)
else
    sha256_command=(/usr/bin/sha256sum)
fi

packages_folder=""
include_packages=0
download_checksums=0
release_url=""
allow_debug_engine=0
installer_given=""
arguments=()
while [ $# -gt 0 ]; do
    case "$1" in
        --packages|--release-url|--installer)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                printf 'make-applet-archive.sh: %s needs a value\n' "$1" >&2
                exit 2
            fi
            case "$1" in
                --packages) packages_folder="$2" ;;
                --release-url) release_url="$2" ;;
                *) installer_given="$2" ;;
            esac
            shift 2
            ;;
        --download-checksums) download_checksums=1; shift ;;
        --include-packages) include_packages=1; shift ;;
        --allow-debug-engine) allow_debug_engine=1; shift ;;
        -*)
            printf 'make-applet-archive.sh: unknown option %s\n' "$1" >&2
            exit 2
            ;;
        *) arguments+=("$1"); shift ;;
    esac
done
if [ ${#arguments[@]} -ne 2 ]; then
    printf 'Usage: %s [--packages <folder> | --download-checksums] [--include-packages] [--release-url <url>] [--allow-debug-engine] <applet>.app <output folder>\n' "$0" >&2
    exit 2
fi
if [ "$include_packages" -eq 1 ] && [ -z "$packages_folder" ]; then
    printf 'make-applet-archive.sh: --include-packages needs --packages <folder>\n' >&2
    exit 2
fi
if [ "$download_checksums" -eq 1 ] && [ -n "$packages_folder" ]; then
    printf 'make-applet-archive.sh: --download-checksums and --packages are alternatives\n' >&2
    exit 2
fi

bundle="$(CDPATH= cd -P -- "${arguments[0]}" 2>/dev/null && pwd)"
output="${arguments[1]}"
if [ -z "$bundle" ] || [ ! -f "$bundle/Contents/Info.plist" ]; then
    printf 'No applet bundle at %s\n' "${arguments[0]}" >&2
    exit 1
fi
script_folder="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
installer="${installer_given:-$script_folder/install.sh}"
if [ ! -f "$installer" ]; then
    printf 'No %s\n' "$installer" >&2
    exit 1
fi
applet_name="$(/usr/bin/basename -- "$bundle" .app)"
info_plist="$bundle/Contents/Info.plist"
framework="$bundle/Contents/Frameworks/Command.framework"
plister="$framework/Support/plister"
runtime_file="$framework/swift-runtime-info"
executable="$bundle/Contents/Linux/$applet_name"
if [ ! -x "$bundle/Contents/Linux/install-applet.sh" ]; then
    printf 'No Contents/Linux/install-applet.sh in %s: build it for Linux with AppletBuilder\n' "$bundle" >&2
    exit 1
fi
# An applet built by an older AppletBuilder has an install-applet.sh without --plan: the archive
# still installs, but install.sh then takes the older route (a second question for the applet's
# libraries after the copy, and no file manager plug-in)
plan_mode="$(/usr/bin/grep -c -e '--plan)' -- "$bundle/Contents/Linux/install-applet.sh")"
if [ "$plan_mode" = "0" ]; then
    printf 'Warning: %s/Contents/Linux/install-applet.sh is from an older AppletBuilder (it has no --plan), so install.sh will ask about the applet'"'"'s libraries separately and not offer the file manager plug-in. Rebuild the applet with a current AppletBuilder (appletbuilder build --force) to give it the current one.\n' "$bundle" >&2
fi
if [ ! -f "$runtime_file" ]; then
    printf 'No %s: the applet'"'"'s engine is older than this script; rebuild the applet with a current AppletBuilder, forcing the framework update (appletbuilder build --force: a build of the same engine version keeps the old framework)\n' "$runtime_file" >&2
    exit 1
fi
# An archive is for other people's machines: only a release engine (see --allow-debug-engine)
engine_configuration="$(/usr/bin/sed -n 's/^configuration=//p' "$runtime_file")"
if [ "$engine_configuration" != "release" ]; then
    if [ "$allow_debug_engine" -eq 1 ]; then
        printf 'Warning: the applet'"'"'s engine is a %s build (--allow-debug-engine): this archive is for testing on your own machines only\n' "${engine_configuration:-debug or older}" >&2
    elif [ -z "$engine_configuration" ]; then
        printf 'Cannot tell whether the applet'"'"'s engine is a release build: %s has no configuration line (made by an older build-linux.sh). Build the engine with ./build-linux.sh release and rebuild the applet with a current AppletBuilder (appletbuilder build --force), or pass --allow-debug-engine for an archive you only test yourself\n' "$runtime_file" >&2
        exit 1
    else
        printf 'The applet'"'"'s engine is a %s build: it has the integration-test surface built in and the build machine'"'"'s toolchain on its library path, so it is not for other people'"'"'s machines. Build the engine with ./build-linux.sh release and rebuild the applet (appletbuilder build --force), or pass --allow-debug-engine for an archive you only test yourself\n' "$engine_configuration" >&2
        exit 1
    fi
fi
# The Linux executable: the bundle's own name, else the only program in Contents/Linux
if [ ! -x "$executable" ] || [ -d "$executable" ]; then
    executable=""
    for candidate in "$bundle/Contents/Linux"/*; do
        if [ -f "$candidate" ] && [ -x "$candidate" ] && [ "${candidate##*/}" != "install-applet.sh" ]; then
            executable="$candidate"
        fi
    done
fi
if [ -z "$executable" ]; then
    printf 'No executable in %s\n' "$bundle/Contents/Linux" >&2
    exit 1
fi

# The architecture, from the executable's ELF header (e_machine, 2 bytes at offset 18)
machine="$(/usr/bin/od -An -t u2 -j 18 -N 2 -- "$executable" | /usr/bin/tr -d ' ')"
case "$machine" in
    183) architecture="aarch64"; deb_architecture="arm64" ;;
    62) architecture="x86_64"; deb_architecture="amd64" ;;
    *)
        printf 'Unknown ELF machine %s in %s\n' "${machine:-(none)}" "$executable" >&2
        exit 1
        ;;
esac
# The applet's plister runs only on its own architecture: an applet for the other one is read with
# the plister of the AppletBuilder this script is in (AppletBuilder.app/Contents/Resources/Linux), and
# so is every applet on macOS, where uname -m can be x86_64 too (an Intel Mac, or Rosetta)
host_machine="$(/usr/bin/uname -m)"
if [ "$host_system" = "Darwin" ] || [ "$host_machine" != "$architecture" ]; then
    plister="$script_folder/../../Frameworks/Command.framework/Support/plister"
fi
if [ ! -x "$plister" ]; then
    printf 'No plister at %s\n' "$plister" >&2
    exit 1
fi

bundle_identifier="$("$plister" get value "$info_plist" /CFBundleIdentifier 2>/dev/null)"
status=$?
if [ "$status" -ne 0 ] || [ -z "$bundle_identifier" ]; then
    printf 'Cannot read CFBundleIdentifier with %s (status %s): are the command-engine and Swift runtime packages installed here?\n' "$plister" "$status" >&2
    exit 1
fi
applet_version="$("$plister" get value "$info_plist" /CFBundleShortVersionString 2>/dev/null)"
if [ -z "$applet_version" ]; then
    applet_version="$("$plister" get value "$info_plist" /CFBundleVersion 2>/dev/null)"
fi
if [ -z "$applet_version" ]; then
    applet_version="1.0"
fi
case "$applet_version" in
    *[!0-9A-Za-z.+~-]*)
        printf 'The applet version %s has characters a file name should not have\n' "$applet_version" >&2
        exit 1
        ;;
esac
engine_version="$("$plister" get value "$framework/Info.plist" /CFBundleVersion 2>/dev/null)"
swift_version="$(/usr/bin/sed -n 's/^swift_version=//p' "$runtime_file")"
runtime_version="$(/usr/bin/sed -n 's/^runtime_version=//p' "$runtime_file")"
case "$engine_version" in
    ''|*[!0-9.]*)
        printf 'Cannot read the engine version (CFBundleVersion) from %s\n' "$framework/Info.plist" >&2
        exit 1
        ;;
esac
case "$swift_version$runtime_version" in
    *[!0-9.]*)
        printf 'Unexpected swift_version or runtime_version in %s\n' "$runtime_file" >&2
        exit 1
        ;;
esac
if [ -z "$swift_version" ] || [ -z "$runtime_version" ]; then
    printf 'No swift_version or runtime_version in %s\n' "$runtime_file" >&2
    exit 1
fi

# What the applet declares it needs from the system (CommandAppletLinuxDependencies), for install.sh to
# install with the packages before anything of the bundle runs: read by the applet's own
# install-applet.sh, whose --plan takes the same lines
dependencies=""
libraries=""
applet_script="$bundle/Contents/Linux/install-applet.sh"
reads_dependencies="$(/usr/bin/grep -c '^declared_dependencies()' -- "$applet_script")"
declared_type="$("$plister" get type "$info_plist" /CommandAppletLinuxDependencies 2>/dev/null)"
if [ "$reads_dependencies" != "0" ]; then
    dependencies="$(/bin/bash "$applet_script" --dependencies "$plister" "$info_plist")"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'The applet'"'"'s CommandAppletLinuxDependencies cannot be used (above): correct them in %s\n' "$info_plist" >&2
        exit 1
    fi
elif [ -n "$declared_type" ]; then
    printf '%s declares CommandAppletLinuxDependencies, which its install-applet.sh, from an older AppletBuilder, does not read: rebuild the applet with a current AppletBuilder\n' "$bundle" >&2
    exit 1
fi
# An applet built by an older AppletBuilder lists sonames alone, under CommandEngineLinuxRequires
index=0
while [ "$reads_dependencies" = "0" ]; do
    soname="$("$plister" get value "$info_plist" "/CommandEngineLinuxRequires/$index" 2>/dev/null)"
    status=$?
    if [ "$status" -ne 0 ] || [ -z "$soname" ]; then
        break
    fi
    case "$soname" in
        *[!0-9A-Za-z._+-]*)
            printf 'A library name in CommandEngineLinuxRequires has characters a library name should not have: %s\n' "$soname" >&2
            exit 1
            ;;
    esac
    libraries="${libraries:+$libraries }$soname"
    index=$((index + 1))
done

# Whether the applet has a file service, which a file manager shows only with its Command Engine
# plug-in: an NSServices item that sends files, by NSSendFileTypes or by NSSendTypes naming
# NSFilenamesPboardType or public.file-url (has_file_services in install-applet.sh, which install.sh
# cannot run before the packages are there)
applet_has_file_services() {
    local count
    count="$("$plister" get count "$info_plist" /NSServices 2>/dev/null)"
    local count_status=$?
    if [ "$count_status" -ne 0 ]; then
        return 1
    fi
    case "$count" in
        ""|*[!0-9]*) return 1 ;;
    esac
    local index=0
    while [ "$index" -lt "$count" ]; do
        local item="/NSServices/$index"
        local file_type="$("$plister" get value "$info_plist" "$item/NSSendFileTypes/0" 2>/dev/null)"
        if [ -n "$file_type" ]; then
            return 0
        fi
        local type_count="$("$plister" get count "$info_plist" "$item/NSSendTypes" 2>/dev/null)"
        case "$type_count" in
            ""|*[!0-9]*) type_count=0 ;;
        esac
        local type_index=0
        while [ "$type_index" -lt "$type_count" ]; do
            local send_type="$("$plister" get value "$info_plist" "$item/NSSendTypes/$type_index" 2>/dev/null)"
            case "$send_type" in
                NSFilenamesPboardType|public.file-url) return 0 ;;
            esac
            type_index=$((type_index + 1))
        done
        index=$((index + 1))
    done
    return 1
}
applet_has_file_services
status=$?
file_services="no"
if [ "$status" -eq 0 ]; then
    file_services="yes"
fi

if [ -z "$release_url" ]; then
    release_url="https://github.com/abra-code/OMC/releases/download/v$engine_version"
fi
case "$release_url" in
    https://*) ;;
    *)
        printf 'The release URL must be https: %s\n' "$release_url" >&2
        exit 2
        ;;
esac

# The package files install.sh will look for (the names OMC's packaging scripts give them)
package_files="command-engine_${engine_version}-1_${deb_architecture}.deb command-engine-swift-${runtime_version}_${swift_version}-1_${deb_architecture}.deb command-engine-${engine_version}-1.${architecture}.rpm command-engine-swift-${runtime_version}-${swift_version}-1.${architecture}.rpm"
# Also the file managers' plug-in packages, for every applet (the plug-in gives an applet's folder
# its "Launch <Name>" item, and shows the Services of one with file services). They are optional:
# an archive goes without one its release has not got, and install.sh then does not offer it
plugin_files=""
for plugin in nautilus dolphin thunar; do
    plugin_files="$plugin_files command-engine-files-${plugin}_${engine_version}-1_${deb_architecture}.deb command-engine-files-${plugin}-${engine_version}-1.${architecture}.rpm"
done
found_packages=""
if [ -n "$packages_folder" ]; then
    if [ ! -d "$packages_folder" ]; then
        printf 'No packages folder %s\n' "$packages_folder" >&2
        exit 1
    fi
    for file in $package_files; do
        if [ -f "$packages_folder/$file" ]; then
            found_packages="$found_packages $file"
        fi
    done
    if [ -z "$found_packages" ]; then
        printf 'None of these packages is in %s:\n  %s\n' "$packages_folder" "$package_files" >&2
        exit 1
    fi
    for file in $plugin_files; do
        if [ -f "$packages_folder/$file" ]; then
            found_packages="$found_packages $file"
        fi
    done
fi

# --download-checksums: each package's <file>.sha256 from the release address, one line
# "<SHA-256>  <file>", checked to name that file
downloaded_checksums=""
if [ "$download_checksums" -eq 1 ]; then
    downloader=""
    if [ -x /usr/bin/curl ]; then
        downloader="curl"
    elif [ -x /usr/bin/wget ]; then
        downloader="wget"
    else
        printf 'Neither curl nor wget is installed: --download-checksums needs one\n' >&2
        exit 1
    fi
    for file in $package_files $plugin_files; do
        if [ "$downloader" = "curl" ]; then
            line="$(/usr/bin/curl --fail --location --proto '=https' --tlsv1.2 --silent --show-error "$release_url/$file.sha256")"
            status=$?
        else
            line="$(/usr/bin/wget --quiet --https-only --output-document=- "$release_url/$file.sha256")"
            status=$?
        fi
        if [ "$status" -ne 0 ]; then
            case " $plugin_files " in
                *" $file "*)
                    printf 'Note: no %s (%s status %s): the archive goes without that file manager plug-in\n' "$release_url/$file.sha256" "$downloader" "$status" >&2
                    continue
                    ;;
            esac
            printf 'Cannot download %s (%s status %s): is %s the release of engine %s?\n' "$release_url/$file.sha256" "$downloader" "$status" "$release_url" "$engine_version" >&2
            exit 1
        fi
        sum="${line%%  *}"
        listed="${line#*  }"
        case "$line" in
            *"
"*)
                printf '%s has more than one line\n' "$release_url/$file.sha256" >&2
                exit 1
                ;;
        esac
        case "$sum" in
            *[!0-9a-f]*|"")
                printf '%s does not start with a SHA-256: %s\n' "$release_url/$file.sha256" "$line" >&2
                exit 1
                ;;
        esac
        if [ ${#sum} -ne 64 ] || [ "$listed" != "$file" ]; then
            printf '%s is not the SHA-256 of %s: %s\n' "$release_url/$file.sha256" "$file" "$line" >&2
            exit 1
        fi
        downloaded_checksums="$downloaded_checksums$sum  $file
"
    done
fi

/bin/mkdir -p -- "$output"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make %s\n' "$output" >&2
    exit 1
fi
output_given="$output"
output="$(CDPATH= cd -P -- "$output_given" && pwd)"
if [ -z "$output" ]; then
    printf 'Cannot enter %s\n' "$output_given" >&2
    exit 1
fi
work="$(/usr/bin/mktemp -d "$output/applet-archive.XXXXXX")"
status=$?
if [ "$status" -ne 0 ] || [ -z "$work" ]; then
    printf 'Cannot make a work folder in %s\n' "$output" >&2
    exit 1
fi
name="$applet_name-$applet_version-linux-$architecture"
folder="$work/$name"
/bin/mkdir -p "$folder"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make %s\n' "$folder" >&2
    exit 1
fi
/bin/cp -a -- "$bundle" "$folder/$applet_name.app"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot copy %s\n' "$bundle" >&2
    exit 1
fi
/bin/cp -- "$installer" "$folder/install.sh"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot copy %s\n' "$installer" >&2
    exit 1
fi
/bin/chmod 755 "$folder/install.sh"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot set the mode of %s\n' "$folder/install.sh" >&2
    exit 1
fi
{
    printf 'applet_name=%s\n' "$applet_name"
    printf 'applet_version=%s\n' "$applet_version"
    printf 'bundle_identifier=%s\n' "$bundle_identifier"
    printf 'engine_version=%s\n' "$engine_version"
    printf 'runtime_version=%s\n' "$runtime_version"
    printf 'swift_version=%s\n' "$swift_version"
    printf 'architecture=%s\n' "$architecture"
    printf 'release_url=%s\n' "$release_url"
    printf 'libraries=%s\n' "$libraries"
    if [ -n "$dependencies" ]; then
        printf '%s\n' "$dependencies" | /usr/bin/sed 's/^/dependency=/'
    fi
    printf 'file_services=%s\n' "$file_services"
} > "$folder/install-info"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot write %s\n' "$folder/install-info" >&2
    exit 1
fi
if [ -n "$downloaded_checksums" ]; then
    printf '%s' "$downloaded_checksums" > "$folder/packages.sha256"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'Cannot write %s\n' "$folder/packages.sha256" >&2
        exit 1
    fi
fi
if [ -n "$found_packages" ]; then
    : > "$folder/packages.sha256"
    for file in $found_packages; do
        sum="$("${sha256_command[@]}" -- "$packages_folder/$file" | /usr/bin/cut -d ' ' -f 1)"
        if [ ${#sum} -ne 64 ]; then
            printf 'Cannot compute the SHA-256 of %s\n' "$packages_folder/$file" >&2
            exit 1
        fi
        printf '%s  %s\n' "$sum" "$file" >> "$folder/packages.sha256"
        if [ "$include_packages" -eq 1 ]; then
            /bin/mkdir -p "$folder/packages"
            /bin/cp -- "$packages_folder/$file" "$folder/packages/$file"
            status=$?
            if [ "$status" -ne 0 ]; then
                printf 'Cannot copy %s\n' "$packages_folder/$file" >&2
                exit 1
            fi
        fi
    done
fi
{
    printf '%s %s for Linux (%s)\n\n' "$applet_name" "$applet_version" "$architecture"
    printf 'To install, open a terminal in this folder and run:\n\n    ./install.sh\n\n'
    printf 'It shows what it will install, asks once, and then installs, as needed: the packages\n'
    printf 'command-engine %s (the system libraries Command Engine applets need) and\n' "$engine_version"
    printf 'command-engine-swift-%s (the Swift runtime), the libraries the applet uses, and the\n' "$runtime_version"
    printf 'file manager plug-in that adds a Launch item to its folder'"'"'s menu (with apt on Debian\n'
    printf 'and Ubuntu, dnf on Fedora; sudo asks for your password). It copies %s.app into\n' "$applet_name"
    printf '~/Applications and adds it to the app list. ./install.sh --help lists its options.\n'
} > "$folder/README.txt"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot write %s\n' "$folder/README.txt" >&2
    exit 1
fi

archive="$output/$name.tar.gz"
# Owned by root in the archive: unpacked as root (then copied by install.sh with cp -a), the files
# do not belong to whatever user has the builder's uid on the target machine. macOS's tar would also
# store extended attributes and ._ files of Mac metadata, which Linux's tar warns about
if [ "$host_system" = "Darwin" ]; then
    COPYFILE_DISABLE=1 /usr/bin/tar --owner=0 --group=0 --numeric-owner --no-xattrs --no-mac-metadata -C "$work" -czf "$archive" "$name"
else
    /usr/bin/tar --owner=0 --group=0 --numeric-owner -C "$work" -czf "$archive" "$name"
fi
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot write %s (tar status %s); the folder is in %s\n' "$archive" "$status" "$work" >&2
    exit 1
fi
/bin/rm -rf -- "$work"
printf 'The archive: %s\n' "$archive"
exit 0
