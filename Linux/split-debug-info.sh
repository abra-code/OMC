#!/bin/bash
# Linux/split-debug-info.sh - moves the debug information of a release build's programs into separate
# files, as a macOS build keeps it in a dSYM: build-linux.sh runs it after a release build, so the
# programs in the products folder are the ones that ship, without their debug information, and
# Linux/make-applet-bundle.sh and the packaging scripts only check that (Linux/elf-runpath.py check
# --no-debug-info).
#
# For each program in the products folder (an ELF executable or shared library; not the object files
# beside them), and each file manager plug-in in its file-manager-services/<file manager> folder
# (Linux/FileManagerServices/build.sh), when it has debug information:
#   - its debug information goes to <products>/debug-symbols/<program>.debug (objcopy
#     --only-keep-debug), with a link in debug-symbols/.build-id/<xx>/<rest of build ID>.debug, the
#     layout gdb, lldb and other debuggers search by build ID;
#   - the program loses it (objcopy --strip-debug) and names the file instead (.gnu_debuglink). Its
#     symbol table stays, so a backtrace from a user's machine still shows function names.
# A program with no debug information was split before and not linked again since: its debug file must
# be there and have the same build ID. debug-symbols/build-ids lists every program and its build ID.
# make-linux-release.sh packs debug-symbols into an archive that is kept privately, not released.
#
# Usage: split-debug-info.sh <products folder>
# Needs binutils (objcopy, readelf). Exit status: 0 done, 1 failed, 2 bad arguments.

products="$1"
if [ $# -ne 1 ] || [ ! -d "$products" ]; then
    printf 'Usage: %s <products folder>\n' "$0" >&2
    exit 2
fi
# Without readelf every program would look as if it had no build ID
if [ ! -x /usr/bin/objcopy ] || [ ! -x /usr/bin/readelf ]; then
    printf 'split-debug-info: needs /usr/bin/objcopy and /usr/bin/readelf: install binutils\n' >&2
    exit 1
fi
debug_folder="$products/debug-symbols"
/bin/mkdir -p "$debug_folder"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make %s\n' "$debug_folder" >&2
    exit 1
fi

# build_id <file>: prints the file's GNU build ID, or nothing
build_id() {
    local notes
    notes="$(/usr/bin/readelf -n -- "$1" 2>/dev/null)"
    printf '%s\n' "$notes" | /usr/bin/sed -n 's/^ *Build ID: *\([0-9a-f]*\).*$/\1/p' | /usr/bin/head -n 1
}

ids_file="$debug_folder/build-ids"
ids_work="$debug_folder/build-ids.new"
: > "$ids_work"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot write %s\n' "$ids_work" >&2
    exit 1
fi
# The programs, by their paths in the products folder, each checked for a build ID before any is changed
programs=""
for file in "$products"/* "$products"/file-manager-services/*/*.so; do
    name="${file#"$products"/}"
    case "$name" in
        *.o) continue ;;
    esac
    if [ ! -f "$file" ] || [ -L "$file" ]; then
        continue
    fi
    magic="$(/usr/bin/head -c 4 -- "$file" 2>/dev/null | /usr/bin/od -A n -t x1 | /usr/bin/tr -d ' \n')"
    if [ "$magic" != "7f454c46" ]; then
        continue
    fi
    id="$(build_id "$file")"
    if [ -z "$id" ]; then
        printf 'split-debug-info: %s has no build ID, which ties a program to its debug file: link it with --build-id\n' "$file" >&2
        exit 1
    fi
    programs="$programs $name"
done
if [ -z "$programs" ]; then
    printf 'split-debug-info: no programs in %s\n' "$products" >&2
    exit 1
fi
# The build ID links are made anew for the programs there now
/bin/rm -rf -- "$debug_folder/.build-id"
/bin/mkdir -p "$debug_folder/.build-id"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make %s\n' "$debug_folder/.build-id" >&2
    exit 1
fi

split=0
kept=0
for program in $programs; do
    file="$products/$program"
    name="${program##*/}"
    id="$(build_id "$file")"
    debug_file="$debug_folder/$name.debug"
    sections="$(/usr/bin/readelf -S -W -- "$file" 2>/dev/null)"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'split-debug-info: readelf cannot read the sections of %s\n' "$file" >&2
        exit 1
    fi
    case "$sections" in
        *" .debug_"*)
            /usr/bin/objcopy --only-keep-debug -- "$file" "$debug_file"
            status=$?
            if [ "$status" -ne 0 ]; then
                printf 'split-debug-info: objcopy could not copy the debug information of %s (status %s)\n' "$file" "$status" >&2
                exit 1
            fi
            # objcopy writes the stripped program to a new file and renames it over the old one, so
            # a copy of the program that is running keeps its pages
            /usr/bin/objcopy --strip-debug "--add-gnu-debuglink=$debug_file" -- "$file"
            status=$?
            if [ "$status" -ne 0 ]; then
                printf 'split-debug-info: objcopy could not remove the debug information of %s (status %s)\n' "$file" "$status" >&2
                exit 1
            fi
            split=$((split + 1))
            ;;
        *)
            debug_id=""
            if [ -f "$debug_file" ]; then
                debug_id="$(build_id "$debug_file")"
            fi
            if [ "$debug_id" != "$id" ]; then
                printf 'split-debug-info: %s has no debug information, and %s is not its debug file (build ID %s, not %s): delete the build'"'"'s scratch folder and build again\n' "$file" "$debug_file" "${debug_id:-none}" "$id" >&2
                exit 1
            fi
            kept=$((kept + 1))
            ;;
    esac
    id_folder="$debug_folder/.build-id/$(printf '%s' "$id" | /usr/bin/cut -c 1-2)"
    /bin/mkdir -p "$id_folder"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'Cannot make %s\n' "$id_folder" >&2
        exit 1
    fi
    /bin/ln -sfn "../../$name.debug" "$id_folder/$(printf '%s' "$id" | /usr/bin/cut -c 3-).debug"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'Cannot link %s by its build ID in %s\n' "$debug_file" "$id_folder" >&2
        exit 1
    fi
    printf '%s\t%s\n' "$name" "$id" >> "$ids_work"
    status=$?
    if [ "$status" -ne 0 ]; then
        printf 'Cannot write %s\n' "$ids_work" >&2
        exit 1
    fi
done
/bin/mv -f -- "$ids_work" "$ids_file"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot write %s\n' "$ids_file" >&2
    exit 1
fi
printf 'Debug information: %s programs split, %s split before; files in %s\n' "$split" "$kept" "$debug_folder"
exit 0
