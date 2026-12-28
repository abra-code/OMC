#!/bin/bash
# Tools/write-licenses.sh - writes the licenses of the code linked into the engine, one text file each,
# for the applets that carry them in Command.framework: in Resources/Licenses on macOS (the target's
# "Write licenses" phase, Tools/write-framework-licenses.sh), in Licenses on Linux (build-linux.sh,
# Linux/make-applet-bundle.sh):
#
#   LICENSE-CommandWorkshop.txt     this repository's
#   LICENSE-yyjson.txt              ThirdParty/yyjson
#   LICENSE-ActionUI.txt            ActionUI's, its add-ons included
#   ACTIONUI-EXCEPTION.txt          what else ActionUI's license allows Command Engine applets
#   LICENSE-<package>.txt           each package the build checked out (RichText, ChatView, ...)
#   LICENSE-MaterialSymbols.txt     with --symbol-icons, when the Linux build has the symbol icons
#   LICENSE-FluentSystemIcons.txt   (made by ActionUI's Tools)
#
# On Linux the Swift runtime is a package of its own, with its license in it
# (Linux/Packaging/make-swift-runtime-deb.sh); macOS ships the Swift runtime itself.
#
# Usage: write-licenses.sh [--symbol-icons] <checkouts folder> <output folder>
#   The checkouts folder is the build's (<scratch path>/checkouts, SourcePackages/checkouts in Xcode's
#   derived data); a package there without a license file is an error. ActionUI is expected beside OMC,
#   as for the build. An existing output folder is replaced.
# Exit status: 0 written, 1 failed, 2 bad arguments.

symbol_icons=""
if [ "$1" = "--symbol-icons" ]; then
    symbol_icons=1
    shift
fi
checkouts="$1"
output="$2"
if [ -z "$checkouts" ] || [ -z "$output" ] || [ $# -ne 2 ]; then
    printf 'Usage: %s [--symbol-icons] <checkouts folder> <output folder>\n' "$0" >&2
    exit 2
fi
script_folder="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
omc_root="$(CDPATH= cd -P -- "$script_folder/.." && pwd)"
actionui_root="$omc_root/../ActionUI"

/bin/rm -rf -- "$output"
if [ -e "$output" ]; then
    printf 'Cannot remove the existing %s\n' "$output" >&2
    exit 1
fi
/bin/mkdir -p -- "$output"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make %s\n' "$output" >&2
    exit 1
fi

# Copies a license to <name> in the output, or fails the script
copy_license() { # <license file> <name>
    /bin/cp -- "$1" "$output/$2"
    local copy_status=$?
    if [ "$copy_status" -ne 0 ]; then
        printf 'Cannot copy the license %s\n' "$1" >&2
        exit 1
    fi
    /bin/chmod 644 "$output/$2"
}

copy_license "$omc_root/LICENSE" LICENSE-CommandWorkshop.txt
copy_license "$omc_root/ThirdParty/yyjson/LICENSE" LICENSE-yyjson.txt
copy_license "$actionui_root/LICENSE.txt" LICENSE-ActionUI.txt
copy_license "$omc_root/ACTIONUI-EXCEPTION.txt" ACTIONUI-EXCEPTION.txt

package_count=0
for package in "$checkouts"/*/; do
    if [ ! -d "$package" ]; then
        continue # no package: the pattern itself
    fi
    package="${package%/}"
    package_license=""
    for name in LICENSE LICENSE.txt LICENSE.md; do
        if [ -f "$package/$name" ]; then
            package_license="$package/$name"
            break
        fi
    done
    if [ -z "$package_license" ]; then
        printf 'No LICENSE, LICENSE.txt or LICENSE.md in the package %s\n' "$package" >&2
        exit 1
    fi
    copy_license "$package_license" "LICENSE-${package##*/}.txt"
    package_count=$((package_count + 1))
done
if [ "$package_count" -eq 0 ]; then
    printf 'No packages in %s: give the checkouts folder of the build\n' "$checkouts" >&2
    exit 1
fi

# The build goes on without the icons when ActionUI's prepare-linux-symbols.sh failed (build-linux.sh)
if [ -n "$symbol_icons" ] && [ -s "$actionui_root/ActionUIAdwaita/CSymbolResource/generated/symbols-resource.inc" ]; then
    /bin/bash "$actionui_root/Tools/material_symbols/write-material-symbols-license.sh" "$output/LICENSE-MaterialSymbols.txt"
    status=$?
    if [ "$status" -eq 0 ]; then
        /bin/bash "$actionui_root/Tools/fluent_symbols/write-fluent-icons-license.sh" "$output/LICENSE-FluentSystemIcons.txt"
        status=$?
    fi
    if [ "$status" -ne 0 ]; then
        printf 'Cannot write the licenses of the symbol icons\n' >&2
        exit 1
    fi
fi
exit 0
