#!/bin/bash
# Linux/Packaging/make-appletbuilder.sh - makes the Linux AppletBuilder.app from a release build's
# products and the AppletBuilder sources. It is the Linux counterpart of update_appletbuilder.sh,
# which adds on the Mac the parts of AppletBuilder that git does not track (.gitignore): a checkout
# has none of them, so this script adds their Linux versions.
#
#   Contents/Linux, Frameworks, Library/Python
#                       make-applet-bundle.sh, with the Linux Python
#   Contents/Helpers/ActionUIViewer, Contents/Helpers/actionui-verify
#                       ActionUI's viewer (UI Files: Preview) and Swift verifier (Validate), the
#                       Linux builds build-linux.sh puts in the products, which must have the
#                       bundle's library search path (bundle_runpath in the products'
#                       swift-runtime-info) and nothing else, and in a release build no debug
#                       information, as make-applet-bundle.sh requires of the engine programs
#   Contents/Library/mistune
#                       the Markdown converter Help uses (Resources/Scripts/md2html.py): the wheel
#                       of the version Common/release-dependencies pins, from PyPI, checked against
#                       the pinned SHA-256, with its license
#
# Then it checks the result: the bundle's Python converts Markdown with Help's md2html.py, which
# imports mistune.
#
# Usage: make-appletbuilder.sh --python <folder> <products folder> <AppletBuilder.app to make>
#   --python <folder>   the Linux Python AppletBuilder carries (the folder holding bin/python3)
#   products folder     build-linux.sh's release products
#   AppletBuilder.app   the bundle to make; make-applet-bundle.sh replaces one that is there
# Needs curl, sha256sum and network access to files.pythonhosted.org.
# Exit status: 0 made, 1 a step failed, 2 bad arguments.

fail() {
    printf 'make-appletbuilder: %s\n' "$1" >&2
    exit 1
}

usage() {
    printf 'Usage: %s --python <folder> <products folder> <AppletBuilder.app to make>\n' "$0" >&2
    exit 2
}

python_folder=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --python)
            if [ "$#" -lt 2 ]; then
                usage
            fi
            python_folder="$2"
            shift 2
            ;;
        -*) usage ;;
        *) break ;;
    esac
done
if [ "$#" -ne 2 ] || [ -z "$python_folder" ]; then
    usage
fi
products="$1"
applet="$2"

script_folder="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
omc_root="$(CDPATH= cd -P -- "$script_folder/../.." && pwd)"
if [ -z "$omc_root" ] || [ ! -d "$omc_root/Distribution/AppletBuilder.app/Contents" ]; then
    fail "cannot find Distribution/AppletBuilder.app above $script_folder"
fi
if [ ! -x "$python_folder/bin/python3" ]; then
    fail "no Python at $python_folder/bin/python3"
fi
if [ ! -f "$products/swift-runtime-info" ]; then
    fail "no swift-runtime-info in $products: give build-linux.sh's products folder"
fi
bundle_runpath="$(/usr/bin/sed -n 's/^bundle_runpath=//p' "$products/swift-runtime-info")"
if [ -z "$bundle_runpath" ]; then
    fail "no bundle_runpath in $products/swift-runtime-info"
fi
# A release build's helpers must have no debug information left (Linux/split-debug-info.sh)
runpath_check=(check)
configuration="$(/usr/bin/sed -n 's/^configuration=//p' "$products/swift-runtime-info")"
if [ "$configuration" = "release" ]; then
    runpath_check+=(--no-debug-info)
fi

dependencies_file="$omc_root/Common/release-dependencies"
mistune_version="$(/usr/bin/sed -n 's/^mistune=\([^ ]*\) *$/\1/p' "$dependencies_file" | /usr/bin/head -n 1)"
mistune_sha256="$(/usr/bin/sed -n 's/^mistune_sha256=\([^ ]*\) *$/\1/p' "$dependencies_file" | /usr/bin/head -n 1)"
if [ -z "$mistune_version" ] || [ -z "$mistune_sha256" ]; then
    fail "$dependencies_file must name mistune and mistune_sha256"
fi

# --- The bundle -------------------------------------------------------------------------------------

printf '==> AppletBuilder.app (make-applet-bundle.sh)\n'
/bin/bash "$omc_root/Linux/make-applet-bundle.sh" --python "$python_folder" "$products" "$omc_root/Distribution/AppletBuilder.app" "$applet"
status=$?
if [ "$status" -ne 0 ]; then
    fail "make-applet-bundle.sh could not make $applet (status $status)"
fi
contents="$applet/Contents"

# --- ActionUI's helpers -----------------------------------------------------------------------------

printf '==> Helpers: ActionUIViewer, actionui-verify\n'
/bin/mkdir -p "$contents/Helpers" || fail "cannot create $contents/Helpers"
for helper in ActionUIViewer actionui-verify; do
    if [ ! -f "$products/$helper" ] || [ ! -x "$products/$helper" ]; then
        fail "no Linux build of $helper in $products (build-linux.sh builds it from ../ActionUI)"
    fi
    /bin/cp -- "$products/$helper" "$contents/Helpers/$helper" || fail "cannot copy $helper into $contents/Helpers"
    /usr/bin/python3 -I "$omc_root/Linux/elf-runpath.py" "${runpath_check[@]}" "$bundle_runpath" "$contents/Helpers/$helper"
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "$products/$helper cannot go into AppletBuilder (build it with build-linux.sh)"
    fi
done

# --- mistune ----------------------------------------------------------------------------------------

printf '==> mistune %s\n' "$mistune_version"
download="$(/usr/bin/mktemp -d)"
if [ -z "$download" ] || [ ! -d "$download" ]; then
    fail "cannot create a temporary folder"
fi
wheel_name="mistune-$mistune_version-py3-none-any.whl"
wheel="$download/$wheel_name"
/usr/bin/curl --fail --silent --show-error --location --proto =https --proto-redir =https --retry 3 --max-time 300 --output "$wheel" "https://files.pythonhosted.org/packages/py3/m/mistune/$wheel_name"
status=$?
if [ "$status" -ne 0 ]; then
    /bin/rm -rf -- "$download"
    fail "cannot download $wheel_name from PyPI (curl status $status)"
fi
wheel_sha256="$(/usr/bin/sha256sum "$wheel" | /usr/bin/sed 's/ .*//')"
if [ "$wheel_sha256" != "$mistune_sha256" ]; then
    /bin/rm -rf -- "$download"
    fail "$wheel_name has SHA-256 $wheel_sha256, not the pinned $mistune_sha256"
fi
# A wheel is a zip archive; the bundle's Python unpacks it, so no unzip is needed.
"$python_folder/bin/python3" -I -B -m zipfile -e "$wheel" "$download/unpacked"
status=$?
license="$download/unpacked/mistune-$mistune_version.dist-info/licenses/LICENSE"
if [ "$status" -ne 0 ] || [ ! -f "$download/unpacked/mistune/__init__.py" ] || [ ! -f "$license" ]; then
    /bin/rm -rf -- "$download"
    fail "cannot unpack mistune and its license from $wheel_name (status $status)"
fi
/bin/rm -rf -- "$contents/Library/mistune"
/bin/cp -R -- "$download/unpacked/mistune" "$contents/Library/mistune"
status=$?
if [ "$status" -eq 0 ]; then
    /bin/cp -- "$license" "$contents/Library/mistune/LICENSE"
    status=$?
fi
/bin/rm -rf -- "$download"
if [ "$status" -ne 0 ]; then
    fail "cannot copy mistune into $contents/Library"
fi

# --- Checks -----------------------------------------------------------------------------------------

printf '==> Checking\n'
# As Help converts: md2html.py, which finds mistune in Contents/Library
probe="$(/usr/bin/mktemp -d)"
if [ -z "$probe" ] || [ ! -d "$probe" ]; then
    fail "cannot create a temporary folder"
fi
printf '# Help\n' > "$probe/help.md"
converted="$("$contents/Library/Python/bin/python3" -I -B "$contents/Resources/Scripts/md2html.py" "$probe/help.md" "$probe/help.html" 2>&1)"
status=$?
html=""
if [ "$status" -eq 0 ] && [ -f "$probe/help.html" ]; then
    html="$(/bin/cat "$probe/help.html")"
fi
/bin/rm -rf -- "$probe"
case "$html" in
    *"<h1>Help</h1>"*) ;;
    *) fail "the bundle's Python cannot convert Markdown with mistune (md2html.py status $status): $converted" ;;
esac
if [ ! -f "$contents/Library/actionui_verifier/schemas/View.json" ]; then
    fail "no ActionUI schemas in $contents/Library/actionui_verifier/schemas (actionui-verify reads them)"
fi
printf 'AppletBuilder.app made: %s\n' "$applet"
exit 0
