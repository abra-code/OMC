#!/bin/bash
# install-applet.sh - checks and sets up, on this Linux machine and for the current user, what a
# Command Engine applet needs beyond the command-engine and Swift runtime packages. AppletBuilder
# copies it into every applet it builds, as <Name>.app/Contents/Linux/install-applet.sh.
#
# Those packages are assumed installed: they bring everything the engine programs in the bundle need
# (Contents/Linux, Contents/Frameworks), so the applet starts. This script covers only what is the
# applet's own (owner, 2026-11-15: "it may cover ONLY optional libraries, not libraries required for
# launching the applet itself"); where those packages are not installed it says so and stops.
#
#   --check       says what the applet needs and whether it is there, changing nothing:
#                 - the libraries and programs it declares in its Info.plist
#                   (CommandAppletLinuxDependencies, see declared_dependencies below), such as
#                   libwebkitgtk-6.0.so.4 for web pages. This script knows no applet's needs itself:
#                   what is needed, what for, and the package that has it all come from there. One
#                   for other desktops than this one is not counted as missing;
#                 - the libraries its own programs link (ldd): the helpers it carries
#                   (Contents/Helpers), programs and libraries in Contents/Resources and
#                   Contents/Library (an embedded Python);
#                 - whether it is on the desktop's app list (its desktop entry), for this copy;
#                 - for an applet with file services: whether they are listed;
#                 - whether this desktop's file manager has the Command Engine plug-in (GNOME Files,
#                   Dolphin, Thunar), which gives the applet's folder a "Launch <Name>" item and shows
#                   its file services, or that this desktop has none (missing, it counts as missing
#                   only for an applet with file services);
#                 - whether the applet's folder shows its icon in GNOME Files and Dolphin.
#   --install-packages [--yes] [--no-optional]
#                 installs the distribution packages of the declared libraries and programs that are
#                 missing, where the applet names a package for this system (apt on Debian and
#                 Ubuntu, refreshing its package lists first; dnf on Fedora), after showing them and
#                 what each is for, and the user agrees: asked in a terminal, or --yes. As root
#                 directly, else with sudo in a terminal or pkexec without one. --no-optional leaves
#                 out what the applet works without. What is for other desktops than this one is
#                 not offered.
#   --register    adds this copy to the desktop's app list and lists its file services (the engine's
#                 linux-app-entry.py and command-services.py, with the system's python3), gives the
#                 applet's folder its icon in the file managers (update_folder_icon), then checks
#                 the file manager plug-in.
#   --unregister  takes it off again (the folder keeps its icon).
#   --status      for the engine's check at every launch (EntryPoints/Linux/OMCAppletMain.cpp,
#                 Platform/Linux/OMCDesktopRegistration.cpp): first puts the folder's icon right
#                 again (update_folder_icon: the folder may have been moved where GNOME Files did
#                 not see it), then prints one word on standard output:
#                 "this" (this copy is on the app list), "moved" (the entry runs a program that is
#                 no longer there: the engine registers this copy without asking), "other" (another
#                 copy that is there owns it: nothing is done), "none" (not on the app list: the
#                 engine asks), or "declined" (not on it, and the user answered Never).
#   --dependencies <plister> <Info.plist>
#                 prints what that Info.plist declares, one line each, read with that plister (on
#                 macOS too), and what is wrong with the declaration on standard error, with status 1.
#                 For make-applet-archive.sh and AppletBuilder's validation. A line is
#                 "library|<soname>|<system>=<package> ...|required or optional|<reason>", or
#                 "program|<path>|..." the same; for one that only some desktops need, "|" and their
#                 names, with spaces between them, follow.
#   --plan [<dependency line>...]
#                 for install.sh, which runs it before the command-engine packages may be there
#                 (it runs nothing of the bundle's), changing nothing: a line for each dependency
#                 (as --dependencies prints it) this machine has not got, the required ones first,
#                 "dependency|<library or program>|<package>|required or optional|<reason>", the
#                 package "-" when the applet names none for this system. One for other desktops
#                 than this one is left out; with no desktop session, where that is not known,
#                 its line comes after these, as "desktop|<library or program>|<package>|required or
#                 optional|<reason>|<desktops>". Then this desktop's file manager plug-in,
#                 "plugin installed|missing <package> <file manager>", or
#                 "plugin none - <desktop>" when the desktop has no file manager with one.
#   --decline     remembers the answer Never (do not ask again): the applet's setting CommandEngineDesktopPrompt =
#                 never, in its own settings domain (its bundle identifier; the Support folder's
#                 defaults tool). --register still works; the setting only stops the question.
#
# Exit status: 0 everything is there (--check) or done, 1 something is missing or a step failed,
# 2 bad arguments or not inside an applet bundle.

mode="$1"
assume_yes=0
want_optional=1
plan_lines=()
if [ "$1" = "--plan" ]; then
    shift
    plan_lines=("$@")
elif [ "$1" = "--install-packages" ]; then
    shift
    for argument in "$@"; do
        case "$argument" in
            --yes) assume_yes=1 ;;
            --no-optional) want_optional=0 ;;
            *) mode="" ;;
        esac
    done
elif [ "$1" = "--dependencies" ]; then
    if [ $# -ne 3 ]; then
        mode=""
    fi
elif [ $# -ne 1 ]; then
    mode=""
fi
case "$mode" in
    --check|--register|--unregister|--status|--decline|--install-packages|--dependencies|--plan) ;;
    *)
        printf 'Usage: %s --check | --install-packages [--yes] [--no-optional] | --register | --unregister | --status | --decline | --dependencies <plister> <Info.plist> | --plan [<dependency line>...]\n' "$0" >&2
        exit 2
        ;;
esac

# Whether <name> is a plain package name. It goes into a command run as root, so nothing else apt or
# dnf takes in its place gets through: an option, a path, a package file, a group (@), a version or
# release (=, /), or a name ending in "-", which tells apt to remove the package.
package_name_ok() { # <name>
    local LC_ALL=C
    case "$1" in
        ""|[!0-9A-Za-z]*|*[!0-9A-Za-z._+-]*|*-|*.deb|*.rpm) return 1 ;;
    esac
    return 0
}

# What an applet declares it needs from a Linux system beyond the command-engine and Swift runtime
# packages: the CommandAppletLinuxDependencies list in its Info.plist. Each item is a dictionary:
#   library   the soname of a shared library (libarchive.so.13), or
#   program   the full path of a program (/usr/bin/file); one of the two
#   packages  a dictionary: the package that has it, by system. A system is an ID of /etc/os-release
#             (debian, ubuntu, fedora); one also stands for the systems that name it in ID_LIKE
#   reason    what the applet uses it for, shown to the user (may be left out)
#   optional  true when the applet works without it (may be left out)
#   desktops  a list: the desktops it is needed on, by their names in XDG_CURRENT_DESKTOP (GNOME, KDE,
#             XFCE), in upper or lower case. Left out: every desktop
# Prints a line for each good item (see --dependencies above). Returns 1, with the reasons on
# standard error, when any item is not usable.
declared_dependencies() { # <plister> <Info.plist>
    local tool="$1"
    local plist="$2"
    local key="CommandAppletLinuxDependencies"
    local list_type="$("$tool" get type "$plist" "/$key" 2>/dev/null)"
    if [ -z "$list_type" ]; then
        return 0
    fi
    if [ "$list_type" != "array" ]; then
        printf '%s in the Info.plist is not a list\n' "$key" >&2
        return 1
    fi
    local LC_ALL=C
    local count="$("$tool" get count "$plist" "/$key" 2>/dev/null)"
    case "$count" in
        ""|*[!0-9]*) count=0 ;;
    esac
    local result=0
    local index=0
    while [ "$index" -lt "$count" ]; do
        local item="/$key/$index"
        index=$((index + 1))
        local problem=""
        local library="$("$tool" get value "$plist" "$item/library" 2>/dev/null)"
        local program="$("$tool" get value "$plist" "$item/program" 2>/dev/null)"
        local kind="library"
        local name="$library"
        if [ -n "$program" ]; then
            kind="program"
            name="$program"
        fi
        if [ -n "$library" ] && [ -n "$program" ]; then
            problem="names both a library and a program"
        elif [ -z "$name" ]; then
            problem="names neither a library nor a program"
        elif [ "$kind" = "library" ]; then
            case "$name" in
                [!0-9A-Za-z]*|*[!0-9A-Za-z._+-]*) problem="has a library that is not a soname such as libarchive.so.13: $name" ;;
            esac
        else
            case "$name" in
                [!/]*|*[!0-9A-Za-z._+/-]*) problem="has a program that is not a full path such as /usr/bin/file: $name" ;;
            esac
        fi

        local packages=""
        local packages_type="$("$tool" get type "$plist" "$item/packages" 2>/dev/null)"
        if [ -n "$packages_type" ] && [ "$packages_type" != "dict" ]; then
            problem="${problem:-has packages that are not a dictionary of system and package}"
        elif [ "$packages_type" = "dict" ]; then
            local systems="$("$tool" get keys "$plist" "$item/packages" 2>/dev/null)"
            local system
            while IFS= read -r system; do
                if [ -z "$system" ]; then
                    continue
                fi
                case "$system" in
                    *[!0-9a-z._-]*)
                        problem="${problem:-has packages for a system that is not an ID of /etc/os-release: $system}"
                        continue
                        ;;
                esac
                local package="$("$tool" get value "$plist" "$item/packages/$system" 2>/dev/null)"
                package_name_ok "$package"
                local package_status=$?
                if [ "$package_status" -ne 0 ]; then
                    problem="${problem:-has a package for $system that is not a plain package name: $package}"
                    continue
                fi
                packages="${packages:+$packages }$system=$package"
            done <<< "$systems"
        fi

        local need="required"
        local optional="$("$tool" get value "$plist" "$item/optional" 2>/dev/null)"
        case "$optional" in
            true|1) need="optional" ;;
        esac
        local desktops=""
        local desktops_type="$("$tool" get type "$plist" "$item/desktops" 2>/dev/null)"
        if [ -n "$desktops_type" ]; then
            local desktop_count=0
            if [ "$desktops_type" = "array" ]; then
                desktop_count="$("$tool" get count "$plist" "$item/desktops" 2>/dev/null)"
            fi
            case "$desktop_count" in
                ""|0|*[!0-9]*)
                    problem="${problem:-has desktops that are not a list of names such as GNOME}"
                    desktop_count=0
                    ;;
            esac
            local desktop_index=0
            while [ "$desktop_index" -lt "$desktop_count" ]; do
                local desktop="$("$tool" get value "$plist" "$item/desktops/$desktop_index" 2>/dev/null)"
                desktop_index=$((desktop_index + 1))
                case "$desktop" in
                    ""|*[!0-9A-Za-z._-]*)
                        problem="${problem:-has a desktop that is not a name such as GNOME: $desktop}"
                        continue
                        ;;
                esac
                desktops="${desktops:+$desktops }$desktop"
            done
        fi
        # One line, with none of the separators or control characters
        local reason="$("$tool" get value "$plist" "$item/reason" 2>/dev/null | /usr/bin/tr '\n\t|' '   ' | /usr/bin/tr -d '\000-\037\177')"
        reason="${reason%"${reason##*[! ]}"}"

        if [ -n "$problem" ]; then
            printf '%s item %s %s\n' "$key" "$index" "$problem" >&2
            result=1
            continue
        fi
        printf '%s|%s|%s|%s|%s%s\n' "$kind" "$name" "$packages" "$need" "$reason" "${desktops:+|$desktops}"
    done
    return "$result"
}

if [ "$mode" = "--dependencies" ]; then
    declared_dependencies "$2" "$3"
    exit $?
fi

here="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
bundle="${here%/Contents/Linux}"
if [ -z "$here" ] || [ "$bundle" = "$here" ] || [ ! -f "$bundle/Contents/Info.plist" ]; then
    printf 'Not inside an applet bundle (<Name>.app/Contents/Linux): %s\n' "$here" >&2
    exit 2
fi
info_plist="$bundle/Contents/Info.plist"
support="$bundle/Contents/Frameworks/Command.framework/Support"
plister="$support/plister"
# The applet's setting that stops the engine's first-launch question (--decline)
prompt_key="CommandEngineDesktopPrompt"
missing_count=0

name="$(/usr/bin/basename -- "$bundle" .app)"

# What the loader cannot give <file>, one per line: a library it cannot find ("libfoo.so.1"), or a
# version a system library is too old for ("GLIBC_2.42 (libc.so.6 is older)"). ldd's own output and
# its messages are read together.
missing_linked_libraries() { # <ELF file>
    local linked="$(/usr/bin/ldd -- "$1" 2>&1)"
    printf '%s\n' "$linked" | /usr/bin/sed -n \
        -e 's/^[[:space:]]*\([^[:space:]]*\) => not found.*/\1/p' \
        -e "s/^.*[[:space:]/]\([^[:space:]/]*\): version \`\([^']*\)' not found.*/\2 (\1 is older)/p"
}

# Run as root by /bin/sh -c with the install command as its arguments: refreshes apt's package lists,
# then runs the install command whether or not the refresh worked (install.sh has the same)
apt_refresh_then_run='/usr/bin/apt-get update || printf "%s\n" "Could not refresh the package lists (apt-get update): installing with the ones this machine has." >&2; exec "$@"'

# This system's names, the most exact first: its ID in /etc/os-release, then those in ID_LIKE
system_ids() {
    if [ -f /etc/os-release ]; then
        local own="$(/usr/bin/sed -n 's/^ID=//p' /etc/os-release | /usr/bin/tr -d "\"'")"
        local like="$(/usr/bin/sed -n 's/^ID_LIKE=//p' /etc/os-release | /usr/bin/tr -d "\"'")"
        printf '%s %s' "$own" "$like"
    fi
}

# The family of this distribution, for the package manager: "debian" (Debian, Ubuntu and their
# derivatives), "fedora", or nothing
distribution_family() {
    local ids="$(system_ids)"
    case " $ids " in
        *" debian "*|*" ubuntu "*) printf 'debian' ;;
        *" fedora "*) printf 'fedora' ;;
    esac
}

# The package for this system in <packages> ("debian=libarchive13t64 fedora=libarchive"): the one for
# its own ID, else for the first system it is like; empty when there is none
package_for_system() { # <packages>
    local system
    local entry
    for system in $(system_ids); do
        for entry in $1; do
            if [ "${entry%%=*}" = "$system" ]; then
                package_name_ok "${entry#*=}"
                local name_status=$?
                if [ "$name_status" -eq 0 ]; then
                    printf '%s' "${entry#*=}"
                fi
                return
            fi
        done
    done
}

# Sets dependency_kind, _name, _packages, _need, _reason and _desktops from a line of
# declared_dependencies
read_dependency() { # <line>
    IFS='|' read -r dependency_kind dependency_name dependency_packages dependency_need dependency_reason dependency_desktops <<< "$1"
}

# Whether the dependency read last (read_dependency) is for this desktop: 0 when it is, 1 when it is
# for others, 2 when it is for some and this is no desktop session (over ssh, or as root with sudo).
# XDG_CURRENT_DESKTOP can have more than one name: ubuntu:GNOME.
dependency_applies() {
    if [ -z "$dependency_desktops" ]; then
        return 0
    fi
    if [ -z "$XDG_CURRENT_DESKTOP" ]; then
        return 2
    fi
    local current="$(printf '%s' "$XDG_CURRENT_DESKTOP" | /usr/bin/tr 'a-z' 'A-Z')"
    # Split by read, not by an unquoted expansion: a hand-edited install-info line must not glob
    local wanted=()
    read -r -a wanted <<< "$(printf '%s' "$dependency_desktops" | /usr/bin/tr 'a-z' 'A-Z')"
    local desktop
    for desktop in "${wanted[@]}"; do
        case ":$current:" in
            *":$desktop:"*) return 0 ;;
        esac
    done
    return 1
}

# Whether the dependency read last (read_dependency) is on this machine
dependency_found() { # <cache (library_cache)>
    if [ "$dependency_kind" = "program" ]; then
        [ -f "$dependency_name" ] && [ -x "$dependency_name" ]
        return $?
    fi
    soname_found "$1" "$dependency_name"
}

# The shared library cache (ldconfig -p), for soname_found
library_cache() {
    local ldconfig=/usr/sbin/ldconfig
    if [ ! -x "$ldconfig" ]; then
        ldconfig=/sbin/ldconfig
    fi
    "$ldconfig" -p 2>/dev/null
}

# Whether <soname> is in <cache> (library_cache). A cache line is "<tab><soname> (<flags>) =>
# <path>": anchored on both sides, so that libfoo.so.1 is neither libfoo.so.10 nor libxfoo.so.1.
soname_found() { # <cache> <soname>
    case "$1" in
        *$'\t'"$2 ("*) return 0 ;;
    esac
    return 1
}

# Whether the engine programs run here: the bundle's plister loads (status 126 or 127 when its
# libraries are missing)
engine_runs() {
    if [ ! -x "$plister" ]; then
        return 1
    fi
    "$plister" get value "$info_plist" /CFBundleIdentifier > /dev/null 2>&1
    local engine_status=$?
    if [ "$engine_status" -eq 127 ] || [ "$engine_status" -eq 126 ]; then
        return 1
    fi
    return 0
}

# The data home desktop entries and services lists go to (as linux-app-entry.py takes it)
data_home="$HOME/.local/share"
case "$XDG_DATA_HOME" in
    /*) data_home="$XDG_DATA_HOME" ;;
esac

# Whether the applet has a file service as command-services.py counts one (the services it lists for
# the file managers): an NSServices item that sends files, by NSSendFileTypes or by NSSendTypes
# naming NSFilenamesPboardType or public.file-url. A text service is not for a file manager.
has_file_services() {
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

# This desktop's file manager plug-in (the applet folder's Launch item, and applet services): prints
# the file manager's name and the plug-in's package, and sets plugin_manager (the file manager's
# name, or the desktop's when it has none) and plugin_package (empty when none); returns 0 when the
# plug-in is installed, 1 when not, 2 when this desktop has no file manager Command Engine has a
# plug-in for. The variables are set only when it is not run in a $( ).
plugin_manager=""
plugin_package=""
file_manager_plugin() {
    local desktop="$XDG_CURRENT_DESKTOP"
    local pattern
    plugin_package=""
    case ":$desktop:" in
        *:GNOME:*|*:Unity:*|*:ubuntu:*)
            plugin_manager="GNOME Files"
            plugin_package="command-engine-files-nautilus"
            pattern="nautilus/extensions-4/libcommand-services-nautilus.so"
            ;;
        *:KDE:*)
            plugin_manager="Dolphin"
            plugin_package="command-engine-files-dolphin"
            pattern="qt6/plugins/kf6/kfileitemaction/command-services-dolphin.so"
            ;;
        *:XFCE:*)
            plugin_manager="Thunar"
            plugin_package="command-engine-files-thunar"
            pattern="thunarx-3/libcommand-services-thunar.so"
            ;;
        *)
            plugin_manager="${desktop:-this desktop}"
            printf '%s' "$plugin_manager"
            return 2
            ;;
    esac
    printf '%s (package %s)' "$plugin_manager" "$plugin_package"
    local plugin
    for plugin in /usr/lib/*/"$pattern" /usr/lib64/"$pattern" /usr/lib/"$pattern"; do
        if [ -f "$plugin" ]; then
            return 0
        fi
    done
    return 1
}

# Whose the desktop entry for <identifier> is: sets entry_file, entry_exec (its Exec line) and
# entry_state: "none" (no entry), "this" (it runs this copy), "moved" (it runs a program that is no
# longer there: this applet was moved or renamed) or "other" (another copy that is there).
# The entry is this copy's when the program it runs is in this bundle: its TryExec is the program's
# path (linux-app-entry.py writes it as it is, but for a backslash doubled), and its Exec starts with
# that path, in double quotes when the path has a space (escaped further when it has a $, `, " or
# backslash, which only TryExec then matches). Matched from the start: a copy at /a/Find.app is not
# one at /b/a/Find.app.
entry_owner() { # <identifier>
    entry_file="$data_home/applications/$1.desktop"
    entry_exec=""
    entry_state="none"
    local try_exec=""
    if [ -f "$entry_file" ]; then
        entry_exec="$(/usr/bin/sed -n 's/^Exec=//p' "$entry_file" | /usr/bin/head -n 1)"
        try_exec="$(/usr/bin/sed -n 's/^TryExec=//p' "$entry_file" | /usr/bin/head -n 1)"
    fi
    if [ -z "$entry_exec" ]; then
        return
    fi
    local program_folder="$bundle/Contents/Linux/"
    case "$try_exec" in
        "$program_folder"*) entry_state="this"; return ;;
    esac
    case "$entry_exec" in
        "$program_folder"*|"\"$program_folder"*) entry_state="this"; return ;;
    esac
    entry_state="other"
    # Only a TryExec names the program plainly: with a backslash doubled in it, it is not tested
    case "$try_exec" in
        /*\\*) ;;
        /*)
            if [ ! -e "$try_exec" ]; then
                entry_state="moved"
            fi
            ;;
    esac
}

# The applet's icon file in Contents/Resources, as linux-app-entry.py's icon_path finds it: the file
# CFBundleIconFile names when it is an SVG or a PNG, else that name with .svg, then with .png. Prints
# its name; nothing when there is none (a bundle made on macOS may name only its .icns).
icon_file_name() {
    local icon_file
    icon_file="$("$plister" get value "$info_plist" /CFBundleIconFile 2>/dev/null)"
    local get_status=$?
    if [ "$get_status" -ne 0 ] || [ -z "$icon_file" ]; then
        return
    fi
    case "$icon_file" in
        */*) return ;;
    esac
    local candidates=()
    case "$icon_file" in
        *.[sS][vV][gG]|*.[pP][nN][gG]) candidates+=("$icon_file") ;;
    esac
    candidates+=("${icon_file%.*}.svg" "${icon_file%.*}.png")
    local candidate
    for candidate in "${candidates[@]}"; do
        if [ -f "$bundle/Contents/Resources/$candidate" ]; then
            printf '%s' "$candidate"
            return
        fi
    done
}

# Whether a folder icon set before may be replaced by the applet's own: <path> is the file it names,
# empty when none is set or the file is not there (the applet was moved or renamed). One in an applet's
# Contents/Resources (an earlier place of this applet, or the copy it was copied from) is replaced; an
# icon the user chose (a theme icon name, or another file that is there) is kept.
replaceable_icon() { # <path, or empty>
    case "$1" in
        "") return 0 ;;
        *.app/Contents/Resources/*) return 0 ;;
    esac
    return 1
}

# Dolphin's (KDE) folder icon: the Icon key of the folder's .directory file, with a path relative to
# the folder (./Contents/Resources/<icon>), so a moved or copied applet keeps it. <action> check only
# tells; update also writes it. Returns 0 the applet's icon (set now, for update), 1 not set (or the
# update failed), 2 an icon the user chose (kept), 3 cannot be set (the folder is read-only).
directory_icon() { # <icon name> <check|update>
    local file="$bundle/.directory"
    local wanted="./Contents/Resources/$1"
    local current=""
    if [ -f "$file" ]; then
        current="$(/usr/bin/sed -n 's/^Icon=//p' "$file" | /usr/bin/head -n 1)"
    fi
    if [ "$current" = "$wanted" ]; then
        return 0
    fi
    local current_path=""
    case "$current" in
        ./*) current_path="$bundle/${current#./}" ;;
        /*) current_path="$current" ;;
        "") ;;
        *) return 2 ;; # a theme icon name
    esac
    if [ -n "$current_path" ] && [ ! -e "$current_path" ]; then
        current_path=""
    fi
    if ! replaceable_icon "$current_path"; then
        return 2
    fi
    if [ ! -w "$bundle" ] || { [ -f "$file" ] && [ ! -w "$file" ]; }; then
        return 3
    fi
    if [ "$2" != "update" ]; then
        return 1
    fi
    # A .directory may hold Dolphin's own settings for the folder: only its Icon line changes. The
    # value is escaped for sed (an icon file name may have a & or a backslash).
    local sed_value="$(printf '%s' "$wanted" | /usr/bin/sed 's/[&|\\]/\\&/g')"
    local section=""
    if [ -f "$file" ]; then
        section="$(/usr/bin/sed -n '/^\[Desktop Entry\]/p' "$file")"
    fi
    if [ -n "$current" ]; then
        /usr/bin/sed -i "s|^Icon=.*|Icon=$sed_value|" "$file"
    elif [ -n "$section" ]; then
        /usr/bin/sed -i "/^\[Desktop Entry\]/a Icon=$sed_value" "$file"
    else
        # A last line without its newline would run into the section header
        local last_byte
        if [ -s "$file" ]; then
            last_byte="$(/usr/bin/tail -c 1 -- "$file")"
        fi
        local separator=""
        if [ -n "$last_byte" ]; then
            separator=$'\n'
        fi
        printf '%s[Desktop Entry]\nIcon=%s\n' "$separator" "$wanted" >> "$file"
    fi
    local write_status=$?
    if [ "$write_status" -ne 0 ]; then
        printf 'Cannot write the folder icon into %s\n' "$file" >&2
        return 1
    fi
    return 0
}

# The value of the metadata <attribute> GNOME keeps for <file or URI> (GIO, gvfs), or nothing
gio_metadata() { # <file or URI> <attribute>
    LC_ALL=C /usr/bin/gio info -a "$2" -- "$1" 2>/dev/null | /usr/bin/sed -n "s/^[[:space:]]*$2: //p"
}

# GNOME Files' folder icon: the user's metadata for the folder, metadata::custom-icon (a file URI),
# which GNOME keeps outside it, by its path. A folder moved or copied (mv, cp, tar, even gio move)
# has none at its new place, or one that names the icon in the old place.
# Returns as directory_icon does; 3 also when this machine keeps no such metadata (no gio, or no
# gvfs metadata service: KDE and Xfce may have none).
gnome_folder_icon() { # <icon name> <check|update>
    if [ ! -x /usr/bin/gio ]; then
        return 3
    fi
    local namespaces="$(LC_ALL=C /usr/bin/gio info -w -- "$bundle" 2>/dev/null)"
    case "$namespaces" in
        *$'\n'" metadata ("*) ;;
        *) return 3 ;;
    esac
    local wanted="$(LC_ALL=C /usr/bin/gio info -a standard::type -- "$bundle/Contents/Resources/$1" 2>/dev/null | /usr/bin/sed -n 's/^uri: //p')"
    if [ -z "$wanted" ]; then
        return 3
    fi
    local current="$(gio_metadata "$bundle" metadata::custom-icon)"
    if [ "$current" = "$wanted" ]; then
        return 0
    fi
    # A theme icon the user chose (Files reads custom-icon before it)
    local current_name="$(gio_metadata "$bundle" metadata::custom-icon-name)"
    if [ -z "$current" ] && [ -n "$current_name" ]; then
        return 2
    fi
    local current_path=""
    if [ -n "$current" ]; then
        current_path="$(LC_ALL=C /usr/bin/gio info -a standard::type -- "$current" 2>/dev/null | /usr/bin/sed -n 's/^local path: //p')"
    fi
    if ! replaceable_icon "$current_path"; then
        return 2
    fi
    if [ "$2" != "update" ]; then
        return 1
    fi
    local result
    result="$(LC_ALL=C /usr/bin/gio set -- "$bundle" metadata::custom-icon "$wanted" 2>&1)"
    local set_status=$?
    if [ "$set_status" -ne 0 ]; then
        case "$result" in
            *"not supported"*) return 3 ;;
        esac
        printf 'Cannot set the folder icon of %s: %s\n' "$bundle" "$result" >&2
        return 1
    fi
    return 0
}

# Gives the applet's folder its icon, or puts it right again, in GNOME Files and Dolphin (Thunar shows
# no folder icons). Quiet: --status runs it at every launch, and what fails is said on standard error.
update_folder_icon() {
    local icon_name="$(icon_file_name)"
    if [ -z "$icon_name" ]; then
        return 0
    fi
    directory_icon "$icon_name" update
    gnome_folder_icon "$icon_name" update
    return 0
}

# The words --check uses for directory_icon's and gnome_folder_icon's status
folder_icon_state() { # <status>
    case "$1" in
        0) printf 'the applet'"'"'s icon' ;;
        1) printf 'not set (install-applet.sh --register sets it)' ;;
        2) printf 'an icon the user chose' ;;
        *) printf 'cannot be set here' ;;
    esac
}

check() {
    printf '%s (%s)\n' "$name" "$bundle"

    # The engine programs: they run only when the command-engine and Swift runtime packages are
    # installed
    if [ ! -x "$plister" ]; then
        printf 'No plister in %s: the engine framework is incomplete (an AppletBuilder build puts it back)\n' "$support"
        missing_count=$((missing_count + 1))
        return
    fi
    if ! engine_runs; then
        printf 'The command-engine and Swift runtime packages are not installed here: install the\n'
        printf 'command-engine package (it brings its Swift runtime package) first; they bring everything\n'
        printf 'the applet needs to start.\n'
        missing_count=$((missing_count + 1))
        return
    fi

    # The libraries and programs the applet declares
    local cache="$(library_cache)"
    local dependencies
    dependencies="$(declared_dependencies "$plister" "$info_plist" 2>&1)"
    local declared_status=$?
    if [ "$declared_status" -ne 0 ]; then
        missing_count=$((missing_count + 1))
    fi
    local line
    while IFS= read -r line; do
        case "$line" in
            "") continue ;;
            library\|*|program\|*) ;;
            *)
                printf '%s\n' "$line" # what is wrong with the declaration
                continue
                ;;
        esac
        read_dependency "$line"
        local label="Required"
        if [ "$dependency_need" = "optional" ]; then
            label="Optional"
        fi
        label="$label $dependency_kind $dependency_name"
        if [ -n "$dependency_reason" ]; then
            label="$label ($dependency_reason)"
        fi
        dependency_found "$cache"
        local found_status=$?
        if [ "$found_status" -eq 0 ]; then
            printf '%s: found\n' "$label"
            continue
        fi
        dependency_applies
        local applies_status=$?
        if [ "$applies_status" -eq 1 ]; then
            printf '%s: not needed on this desktop, only on %s\n' "$label" "${dependency_desktops// /, }"
            continue
        elif [ "$applies_status" -eq 2 ]; then
            printf '%s: not installed; only needed on %s, and this is no desktop session (no XDG_CURRENT_DESKTOP)\n' "$label" "${dependency_desktops// /, }"
            continue
        fi
        local state="MISSING"
        if [ "$dependency_need" = "optional" ]; then
            state="not installed"
        else
            missing_count=$((missing_count + 1))
        fi
        local package="$(package_for_system "$dependency_packages")"
        if [ -n "$package" ]; then
            printf '%s: %s; the package is %s (install-applet.sh --install-packages installs it)\n' "$label" "$state" "$package"
        else
            printf '%s: %s; the applet names no package for this system\n' "$label" "$state"
        fi
    done <<< "$dependencies"

    # The applet's own programs and libraries: everything in the bundle but the engine's
    # (Contents/Linux, Contents/Frameworks) that is an ELF file: a program (executable) or a shared
    # library (*.so, *.so.<n>), such as a helper tool or an embedded Python's modules
    # A library the bundle carries itself is not missing, though ldd alone may not find it (an
    # embedded Python's libpython3.so names libpython3.<minor>.so beside it, which Python has loaded)
    local bundle_libraries=" $(/usr/bin/find "$bundle/Contents" -name '*.so*' -exec /usr/bin/basename {} \; 2>/dev/null | /usr/bin/tr '\n' ' ')"
    local missing=""
    local file
    while IFS= read -r -d '' file; do
        local magic="$(/usr/bin/head -c 4 -- "$file" 2>/dev/null | /usr/bin/od -An -c | /usr/bin/tr -d ' \n')"
        if [ "$magic" != "177ELF" ]; then
            continue
        fi
        local file_missing="$(missing_linked_libraries "$file")"
        local item
        while IFS= read -r item; do
            if [ -z "$item" ]; then
                continue
            fi
            case "$bundle_libraries" in
                *" $item "*) continue ;;
            esac
            missing="$missing$item (${file#"$bundle"/})"$'\n'
        done <<< "$file_missing"
    done < <(/usr/bin/find "$bundle/Contents" \( -path "$bundle/Contents/Linux" -o -path "$bundle/Contents/Frameworks" \) -prune \
                 -o -type f \( -perm -u+x -o -name '*.so' -o -name '*.so.*' \) -print0)
    if [ -n "$missing" ]; then
        printf 'Libraries the applet'"'"'s own programs link, MISSING:\n'
        printf '%s' "$missing" | /usr/bin/sed 's/^/  /'
        missing_count=$((missing_count + 1))
    fi

    # The desktop entry
    local identifier
    identifier="$("$plister" get value "$info_plist" /CFBundleIdentifier 2>/dev/null)"
    local id_status=$?
    if [ "$id_status" -ne 0 ] || [ -z "$identifier" ]; then
        printf 'No CFBundleIdentifier in %s\n' "$info_plist"
        missing_count=$((missing_count + 1))
        return
    fi
    entry_owner "$identifier"
    case "$entry_state" in
        none)
            printf 'App list: not added (install-applet.sh --register adds it)\n'
            missing_count=$((missing_count + 1))
            ;;
        this) printf 'App list: added (%s)\n' "$entry_file" ;;
        moved)
            printf 'App list: added for a copy that is no longer there (%s); --register adds this one\n' "$entry_exec"
            missing_count=$((missing_count + 1))
            ;;
        *)
            printf 'App list: added for another copy (%s)\n' "$entry_exec"
            missing_count=$((missing_count + 1))
            ;;
    esac

    # The folder's icon in the file managers: not counted as missing, the applet works without it
    local icon_name="$(icon_file_name)"
    if [ -z "$icon_name" ]; then
        printf 'Folder icon: none (no PNG or SVG icon file for CFBundleIconFile in Contents/Resources)\n'
    else
        gnome_folder_icon "$icon_name" check
        local gnome_status=$?
        directory_icon "$icon_name" check
        local directory_status=$?
        printf 'Folder icon in GNOME Files: %s\n' "$(folder_icon_state "$gnome_status")"
        printf 'Folder icon in Dolphin: %s\n' "$(folder_icon_state "$directory_status")"
    fi

    # File services: only for an applet that has any
    has_file_services
    local services_status=$?
    if [ "$services_status" -eq 0 ]; then
        local services_list="$data_home/command/services/$identifier.services"
        if [ -f "$services_list" ]; then
            printf 'File services: listed\n'
        else
            printf 'File services: not listed (install-applet.sh --register lists them)\n'
            missing_count=$((missing_count + 1))
        fi
    fi

    # The file manager plug-in, for every applet: it gives the applet's folder its "Launch <Name>"
    # item, and shows the file services of one that has any. Missing, it counts as missing only for
    # an applet with file services, which has no Services menu without it.
    local plugin_text
    plugin_text="$(file_manager_plugin)"
    local plugin_status=$?
    case "$plugin_status" in
        0) printf 'File manager plug-in: %s, installed\n' "$plugin_text" ;;
        1)
            if [ "$services_status" -eq 0 ]; then
                printf 'File manager plug-in: %s, NOT installed: the file manager has no Launch item and no Services until it is\n' "$plugin_text"
                missing_count=$((missing_count + 1))
            else
                printf 'File manager plug-in: %s, not installed (optional): the file manager has no Launch item until it is\n' "$plugin_text"
            fi
            ;;
        *) printf 'File manager plug-in: none for %s: its file manager has no Launch item or Services for applets\n' "$plugin_text" ;;
    esac
}

# --install-packages: the packages of the declared libraries and programs that are not installed
# (declared_dependencies), with apt (Debian, Ubuntu) or dnf (Fedora), after the user agrees: asked in a
# terminal, or --yes (the engine passes it once the user said so in its own window). Run as root it
# installs directly; else through sudo in a terminal, pkexec without one. When the install with the
# optional ones fails, it is tried once more without them. The file manager plug-in packages are not
# in any distribution's archive: --check names the one this desktop needs.
# Returns 0 when nothing required is missing or everything was installed; 1 otherwise.
install_packages() {
    if ! engine_runs; then
        printf 'The command-engine and Swift runtime packages are not installed here: install the\n'
        printf 'command-engine package (it brings its Swift runtime package) first.\n'
        return 1
    fi
    local cache="$(library_cache)"
    local dependencies
    dependencies="$(declared_dependencies "$plister" "$info_plist")"
    local result=$?
    local required=()
    local optional=()
    local shown=""
    local undecided=0 # one for some desktops only, and no desktop session
    local need
    # The required ones first: a package that has both kinds is required
    for need in required optional; do
        if [ "$need" = "optional" ] && [ "$want_optional" -eq 0 ]; then
            continue
        fi
        local line
        while IFS= read -r line; do
            read_dependency "$line"
            if [ -z "$dependency_name" ] || [ "$dependency_need" != "$need" ]; then
                continue
            fi
            dependency_found "$cache"
            local found_status=$?
            if [ "$found_status" -eq 0 ]; then
                continue
            fi
            dependency_applies
            local applies_status=$?
            if [ "$applies_status" -eq 1 ]; then
                continue
            elif [ "$applies_status" -eq 2 ]; then
                printf 'Not offered, as this is no desktop session (no XDG_CURRENT_DESKTOP): the %s %s %s, only needed on %s\n' \
                    "$need" "$dependency_kind" "$dependency_name" "${dependency_desktops// /, }"
                undecided=1
                continue
            fi
            local package="$(package_for_system "$dependency_packages")"
            if [ -z "$package" ]; then
                printf '%s names no package for this system that has the %s %s %s\n' "$name" "$need" "$dependency_kind" "$dependency_name"
                if [ "$need" = "required" ]; then
                    result=1
                fi
                continue
            fi
            case " ${required[*]} ${optional[*]} " in
                *" $package "*) continue ;;
            esac
            if [ "$need" = "required" ]; then
                required+=("$package")
            else
                optional+=("$package")
            fi
            shown="$shown$(printf '  %-28s %-9s %s' "$package" "$need" "${dependency_reason:-has $dependency_name}")"$'\n'
        done <<< "$dependencies"
    done
    local packages=("${required[@]}" "${optional[@]}")
    if [ ${#packages[@]} -eq 0 ]; then
        if [ "$result" -eq 0 ] && [ "$undecided" -eq 0 ]; then
            printf 'Everything %s declares it needs here is installed.\n' "$name"
        fi
        return "$result"
    fi

    # The package manager of the distribution
    # On Debian and Ubuntu the package lists are refreshed first (apt-get update), in the same root
    # command so pkexec asks once: lists a few days old name dependency versions the mirrors have since
    # replaced, and the install fails with 404s. dnf refreshes its own metadata when it is old.
    local manager=()
    local refresh_first=0
    local family="$(distribution_family)"
    if [ "$family" = "debian" ] && [ -x /usr/bin/apt-get ]; then
        # Pattern-Only: apt-get otherwise takes a name it does not know that has a "." in it as a regular
        # expression, and installs every package that matches
        manager=(/usr/bin/apt-get install -y -o APT::Cmd::Pattern-Only=true)
        refresh_first=1
    elif [ "$family" = "fedora" ] && [ -x /usr/bin/dnf ]; then
        manager=(/usr/bin/dnf install -y)
    else
        printf 'No apt-get (Debian, Ubuntu) or dnf (Fedora) here: install these with the system'"'"'s package manager: %s\n' "${packages[*]}"
        return 1
    fi
    printf '%s uses these packages, which are not installed:\n%s' "$name" "$shown"

    if [ "$assume_yes" -ne 1 ]; then
        if [ ! -t 0 ]; then
            printf 'Not installed: run this in a terminal to be asked, or with --yes.\n'
            return 1
        fi
        local answer=""
        local steps="${manager[0]##*/}"
        if [ "$refresh_first" -eq 1 ]; then
            steps="apt-get update, then apt-get install"
        fi
        printf 'Install them now (%s)? [y/N] ' "$steps"
        read -r answer
        local read_status=$?
        if [ "$read_status" -ne 0 ]; then
            printf '\n' # the end of input: the prompt's line is ended
        fi
        case "$answer" in
            y|Y|yes|Yes) ;;
            *)
                printf 'Not installed.\n'
                return 1
                ;;
        esac
    fi

    local root_command=("${manager[@]}")
    local as_root="${manager[*]} ${packages[*]}"
    if [ "$refresh_first" -eq 1 ]; then
        root_command=(/bin/sh -c "$apt_refresh_then_run" sh "${manager[@]}")
        as_root="/usr/bin/apt-get update, then $as_root"
    fi

    local uid="$(/usr/bin/id -u)"
    local runner=()
    if [ "$uid" = "0" ]; then
        runner=()
    elif [ -t 0 ] && [ -x /usr/bin/sudo ]; then
        runner=(/usr/bin/sudo)
    elif [ -x /usr/bin/pkexec ]; then
        runner=(/usr/bin/pkexec)
    else
        printf 'Installing needs root: run as root: %s\n' "$as_root"
        return 1
    fi
    "${runner[@]}" "${root_command[@]}" "${packages[@]}"
    local install_status=$?
    # The optional ones do not keep the required ones out. Not when pkexec itself failed (126:
    # dismissed, 127: no authentication agent): nothing was tried then.
    if [ "$install_status" -ne 0 ] && [ "$install_status" -ne 126 ] && [ "$install_status" -ne 127 ] &&
        [ ${#required[@]} -ne 0 ] && [ ${#optional[@]} -ne 0 ]; then
        printf 'The installation failed (status %s): installing without the optional %s.\n' "$install_status" "${optional[*]}"
        packages=("${required[@]}")
        as_root="${manager[*]} ${packages[*]}"
        "${runner[@]}" "${manager[@]}" "${packages[@]}"
        install_status=$?
    fi
    if [ "$install_status" -ne 0 ]; then
        # sudo (a user not in sudoers) and pkexec (no authentication agent: 127, dismissed: 126)
        # fail with their own status, before the package manager runs
        if [ ${#runner[@]} -ne 0 ]; then
            printf 'The installation failed (%s %s status %s). As root: %s\n' "${runner[0]##*/}" "${manager[0]##*/}" "$install_status" "$as_root"
        else
            printf 'The installation failed (%s status %s).\n' "${manager[0]##*/}" "$install_status"
        fi
        return 1
    fi
    printf 'Installed: %s\n' "${packages[*]}"
    # 1 when something required has no package named for this system, or the declaration is wrong
    return "$result"
}

# Runs <script> <action> on the bundle with the system's python3, printing its output; returns its status
run_support_script() { # <script> <install|uninstall>
    if [ ! -x /usr/bin/python3 ]; then
        printf 'No /usr/bin/python3 (the python3 package), which %s needs\n' "$1"
        return 1
    fi
    /usr/bin/python3 -I "$support/$1" "$2" "$bundle" 2>&1
    return $?
}

case "$mode" in
    --check)
        check
        if [ "$missing_count" -ne 0 ]; then
            exit 1
        fi
        exit 0
        ;;
    --install-packages)
        install_packages
        exit $?
        ;;
    --register)
        run_support_script linux-app-entry.py install
        status=$?
        if [ "$status" -ne 0 ]; then
            exit 1
        fi
        run_support_script command-services.py install
        status=$?
        if [ "$status" -ne 0 ]; then
            exit 1
        fi
        update_folder_icon
        # The plug-in gives every applet's folder its "Launch <Name>" item, and shows the file
        # services of one that has any
        plugin_purpose="the Launch $name item"
        has_file_services
        services_status=$?
        if [ "$services_status" -eq 0 ]; then
            plugin_purpose="the Launch $name item and $name's Services"
        fi
        file_manager_plugin > /dev/null
        plugin_status=$?
        case "$plugin_status" in
            1) printf 'Note: %s shows %s once its plug-in, the package %s, is installed\n' "$plugin_manager" "$plugin_purpose" "$plugin_package" ;;
            2) printf 'Note: %s has no file manager Command Engine has a plug-in for: no Launch item or Services menu\n' "$plugin_manager" ;;
        esac
        exit 0
        ;;
    --plan)
        cache="$(library_cache)"
        desktop_lines=""
        # The required ones first: install.sh takes a package that has both kinds as required
        for need in required optional; do
            for line in "${plan_lines[@]}"; do
                read_dependency "$line"
                if [ -z "$dependency_name" ] || [ "$dependency_need" != "$need" ]; then
                    continue
                fi
                dependency_found "$cache"
                found_status=$?
                if [ "$found_status" -eq 0 ]; then
                    continue
                fi
                dependency_applies
                applies_status=$?
                if [ "$applies_status" -eq 1 ]; then
                    continue
                fi
                package="$(package_for_system "$dependency_packages")"
                if [ "$applies_status" -eq 2 ]; then
                    desktop_lines="${desktop_lines}desktop|$dependency_name|${package:--}|$dependency_need|$dependency_reason|$dependency_desktops"$'\n'
                    continue
                fi
                printf 'dependency|%s|%s|%s|%s\n' "$dependency_name" "${package:--}" "$dependency_need" "$dependency_reason"
            done
        done
        printf '%s' "$desktop_lines"
        file_manager_plugin > /dev/null
        plugin_status=$?
        case "$plugin_status" in
            0) printf 'plugin installed %s %s\n' "$plugin_package" "$plugin_manager" ;;
            1) printf 'plugin missing %s %s\n' "$plugin_package" "$plugin_manager" ;;
            *) printf 'plugin none - %s\n' "$plugin_manager" ;;
        esac
        exit 0
        ;;
    --unregister)
        run_support_script command-services.py uninstall
        services_status=$?
        run_support_script linux-app-entry.py uninstall
        entry_status=$?
        if [ "$services_status" -ne 0 ] || [ "$entry_status" -ne 0 ]; then
            exit 1
        fi
        exit 0
        ;;
    --status|--decline)
        identifier="$("$plister" get value "$info_plist" /CFBundleIdentifier 2>/dev/null)"
        id_status=$?
        if [ "$id_status" -ne 0 ] || [ -z "$identifier" ]; then
            printf 'No CFBundleIdentifier in %s (or the command-engine and Swift runtime packages are not installed)\n' "$info_plist" >&2
            exit 1
        fi
        if [ "$mode" = "--decline" ]; then
            "$support/defaults" write "$identifier" "$prompt_key" -string never
            exit $?
        fi
        # Only the one word goes to standard output
        update_folder_icon >&2
        entry_owner "$identifier"
        if [ "$entry_state" = "none" ]; then
            declined="$("$support/defaults" read "$identifier" "$prompt_key" 2>/dev/null)"
            if [ "$declined" = "never" ]; then
                entry_state="declined"
            fi
        fi
        printf '%s\n' "$entry_state"
        exit 0
        ;;
esac
