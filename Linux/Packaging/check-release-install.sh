#!/bin/bash
# Linux/Packaging/check-release-install.sh - checks that the Linux files of a release install on a
# clean system: unpacks the AppletBuilder archive, runs its install.sh with the release's packages
# (which installs them, and through them the system libraries they depend on, with apt or dnf), and
# then requires every program and library in the installed AppletBuilder.app to find all the
# libraries it needs. That proves the packages' dependency lists, which a build machine with every
# development package installed cannot. It also runs what make-appletbuilder.sh adds to AppletBuilder
# (actionui-verify on one of its windows, and Help's Markdown conversion with mistune), and the
# helpers must be there. Every program in AppletBuilder.app outside its Python must look for the
# Swift runtime in the runtime package's folder alone, and carry no debug information
# (Linux/elf-runpath.py). It also installs each file manager plug-in package that is there
# (command-engine-files-*: the .deb ones with apt on Debian and Ubuntu, the .rpm ones with dnf on
# Fedora, where the release must have them), with the same library check on its plug-in, and
# removes them again.
#
# Meant for a fresh container or box of each system the release supports (Debian 13, Ubuntu 26.04,
# Fedora 45), as root; it changes the system it runs on: run it nowhere else.
#
# Usage: check-release-install.sh <release folder>
#   The release folder holds AppletBuilder-<version>-linux-<arch>.tar.gz and the packages, as
#   make-linux-release.sh writes it.
# Needs tar, gzip, coreutils, findutils and ldd (libc-bin, glibc-common); apt or dnf.
# Exit status: 0 installed and every library found, 1 a step failed, 2 bad arguments.

umask 022

release="$1"
if [ -z "$release" ] || [ $# -ne 1 ]; then
    printf 'Usage: %s <release folder>\n' "$0" >&2
    exit 2
fi
if [ ! -d "$release" ]; then
    printf 'No such folder: %s\n' "$release" >&2
    exit 2
fi
user_id="$(/usr/bin/id -u)"
if [ "$user_id" != "0" ]; then
    printf 'check-release-install.sh installs packages: run it as root, in a container or box made for it.\n' >&2
    exit 1
fi

fail() {
    printf 'Error: %s\n' "$1" >&2
    exit 1
}

script_folder="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
runpath_tool="$script_folder/../elf-runpath.py"
if [ ! -f "$runpath_tool" ]; then
    fail "no Linux/elf-runpath.py beside Linux/Packaging ($script_folder)"
fi

archive=""
for candidate in "$release"/AppletBuilder-*-linux-*.tar.gz; do
    if [ -f "$candidate" ]; then
        if [ -n "$archive" ]; then
            fail "more than one AppletBuilder archive in $release"
        fi
        archive="$candidate"
    fi
done
if [ -z "$archive" ]; then
    fail "no AppletBuilder-<version>-linux-<arch>.tar.gz in $release"
fi

work="$(/usr/bin/mktemp -d)"
if [ -z "$work" ] || [ ! -d "$work" ]; then
    fail "cannot make a temporary folder"
fi

# is_elf <file>: status 0 when the file starts with the ELF magic number
is_elf() {
    local magic
    magic="$(/usr/bin/head -c 4 "$1" 2>/dev/null | /usr/bin/od -A n -t x1 | /usr/bin/tr -d ' \n')"
    [ "$magic" = "7f454c46" ]
}

# check_libraries <folder>: every ELF file under it finds every library it needs (ldd says "not
# found" for one it does not); prints each that does not. Status 0 all found, 1 one is missing.
check_libraries() {
    local folder="$1"
    local listing="$work/elf-files"
    /usr/bin/find -L "$folder" -type f > "$listing"
    local status=$?
    if [ "$status" -ne 0 ]; then
        printf 'Error: cannot list %s\n' "$folder" >&2
        return 1
    fi
    local file
    local checked=0
    local missing=0
    local report
    while IFS= read -r file <&3; do
        if ! is_elf "$file"; then
            continue
        fi
        checked=$((checked + 1))
        report="$(/usr/bin/ldd "$file" 2>&1 < /dev/null)"
        case "$report" in
            *"not found"*)
                missing=$((missing + 1))
                printf 'Missing libraries: %s\n' "$file" >&2
                printf '%s\n' "$report" | /usr/bin/grep 'not found' >&2
                ;;
        esac
    done 3< "$listing"
    printf '  %s programs and libraries checked in %s\n' "$checked" "$folder"
    if [ "$checked" -eq 0 ]; then
        printf 'Error: no programs found in %s\n' "$folder" >&2
        return 1
    fi
    if [ "$missing" -ne 0 ]; then
        return 1
    fi
    return 0
}

printf '==> Unpacking %s\n' "$archive"
/usr/bin/tar -x -z -f "$archive" -C "$work"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot unpack $archive (tar status $status)"
fi
unpacked=""
for candidate in "$work"/*/install.sh; do
    if [ -f "$candidate" ]; then
        unpacked="$(/usr/bin/dirname "$candidate")"
    fi
done
if [ -z "$unpacked" ]; then
    fail "the archive has no folder with install.sh"
fi

printf '==> Installing (install.sh --yes --packages %s --no-register)\n' "$release"
applications="$work/Applications"
/bin/bash "$unpacked/install.sh" --yes --packages "$release" --to "$applications" --no-register
status=$?
if [ "$status" -ne 0 ]; then
    fail "install.sh failed (status $status)"
fi
if [ ! -d "$applications/AppletBuilder.app/Contents" ]; then
    fail "install.sh made no $applications/AppletBuilder.app"
fi

printf '==> Checking the libraries of the installed AppletBuilder.app\n'
check_libraries "$applications/AppletBuilder.app"
status=$?
if [ "$status" -ne 0 ]; then
    fail "the installed AppletBuilder.app has programs whose libraries are not installed"
fi
app="$applications/AppletBuilder.app"

# Every engine program and helper in the bundle looks for the Swift runtime in the runtime package's
# folder and nowhere else, as build-linux.sh links a release build. This system has no other Swift,
# so the library check above cannot see a stray folder such as /usr/lib/swift/linux searched first;
# on a user's system with another Swift installed it would load that Swift's libraries. The
# embedded Python (Contents/Library/Python) has its own search paths and is left out. Read with the
# bundle's Python: this system need not have one.
printf '==> Checking the library search paths of the installed AppletBuilder.app\n'
runtime_version="$(/usr/bin/sed -n 's/^runtime_version=//p' "$app/Contents/Frameworks/Command.framework/swift-runtime-info")"
if [ -z "$runtime_version" ]; then
    fail "no runtime_version in $app/Contents/Frameworks/Command.framework/swift-runtime-info"
fi
runtime_folder="/usr/lib/command-engine/swift-$runtime_version"
if [ ! -f "$runtime_folder/libswiftCore.so" ]; then
    fail "the runtime package installed no $runtime_folder/libswiftCore.so"
fi
# The licenses of what the packages and the engine carry
for license in "$runtime_folder/LICENSE-Swift.txt" "$app/Contents/Frameworks/Command.framework/Licenses/LICENSE-ActionUI.txt" "$app/Contents/Frameworks/Command.framework/Licenses/LICENSE-MaterialSymbols.txt"; do
    if [ ! -s "$license" ]; then
        fail "no license at $license"
    fi
done
listing="$work/bundle-files"
/usr/bin/find "$app" -path "$app/Contents/Library/Python" -prune -o -type f -print > "$listing"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot list $app"
fi
programs=()
while IFS= read -r file <&3; do
    if is_elf "$file"; then
        programs+=("$file")
    fi
done 3< "$listing"
if [ ${#programs[@]} -eq 0 ]; then
    fail "no programs found in $app"
fi
"$app/Contents/Library/Python/bin/python3" -I -B "$runpath_tool" check --no-debug-info "$runtime_folder" "${programs[@]}"
status=$?
if [ "$status" -ne 0 ]; then
    fail "programs in the installed AppletBuilder.app look for the Swift runtime somewhere other than $runtime_folder alone, or still carry debug information"
fi
printf '  %s programs search %s alone and carry no debug information\n' "${#programs[@]}" "$runtime_folder"

# The parts of AppletBuilder git does not track, which make-appletbuilder.sh adds: run as AppletBuilder
# runs them, with the installed runtime package (no Swift elsewhere on this system)
printf '==> Checking AppletBuilder'"'"'s helpers and Help\n'
for helper in ActionUIViewer actionui-verify; do
    if [ ! -f "$app/Contents/Helpers/$helper" ] || [ ! -x "$app/Contents/Helpers/$helper" ]; then
        fail "the installed AppletBuilder.app has no Contents/Helpers/$helper"
    fi
done
verified="$("$app/Contents/Helpers/actionui-verify" --schemas "$app/Contents/Library/actionui_verifier/schemas" "$app/Contents/Resources/Base.lproj/NewApplet.json" 2>&1)"
status=$?
if [ "$status" -ne 0 ]; then
    fail "actionui-verify cannot validate AppletBuilder's NewApplet.json (status $status): $verified"
fi
converted="$("$app/Contents/Library/Python/bin/python3" -I -B "$app/Contents/Resources/Scripts/md2html.py" --dir "$app/Contents/Resources/Documentation" "$work/help" 2>&1)"
status=$?
if [ "$status" -ne 0 ] || [ ! -f "$work/help/omc_command_reference.html" ]; then
    fail "AppletBuilder's Help cannot convert its documentation (md2html.py status $status): $converted"
fi

# The file manager plug-ins: the .deb packages with apt (Debian, Ubuntu), the .rpm ones with dnf
# (Fedora). Each is installed (bringing its file manager's libraries), its plug-in must find every
# library, and it is removed again.
plugin_files=()
if [ -x /usr/bin/apt-get ]; then
    for package_file in "$release"/command-engine-files-*.deb; do
        if [ -f "$package_file" ]; then
            plugin_files+=("$package_file")
        fi
    done
elif [ -x /usr/bin/dnf ]; then
    for package_file in "$release"/command-engine-files-*.rpm; do
        if [ -f "$package_file" ]; then
            plugin_files+=("$package_file")
        fi
    done
    if [ "${#plugin_files[@]}" -eq 0 ]; then
        fail "no command-engine-files-*.rpm in $release: the release has no file manager plug-ins for Fedora"
    fi
fi
for package_file in "${plugin_files[@]}"; do
    name="$(/usr/bin/basename "$package_file" | /usr/bin/sed -e 's/-[0-9][^-]*-[^-]*\.rpm$//' -e 's/_.*$//')"
    printf '==> Installing %s\n' "$name"
    files="$work/$name.files"
    if [ -x /usr/bin/apt-get ]; then
        DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get -q -y -o Dpkg::Use-Pty=0 install --no-install-recommends "$package_file"
        status=$?
        if [ "$status" -ne 0 ]; then
            fail "apt-get could not install $package_file (status $status)"
        fi
        /usr/bin/dpkg -L "$name" > "$files"
        status=$?
        if [ "$status" -ne 0 ]; then
            fail "dpkg -L $name failed (status $status)"
        fi
    else
        /usr/bin/dnf -y -q --setopt=install_weak_deps=False install "$package_file"
        status=$?
        if [ "$status" -ne 0 ]; then
            fail "dnf could not install $package_file (status $status)"
        fi
        /usr/bin/rpm -ql "$name" > "$files"
        status=$?
        if [ "$status" -ne 0 ]; then
            fail "rpm -ql $name failed (status $status)"
        fi
    fi
    plugin_folder="$work/$name.plugins"
    /bin/mkdir -p "$plugin_folder" || fail "cannot create $plugin_folder"
    plugin_count=0
    while IFS= read -r file <&3; do
        case "$file" in
            *.so)
                if [ -f "$file" ]; then
                    /bin/ln -s "$file" "$plugin_folder/" || fail "cannot link $file"
                    plugin_count=$((plugin_count + 1))
                fi
                ;;
        esac
    done 3< "$files"
    if [ "$plugin_count" -eq 0 ]; then
        fail "$name installed no plug-in (.so)"
    fi
    check_libraries "$plugin_folder"
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "$name's plug-in needs libraries the package does not bring"
    fi
    if [ -x /usr/bin/apt-get ]; then
        DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get -q -y -o Dpkg::Use-Pty=0 remove "$name"
        status=$?
        if [ "$status" -ne 0 ]; then
            fail "apt-get could not remove $name (status $status)"
        fi
    else
        /usr/bin/dnf -y -q remove "$name"
        status=$?
        if [ "$status" -ne 0 ]; then
            fail "dnf could not remove $name (status $status)"
        fi
    fi
done

/bin/rm -rf "$work"
printf '==> The release installs and every library is found.\n'
exit 0
