#!/bin/bash
# install.sh - installs a Command Engine applet from its download archive, on a Linux machine that may
# not have the system packages Command Engine applets need yet. make-applet-archive.sh puts it beside
# the applet; the user runs ./install.sh in a terminal in the unpacked folder.
#
# It first works out what this machine needs and shows it on one screen, each package marked required
# or optional with what it is for, and asks once (unless --yes). Then:
#   1. Installs the packages in one root command (sudo in a terminal, pkexec without one, or directly
#      as root), with apt (Debian, Ubuntu; refreshing its package lists first) or dnf (Fedora), which
#      bring the system libraries they depend on:
#      - required: the command-engine package (the system libraries Command Engine applets need) of at
#        least the applet's engine version, and the Swift runtime package its programs load
#        (command-engine-swift-<runtime version>, e.g. command-engine-swift-6.4) of at least the Swift
#        release they were built with, when missing or older;
#      - required or optional, as the applet declares: the distribution packages of the libraries and
#        programs it uses (dependency lines in install-info: a web view's WebKitGTK, ...) that are
#        missing, as the applet's install-applet.sh --plan names them; --no-optional leaves the
#        optional ones out, and one that only other desktops need is not offered;
#      - optional: the Command Engine plug-in of this desktop's file manager
#        (command-engine-files-nautilus, -dolphin or -thunar), which gives the applet's folder a
#        "Launch <Name>" item and shows the applet's file services, unless --no-plugin or
#        --no-register.
#      When the install with the optional packages fails, it is tried once more without them.
#      The package files come from --packages <folder>, else from packages/ beside this script, else
#      they are downloaded (curl or wget) from the release address in install-info. When
#      packages.sha256 is there, a file whose checksum does not match is refused, and a plug-in it does
#      not list is not offered (the release the archive was made from had none).
#   2. Copies <Name>.app into ~/Applications (or --to <folder>), replacing an older copy there.
#   3. Runs the applet's own Contents/Linux/install-applet.sh --register (the app list, the file
#      managers' Services) unless --no-register.
#   4. When it installed the plug-in and that file manager is running (GNOME Files, Thunar), quits
#      it, so that the next window it opens loads the plug-in; the screen says so beforehand.
#
# Usage: install.sh [--yes] [--packages <folder>] [--to <folder>] [--no-register] [--no-plugin]
#                   [--no-optional]
# Exit status: 0 installed, 1 a step failed or was declined, 2 bad arguments or an incomplete archive.

assume_yes=0
packages_given=""
destination=""
register=1
want_plugin=1
want_optional=1
usage() {
    printf 'Usage: %s [--yes] [--packages <folder>] [--to <folder>] [--no-register] [--no-plugin] [--no-optional]\n' "$0"
}
while [ $# -gt 0 ]; do
    case "$1" in
        --yes) assume_yes=1; shift ;;
        --no-register) register=0; shift ;;
        --no-plugin) want_plugin=0; shift ;;
        --no-optional) want_optional=0; shift ;;
        --packages|--to)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                printf 'install.sh: %s needs a folder\n' "$1" >&2
                exit 2
            fi
            if [ "$1" = "--packages" ]; then
                packages_given="$2"
            else
                destination="$2"
            fi
            shift 2
            ;;
        -h|--help)
            usage
            printf '  --yes          install without asking\n'
            printf '  --packages     take the packages from this folder, not the download\n'
            printf '  --to           install the applet into this folder (default ~/Applications)\n'
            printf '  --no-register  do not add the applet to the app list and the Services menu\n'
            printf '  --no-plugin    do not install the file manager plug-in (Launch item, Services)\n'
            printf '  --no-optional  do not install the packages the applet works without\n'
            exit 0
            ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
done

here="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
info="$here/install-info"
read_info() { # <key>
    /usr/bin/sed -n "s/^$1=//p" "$info" 2>/dev/null | /usr/bin/head -n 1
}
applet_name="$(read_info applet_name)"
applet_version="$(read_info applet_version)"
engine_version="$(read_info engine_version)"
runtime_version="$(read_info runtime_version)"
swift_version="$(read_info swift_version)"
architecture="$(read_info architecture)"
release_url="$(read_info release_url)"
libraries="$(read_info libraries)"
file_services="$(read_info file_services)"
if [ -z "$applet_name" ] || [ -z "$engine_version" ] || [ -z "$runtime_version" ] || [ -z "$swift_version" ] || [ -z "$architecture" ]; then
    printf 'install.sh: no complete install-info beside this script (%s): unpack the whole archive\n' "$info" >&2
    exit 2
fi
# What the file manager plug-in gives this applet, for the screen and the notes: the "Launch <Name>"
# item on its folder, and its Services when it has file services
plugin_purpose="the Launch $applet_name item"
if [ "$file_services" = "yes" ]; then
    plugin_purpose="the Launch $applet_name item and $applet_name's Services"
fi
# What the applet declares it needs, a line each (install-applet.sh --dependencies)
dependency_list=()
while IFS= read -r line; do
    if [ -n "$line" ]; then
        dependency_list+=("$line")
    fi
done <<< "$(/usr/bin/sed -n 's/^dependency=//p' "$info" 2>/dev/null)"
# An archive made before install-info listed the applet's libraries: they are installed after the
# copy, by the applet's install-applet.sh --install-packages, as before. (libraries= is empty for an
# applet with dependency lines; one built by an older AppletBuilder has sonames there.)
libraries_listed="$(/usr/bin/sed -n '/^libraries=/p' "$info" 2>/dev/null)"
source_bundle="$here/$applet_name.app"
if [ ! -x "$source_bundle/Contents/Linux/install-applet.sh" ]; then
    printf 'install.sh: no %s.app with its install-applet.sh beside this script\n' "$applet_name" >&2
    exit 2
fi
machine="$(/usr/bin/uname -m)"
if [ "$machine" != "$architecture" ]; then
    printf '%s is built for %s; this machine is %s. Download the %s archive instead.\n' "$applet_name" "$architecture" "$machine" "$machine" >&2
    exit 1
fi

# Whether version <have> is at least <need> (plain dotted numbers)
version_at_least() { # <have> <need>
    local lowest="$(printf '%s\n%s\n' "$1" "$2" | /usr/bin/sort -V | /usr/bin/head -n 1)"
    [ "$lowest" = "$2" ]
}

# Run as root by /bin/sh -c with the install command as its arguments: refreshes apt's package lists,
# then runs the install command whether or not the refresh worked (install-applet.sh has the same)
apt_refresh_then_run='/usr/bin/apt-get update || printf "%s\n" "Could not refresh the package lists (apt-get update): installing with the ones this machine has." >&2; exec "$@"'

# The family of this distribution: "debian" (Debian, Ubuntu and their derivatives), "fedora", or nothing
family=""
if [ -f /etc/os-release ]; then
    ids="$(/usr/bin/sed -n 's/^ID=//p; s/^ID_LIKE=//p' /etc/os-release | /usr/bin/tr -d '"' | /usr/bin/tr '\n' ' ')"
    case " $ids " in
        *" debian "*|*" ubuntu "*) family="debian" ;;
        *" fedora "*) family="fedora" ;;
    esac
fi

# The installed upstream version of <package>, or nothing
installed_version() { # <package>
    local version=""
    if [ "$family" = "debian" ]; then
        local state="$(/usr/bin/dpkg-query -W -f='${db:Status-Abbrev} ${Version}' "$1" 2>/dev/null)"
        # Installed: "ii", or "hi" when held
        case "$state" in
            ?i*) version="${state##* }" ;;
        esac
    elif [ "$family" = "fedora" ]; then
        version="$(/usr/bin/rpm -q --qf '%{VERSION}' "$1" 2>/dev/null)"
        local rpm_status=$?
        if [ "$rpm_status" -ne 0 ]; then
            version=""
        fi
    fi
    # Debian's revision (-1) is not part of the upstream version
    printf '%s' "${version%-*}"
}

case "$architecture" in
    aarch64) deb_architecture="arm64" ;;
    x86_64) deb_architecture="amd64" ;;
    *) deb_architecture="$architecture" ;;
esac
# The file name OMC's packaging scripts give <package> of <version>
package_file() { # <package> <version>
    if [ "$family" = "debian" ]; then
        printf '%s_%s-1_%s.deb' "$1" "$2" "$deb_architecture"
    else
        printf '%s-%s-1.%s.rpm' "$1" "$2" "$architecture"
    fi
}
if [ "$family" != "debian" ] && [ "$family" != "fedora" ]; then
    printf 'This installer knows Debian, Ubuntu and Fedora; this distribution is none of them.\n'
    printf 'Install the packages command-engine %s and command-engine-swift-%s with your package manager, then run\n' "$engine_version" "$runtime_version"
    printf '%s.app/Contents/Linux/install-applet.sh --check\n' "$applet_name"
    exit 1
fi
if [ "$family" = "debian" ]; then
    # Pattern-Only: apt-get otherwise takes a name it does not know that has a "." in it as a regular
    # expression, and installs every package that matches
    manager=(/usr/bin/apt-get install -y -o APT::Cmd::Pattern-Only=true)
else
    manager=(/usr/bin/dnf install -y)
fi
if [ ! -x "${manager[0]}" ]; then
    printf 'No %s here\n' "${manager[0]}" >&2
    exit 1
fi

# ---- What this machine needs -----------------------------------------------------------------

# The screen's lines: "<what>|<required, optional or empty>|<what it is for>"
screen_lines=()
already=""          # what is installed already, for the screen
notes=()            # what will not be done, for the screen
needed_files=()     # required package files
library_packages=() # required distribution packages, by name
optional_packages=() # optional ones, the applet works without

engine_package="command-engine"
runtime_package="command-engine-swift-$runtime_version"
have_engine="$(installed_version "$engine_package")"
engine_current=0
if [ -n "$have_engine" ]; then
    version_at_least "$have_engine" "$engine_version"
    if [ $? -eq 0 ]; then
        engine_current=1
    fi
fi
if [ "$engine_current" -eq 1 ]; then
    already="$engine_package $have_engine"
else
    needed_files+=("$(package_file "$engine_package" "$engine_version")")
    purpose="the system libraries Command Engine applets run on"
    if [ -n "$have_engine" ]; then
        purpose="$purpose (replaces $have_engine)"
    fi
    screen_lines+=("$engine_package $engine_version|required|$purpose")
fi
have_runtime="$(installed_version "$runtime_package")"
runtime_current=0
if [ -n "$have_runtime" ]; then
    version_at_least "$have_runtime" "$swift_version"
    if [ $? -eq 0 ]; then
        runtime_current=1
    fi
fi
if [ "$runtime_current" -eq 1 ]; then
    already="${already:+$already, }$runtime_package $have_runtime"
else
    needed_files+=("$(package_file "$runtime_package" "$swift_version")")
    purpose="the Swift runtime $applet_name's programs load"
    if [ -n "$have_runtime" ]; then
        purpose="$purpose (replaces $have_runtime)"
    fi
    screen_lines+=("$runtime_package $swift_version|required|$purpose")
fi

# The applet's libraries and this desktop's file manager plug-in, as the applet's own script sees
# them (it runs nothing of the bundle's, so it works before the packages are installed)
library_list=()
read -r -a library_list <<< "$libraries"
plan="$(/bin/bash "$source_bundle/Contents/Linux/install-applet.sh" --plan "${library_list[@]}" "${dependency_list[@]}" 2>/dev/null)"
status=$?
if [ "$status" -ne 0 ]; then
    # An applet built by an older AppletBuilder has an install-applet.sh without --plan (this
    # install.sh comes from the AppletBuilder that made the archive): the older route, as for an
    # archive without libraries=, with no plug-in offered
    plan=""
    libraries_listed=""
    notes+=("$applet_name.app was built by an older AppletBuilder: the libraries it uses are checked after the copy, and the file manager plug-in is not offered.")
fi
unknown_libraries=""
plugin_state=""
plugin_package=""
plugin_manager=""
while IFS= read -r line; do
    case "$line" in
        dependency\|*)
            IFS='|' read -r kind first package need purpose <<< "$line"
            purpose="${purpose:-$first, which $applet_name uses}"
            # The required ones come first: a package already listed as one is not optional too
            case " ${library_packages[*]} " in
                *" $package "*) continue ;;
            esac
            if [ "$need" = "optional" ] && [ "$want_optional" -eq 0 ]; then
                if [ "$package" != "-" ]; then
                    notes+=("Left out (--no-optional): $package: $purpose.")
                fi
                continue
            fi
            if [ "$package" = "-" ]; then
                if [ "$need" = "optional" ]; then
                    notes+=("$applet_name names no package for this system for the optional $first: $purpose.")
                else
                    unknown_libraries="$unknown_libraries $first"
                fi
                continue
            fi
            if [ "$need" = "optional" ]; then
                case " ${optional_packages[*]} " in
                    *" $package "*) continue ;;
                esac
                optional_packages+=("$package")
                screen_lines+=("$package|optional|$purpose (leave out: --no-optional)")
            else
                library_packages+=("$package")
                screen_lines+=("$package|required|$purpose")
            fi
            continue
            ;;
        desktop\|*)
            # Whether it is needed is not known here. These come after all the others
            IFS='|' read -r kind first package need purpose desktops <<< "$line"
            if [ "$need" = "optional" ] && [ "$want_optional" -eq 0 ]; then
                continue
            fi
            case " ${library_packages[*]} ${optional_packages[*]} " in
                *" $package "*) continue ;;
            esac
            if [ "$package" = "-" ]; then
                package="$first"
            fi
            notes+=("No desktop session here (no XDG_CURRENT_DESKTOP), so $package (${purpose:-which $applet_name uses}), needed only on ${desktops// /, }, is not installed: run ./install.sh in a terminal on the desktop for it.")
            continue
            ;;
    esac
    IFS=' ' read -r kind first second rest <<< "$line"
    case "$kind" in
        library)
            if [ "$second" = "-" ]; then
                unknown_libraries="$unknown_libraries $first"
                continue
            fi
            case " ${library_packages[*]} " in
                *" $second "*) continue ;;
            esac
            library_packages+=("$second")
            screen_lines+=("$second|required|$first, which $applet_name uses")
            ;;
        plugin)
            plugin_state="$first"
            plugin_package="$second"
            plugin_manager="$rest"
            ;;
    esac
done <<< "$plan"
if [ -n "$unknown_libraries" ]; then
    notes+=("No package is known here for these, which $applet_name uses:${unknown_libraries}. Install them with the system's package manager.")
fi

# The plug-in: for an applet that is registered (on the app list): every applet gets its Launch item,
# and one with file services its Services
plugin_file=""
plugin_failed=""
optional_failed=""
if [ "$register" -eq 1 ]; then
    case "$plugin_state" in
        installed) already="${already:+$already, }$plugin_package" ;;
        missing)
            if [ "$want_plugin" -eq 1 ]; then
                plugin_file="$(package_file "$plugin_package" "$engine_version")"
            else
                notes+=("Left out (--no-plugin): $plugin_package, which gives $plugin_manager $plugin_purpose.")
            fi
            ;;
        none)
            if [ -z "$XDG_CURRENT_DESKTOP" ]; then
                notes+=("No desktop session here (no XDG_CURRENT_DESKTOP), so no file manager plug-in is installed: run ./install.sh in a terminal on the desktop for $plugin_purpose.")
            else
                notes+=("$plugin_manager has no file manager Command Engine has a plug-in for: no menu has $plugin_purpose.")
            fi
            ;;
    esac
fi

# Where the package files come from: --packages, packages/ beside this script, or a download
package_folder=""
download=0
checksums="$here/packages.sha256"
# Whether packages.sha256 lists <file>
checksum_listed() { # <file>
    local listed="$(/usr/bin/awk -v name="$1" '$2 == name { print $2 }' "$checksums" 2>/dev/null)"
    [ -n "$listed" ]
}
if [ ${#needed_files[@]} -gt 0 ] || [ -n "$plugin_file" ]; then
    if [ -n "$packages_given" ]; then
        package_folder="$(CDPATH= cd -P -- "$packages_given" 2>/dev/null && pwd)"
        if [ -z "$package_folder" ]; then
            printf 'No packages folder %s\n' "$packages_given" >&2
            exit 2
        fi
        for file in "${needed_files[@]}"; do
            if [ ! -f "$package_folder/$file" ]; then
                printf 'No %s in %s\n' "$file" "$package_folder" >&2
                exit 1
            fi
        done
    elif [ -d "$here/packages" ]; then
        # An archive made with only one format's packages (the .deb files, say) has not got this
        # machine's: then they are downloaded, checked against packages.sha256 all the same
        package_folder="$here/packages"
        for file in "${needed_files[@]}"; do
            if [ ! -f "$package_folder/$file" ]; then
                package_folder=""
                break
            fi
        done
    fi
    if [ -z "$package_folder" ]; then
        download=1
    fi
fi
if [ -n "$plugin_file" ]; then
    plugin_missing_from=""
    if [ "$download" -eq 0 ]; then
        if [ ! -f "$package_folder/$plugin_file" ]; then
            plugin_missing_from="$package_folder has no $plugin_file"
        fi
    elif [ -f "$checksums" ]; then
        checksum_listed "$plugin_file"
        if [ $? -ne 0 ]; then
            plugin_missing_from="The release this archive was made from had no $plugin_package for this system"
        fi
    fi
    # Downloaded on its own (nothing required is): a plug-in that cannot be downloaded is left out,
    # where a required package stops the install below
    if [ -z "$plugin_missing_from" ] && [ "$download" -eq 1 ] && [ ${#needed_files[@]} -eq 0 ]; then
        case "$release_url" in
            https://*) ;;
            *) plugin_missing_from="No https release address in install-info to download $plugin_file from" ;;
        esac
        if [ ! -x /usr/bin/curl ] && [ ! -x /usr/bin/wget ]; then
            plugin_missing_from="Neither curl nor wget is installed to download $plugin_file"
        fi
    fi
    if [ -n "$plugin_missing_from" ]; then
        notes+=("$plugin_missing_from: $plugin_manager gets $plugin_purpose once it is installed.")
        plugin_file=""
    else
        screen_lines+=("$plugin_package|optional|gives $plugin_manager $plugin_purpose (leave out: --no-plugin)")
    fi
fi
if [ ${#needed_files[@]} -eq 0 ] && [ -z "$plugin_file" ]; then
    download=0
fi
downloader=""
if [ "$download" -eq 1 ]; then
    case "$release_url" in
        https://*) ;;
        *)
            printf 'No packages beside this script and no https release address in install-info: get %s and run with --packages <folder>\n' "${needed_files[*]} $plugin_file" >&2
            exit 1
            ;;
    esac
    if [ -x /usr/bin/curl ]; then
        downloader="curl"
    elif [ -x /usr/bin/wget ]; then
        downloader="wget"
    else
        printf 'Neither curl nor wget is installed. Download these into a folder and run with --packages <folder>:\n' >&2
        for file in "${needed_files[@]}" $plugin_file; do
            printf '  %s/%s\n' "$release_url" "$file" >&2
        done
        exit 1
    fi
fi

# Who runs the package manager as root
root_needed=0
if [ ${#needed_files[@]} -gt 0 ] || [ -n "$plugin_file" ] || [ ${#library_packages[@]} -gt 0 ] || [ ${#optional_packages[@]} -gt 0 ]; then
    root_needed=1
fi
uid="$(/usr/bin/id -u)"
runner=()
root_how=""
root_missing=0
if [ "$root_needed" -eq 1 ]; then
    if [ "$uid" = "0" ]; then
        root_how="as root"
    elif [ -t 0 ] && [ -x /usr/bin/sudo ]; then
        runner=(/usr/bin/sudo)
        root_how="as root: sudo asks for your password"
    elif [ -x /usr/bin/pkexec ]; then
        runner=(/usr/bin/pkexec)
        root_how="as root: pkexec asks for your password"
    else
        root_missing=1
        root_how="as root"
    fi
fi

# The applet's folder
if [ -z "$destination" ]; then
    destination="$HOME/Applications"
fi
destination_shown="$destination"
existing_folder="$(CDPATH= cd -P -- "$destination" 2>/dev/null && pwd)"
if [ -n "$existing_folder" ]; then
    destination_shown="$existing_folder"
fi
copy_text="copied into $destination_shown"
if [ "$destination_shown/$applet_name.app" = "$source_bundle" ]; then
    copy_text="already in $destination_shown"
elif [ -e "$destination_shown/$applet_name.app" ] || [ -L "$destination_shown/$applet_name.app" ]; then
    copy_text="$copy_text, replacing the copy there"
fi
screen_lines+=("$applet_name.app||$copy_text")
if [ "$register" -eq 1 ]; then
    if [ "$file_services" = "yes" ]; then
        screen_lines+=("App list||adds $applet_name to the app list, and lists its Services for the file manager")
    else
        screen_lines+=("App list||adds $applet_name to the app list")
    fi
fi

# A file manager loads its plug-ins when it starts: one running now is quit after the install, when
# it has a command for that (GNOME Files and Thunar: -q), so the next window it opens has the plug-in
quit_program=""
if [ -n "$plugin_file" ]; then
    case "$plugin_package" in
        command-engine-files-nautilus) quit_program="nautilus" ;;
        command-engine-files-thunar) quit_program="thunar" ;;
    esac
fi
if [ -n "$quit_program" ] && [ -x "/usr/bin/$quit_program" ] && [ -x /usr/bin/pgrep ]; then
    running="$(/usr/bin/pgrep -u "$uid" -x "$quit_program" 2>/dev/null)"
    if [ -n "$running" ]; then
        screen_lines+=("$plugin_manager||quits after the install, to load the plug-in: its open windows close")
    else
        quit_program=""
    fi
else
    quit_program=""
fi

# ---- The screen, and the one question ----------------------------------------------------------

printf '\n%s%s for Linux (%s)\n\n' "$applet_name" "${applet_version:+ $applet_version}" "$architecture"
printf 'This installs:\n'
for line in "${screen_lines[@]}"; do
    what="${line%%|*}"
    rest="${line#*|}"
    kind="${rest%%|*}"
    purpose="${rest#*|}"
    printf '  %-32s %-9s %s\n' "$what" "$kind" "$purpose"
done
if [ -n "$already" ]; then
    printf '\nAlready installed: %s\n' "$already"
fi
for note in "${notes[@]}"; do
    printf '\n%s\n' "$note"
done
if [ "$root_needed" -eq 1 ]; then
    source_text=""
    if [ ${#needed_files[@]} -gt 0 ] || [ -n "$plugin_file" ]; then
        if [ "$download" -eq 1 ]; then
            source_text="The packages are downloaded from $release_url"
        else
            source_text="The packages are taken from $package_folder"
        fi
        if [ -f "$checksums" ]; then
            source_text="$source_text and checked against this archive's checksums"
        fi
        source_text="$source_text. "
    fi
    if [ "$family" = "debian" ]; then
        printf '\n%sapt-get installs them, after refreshing its package lists, %s.\n' "$source_text" "$root_how"
    else
        printf '\n%sdnf installs them %s.\n' "$source_text" "$root_how"
    fi
fi
printf '\n'
if [ "$root_missing" -eq 1 ]; then
    printf 'Nothing was installed: installing the packages needs root. Run ./install.sh in a terminal, where sudo asks for your password, or as root.\n'
    exit 1
fi
if [ "$assume_yes" -ne 1 ]; then
    if [ ! -t 0 ]; then
        printf 'Nothing was installed: run ./install.sh in a terminal to be asked, or with --yes.\n'
        exit 1
    fi
    answer=""
    printf 'Install? [Y/n] '
    read -r answer
    read_status=$?
    if [ "$read_status" -ne 0 ]; then
        printf '\nNothing was installed.\n'
        exit 1
    fi
    case "$answer" in
        ""|y|Y|yes|Yes|YES) ;;
        *)
            printf 'Nothing was installed.\n'
            exit 1
            ;;
    esac
fi

# ---- 1. The packages ---------------------------------------------------------------------------

if [ "$download" -eq 1 ]; then
    package_folder="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/command-engine-packages.XXXXXX")"
    status=$?
    if [ "$status" -ne 0 ] || [ -z "$package_folder" ]; then
        printf 'Cannot make a download folder\n' >&2
        exit 1
    fi
    # The downloads go when the script ends, installed or not
    download_folder="$package_folder"
    trap '/bin/rm -rf -- "$download_folder"' EXIT
    # The folder and the files readable by others: apt reads a local package as its own unprivileged
    # user, _apt, and one that user cannot read it reads as root instead, with a notice. Only this
    # user can write to them; the files are public packages, checked against packages.sha256 before
    # they are installed.
    /bin/chmod 755 "$package_folder"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'Cannot set the mode of %s\n' "$package_folder" >&2
        exit 1
    fi
    for file in "${needed_files[@]}" $plugin_file; do
        printf 'Downloading %s\n' "$file"
        if [ "$downloader" = "curl" ]; then
            /usr/bin/curl --fail --location --proto '=https' --tlsv1.2 --silent --show-error --output "$package_folder/$file" "$release_url/$file"
            status=$?
        else
            /usr/bin/wget --quiet --https-only --output-document="$package_folder/$file" "$release_url/$file"
            status=$?
        fi
        if [ "$status" -ne 0 ]; then
            if [ "$file" = "$plugin_file" ]; then
                printf 'Cannot download %s/%s (%s status %s): going on without the %s plug-in.\n' "$release_url" "$file" "$downloader" "$status" "$plugin_manager"
                plugin_file=""
                continue
            fi
            printf 'Cannot download %s/%s (%s status %s)\n' "$release_url" "$file" "$downloader" "$status" >&2
            exit 1
        fi
        /bin/chmod 644 "$package_folder/$file"
        status=$?
        if [ "$status" -ne 0 ]; then
            printf 'Cannot set the mode of %s\n' "$package_folder/$file" >&2
            exit 1
        fi
    done
fi

install_items=()
for file in "${needed_files[@]}" $plugin_file; do
    if [ ! -f "$package_folder/$file" ]; then
        printf 'No %s in %s\n' "$file" "$package_folder" >&2
        exit 1
    fi
    # The checksum the archive was made with, when it has one for this file
    if [ -f "$checksums" ]; then
        expected="$(/usr/bin/awk -v name="$file" '$2 == name { print $1 }' "$checksums")"
        if [ -n "$expected" ]; then
            actual="$(/usr/bin/sha256sum -- "$package_folder/$file" | /usr/bin/cut -d ' ' -f 1)"
            if [ "$actual" != "$expected" ]; then
                printf 'Refused: %s does not match the checksum this archive was made with. Nothing was installed.\n' "$package_folder/$file" >&2
                exit 1
            fi
        else
            printf 'Not checked (no checksum for it in packages.sha256): %s\n' "$file"
        fi
    fi
    install_items+=("$package_folder/$file")
done
install_items+=("${library_packages[@]}")
required_count=${#install_items[@]}
if [ -n "$plugin_file" ]; then
    required_count=$((required_count - 1))
fi
install_items+=("${optional_packages[@]}")

if [ ${#install_items[@]} -gt 0 ]; then
    # apt installs from the package lists this machine last fetched; lists a few days old name
    # dependency versions the mirrors have since replaced, and the install fails with 404s. So on
    # Debian and Ubuntu the lists are refreshed first (apt-get update), in the same root command so
    # sudo or pkexec asks once. A failed refresh (offline, a broken extra repository) leaves the old
    # lists, and the install is still tried. dnf refreshes its own metadata when it is old.
    root_command=("${manager[@]}")
    as_root="${manager[*]} ${install_items[*]}"
    if [ "$family" = "debian" ]; then
        root_command=(/bin/sh -c "$apt_refresh_then_run" sh "${manager[@]}")
        as_root="/usr/bin/apt-get update, then $as_root"
    fi
    "${runner[@]}" "${root_command[@]}" "${install_items[@]}"
    status=$?
    # The plug-in and the applet's optional packages do not keep the required ones out: when the
    # install with them failed, it is tried once more without them. Not when pkexec itself failed
    # (126: dismissed, 127: no authentication agent): nothing was tried then. Without apt-get update:
    # the lists were refreshed a moment ago.
    if [ "$status" -ne 0 ] && [ "$status" -ne 126 ] && [ "$status" -ne 127 ] && [ "$required_count" -lt ${#install_items[@]} ]; then
        left_out="${optional_packages[*]}"
        if [ -n "$plugin_file" ]; then
            plugin_failed="$plugin_package"
            left_out="$plugin_package${left_out:+ $left_out}"
        fi
        optional_failed="${optional_packages[*]}"
        retry_items=()
        for item in "${install_items[@]}"; do
            if [ -n "$plugin_file" ] && [ "$item" = "$package_folder/$plugin_file" ]; then
                continue
            fi
            case " ${optional_packages[*]} " in
                *" $item "*) continue ;;
            esac
            retry_items+=("$item")
        done
        plugin_file=""
        if [ ${#retry_items[@]} -eq 0 ]; then
            printf '\nThe installation of %s failed (status %s): going on without it.\n' "$left_out" "$status"
            status=0
        else
            printf '\nThe installation with %s failed (status %s): installing without it.\n' "$left_out" "$status"
            as_root="${manager[*]} ${retry_items[*]}"
            "${runner[@]}" "${manager[@]}" "${retry_items[@]}"
            status=$?
        fi
    fi
    if [ "$status" -ne 0 ]; then
        printf 'The installation failed (status %s). As root: %s\n' "$status" "$as_root" >&2
        exit 1
    fi
fi

# ---- 2. The applet, into its folder ------------------------------------------------------------

/bin/mkdir -p -- "$destination"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make %s\n' "$destination" >&2
    exit 1
fi
destination_folder="$(CDPATH= cd -P -- "$destination" && pwd)"
if [ -z "$destination_folder" ]; then
    printf 'Cannot enter %s\n' "$destination" >&2
    exit 1
fi
installed_bundle="$destination_folder/$applet_name.app"
if [ "$installed_bundle" != "$source_bundle" ]; then
    if [ -e "$installed_bundle" ] || [ -L "$installed_bundle" ]; then
        /bin/rm -rf -- "$installed_bundle"
        status=$?
        if [ "$status" -ne 0 ]; then
            printf 'Cannot remove the old %s\n' "$installed_bundle" >&2
            exit 1
        fi
    fi
    /bin/cp -a -- "$source_bundle" "$installed_bundle"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'Cannot copy %s.app into %s\n' "$applet_name" "$destination_folder" >&2
        exit 1
    fi
fi

# ---- 3. Its place on the desktop ---------------------------------------------------------------

applet_installer="$installed_bundle/Contents/Linux/install-applet.sh"
result=0
if [ -z "$libraries_listed" ]; then
    if [ "$assume_yes" -eq 1 ]; then
        /bin/bash "$applet_installer" --install-packages --yes
        status=$?
    else
        /bin/bash "$applet_installer" --install-packages
        status=$?
    fi
    if [ "$status" -ne 0 ]; then
        result=1
    fi
fi
if [ -n "$unknown_libraries" ]; then
    result=1
fi
if [ "$register" -eq 1 ]; then
    # Its messages only when it fails: what it adds is on the screen above
    register_output="$(/bin/bash "$applet_installer" --register 2>&1)"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf '%s\n' "$register_output"
        printf 'Adding %s to the app list failed (above).\n' "$applet_name"
        result=1
    elif [ -z "$plugin_state" ]; then
        # The screen had nothing on the file manager plug-in (an older archive or applet): its note
        printf '%s\n' "$register_output" | /usr/bin/sed -n '/^Note: /p'
    fi
fi

printf '\n%s is installed: %s\n' "$applet_name" "$installed_bundle"
if [ -n "$unknown_libraries" ]; then
    printf 'Still missing:%s (see above); %s may start without it.\n' "$unknown_libraries" "$applet_name"
fi
if [ -n "$optional_failed" ]; then
    printf 'Optional and not installed (above): %s\n' "$optional_failed"
fi
if [ -n "$plugin_failed" ]; then
    printf '%s could not be installed (above): %s does not get %s.\n' "$plugin_failed" "$plugin_manager" "$plugin_purpose"
    # A failure only for an applet with file services, which has no Services menu without the
    # plug-in; for another applet it costs the Launch item, a convenience (as --check counts it)
    if [ "$file_services" = "yes" ]; then
        result=1
    fi
fi
if [ -n "$plugin_file" ]; then
    if [ -n "$quit_program" ]; then
        "/usr/bin/$quit_program" -q > /dev/null 2>&1
        status=$?
        if [ "$status" -ne 0 ]; then
            printf '%s did not quit (status %s): it shows %s once you close its windows.\n' "$plugin_manager" "$status" "$plugin_purpose"
        fi
    elif [ "$plugin_package" = "command-engine-files-dolphin" ]; then
        printf 'Dolphin shows %s in the windows it opens after you close all of its windows.\n' "$plugin_purpose"
    fi
fi
exit "$result"
