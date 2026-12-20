#!/bin/bash
# Linux/Packaging/make-linux-release.sh - makes every Linux file of a Command Workshop release for
# this machine's architecture, into one folder, as the GitHub release publishes them:
#
#   AppletBuilder-<version>-linux-<arch>.tar.gz   AppletBuilder.app with install.sh, which installs
#                                                 the system packages below when they are missing
#   command-engine_<version>-1_<arch>.deb         the system libraries Command Engine applets need
#   command-engine-<version>-1.<arch>.rpm         the same for Fedora
#   command-engine-swift-<runtime version>_<Swift version>-1_<arch>.deb, and its .rpm
#                                                 the Swift runtime libraries those applets load
#   command-engine-files-<file manager>_<version>-1_<arch>.deb
#                                                 the Services plug-ins for GNOME Files, Thunar and
#                                                 Dolphin
#   command-engine-files-<file manager>-<version>-1.<arch>.rpm
#                                                 the same for Fedora
#   <each file>.sha256, SHA256SUMS
#
# and, into a second folder, the files kept privately for each release, never published:
#
#   command-engine-tests-<version>-<release|debug>-<arch>.tar.gz
#                                                 the tests a later Swift runtime is checked against
#                                                 (check-swift-runtime-tests.sh)
#   command-engine-debug-symbols-<version>-<arch>.tar.gz
#                                                 the debug information of the release programs and
#                                                 file manager plug-ins, which build-linux.sh moves
#                                                 out of them (Linux/split-debug-info.sh), for
#                                                 reading crash reports: <program>.debug files, the
#                                                 .build-id links debuggers search, build-ids, and
#                                                 swift-runtime-info
#   <each file>.sha256, SHA256SUMS
#
# Steps: checks that ActionUI and Python-Embedding beside OMC are at the tags
# Common/release-dependencies names; generates ActionUI's symbol icons (its prepare-linux-symbols.sh);
# builds the engine twice with build-linux.sh (release for the applets, the packages and the file
# manager plug-ins, debug for the debug tests archive); builds the Linux Python AppletBuilder carries
# with Python-Embedding and the versions the same file names (or takes one built before, --python,
# which must be the pinned Python version); makes AppletBuilder.app (make-appletbuilder.sh), the
# packages, the tests archives and the debug symbols archive (both into the private folder) and the
# AppletBuilder archive (its make-applet-archive.sh, with the packages' checksums); checks that no
# program needs a newer C library than the floor (ActionUI's check-linux-glibc-floor.sh); writes the
# checksums.
#
# Built on the oldest system the release supports, Debian 13 (glibc 2.41): what is built there runs
# on Ubuntu 26.04 and Fedora 45 too.
#
# Usage: make-linux-release.sh [options] <output folder>
#   --work <folder>          the build folders (default: <output folder>.work); kept afterwards
#   --private <folder>       the files kept privately (default: <output folder>.private); it must be
#                            empty or not exist yet, and not be inside the output folder
#   --python <folder>        a Linux Python built before (the folder holding bin/python3), instead of
#                            building one
#   --python-embedding <dir> the Python-Embedding checkout (default: beside OMC, ../Python-Embedding)
#   --trial                  builds from whatever ActionUI and Python-Embedding are checked out, for
#                            trying the release out; the files are not a release
#   --jobs <N>               passed to build-linux.sh
# The output folder must be empty or not exist yet. objcopy (binutils) splits the debug information.
# Needs what the steps need: Swift; GTK 4's, libadwaita's and libsoup's development packages; the
# file managers' development files and Qt's SVG plug-in (qt6-svg-plugins, for the Dolphin plug-in's
# tests); dpkg-dev, rpm, binutils (readelf, objdump), python3, curl (AppletBuilder's mistune, from PyPI);
# for the Python build a C compiler, make, perl and network access (.github/workflows/release.yml installs
# them all). Exit status: 0 made, 1 a step failed, 2 bad arguments.

umask 022

work_folder=""
private_folder=""
python_folder=""
python_embedding=""
trial=0
jobs=""
output=""
while [ $# -gt 0 ]; do
    case "$1" in
        --work|--private|--python|--python-embedding|--jobs)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                printf '%s needs a value\n' "$1" >&2
                exit 2
            fi
            case "$1" in
                --work) work_folder="$2" ;;
                --private) private_folder="$2" ;;
                --python) python_folder="$2" ;;
                --python-embedding) python_embedding="$2" ;;
                --jobs) jobs="$2" ;;
            esac
            shift 2
            ;;
        --trial)
            trial=1
            shift
            ;;
        -*)
            printf 'Unknown option: %s\n' "$1" >&2
            exit 2
            ;;
        *)
            if [ -n "$output" ]; then
                printf 'Only one output folder: %s\n' "$1" >&2
                exit 2
            fi
            output="$1"
            shift
            ;;
    esac
done
if [ -z "$output" ]; then
    printf 'Usage: %s [--work <folder>] [--private <folder>] [--python <folder>] [--python-embedding <folder>] [--trial] [--jobs <N>] <output folder>\n' "$0" >&2
    exit 2
fi
case "$jobs" in
    ""|*[!0-9]*)
        if [ -n "$jobs" ]; then
            printf -- '--jobs needs a number: %s\n' "$jobs" >&2
            exit 2
        fi
        ;;
esac

kernel="$(/usr/bin/uname -s)"
if [ "$kernel" != "Linux" ]; then
    printf 'make-linux-release.sh runs on Linux only.\n' >&2
    exit 1
fi

fail() {
    printf 'Error: %s\n' "$1" >&2
    exit 1
}

step() {
    printf '\n==> %s\n' "$1"
}

script_folder="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" && pwd)"
if [ -z "$script_folder" ]; then
    fail "cannot find this script's folder"
fi
omc_root="$(CDPATH= cd -P -- "$script_folder/../.." && pwd)"
if [ -z "$omc_root" ] || [ ! -f "$omc_root/build-linux.sh" ]; then
    fail "cannot find the OMC checkout above $script_folder"
fi
actionui_root="$omc_root/../ActionUI"
if [ -z "$python_embedding" ]; then
    python_embedding="$omc_root/../Python-Embedding"
fi

# --- What the release is built with -----------------------------------------------------------

dependencies_file="$omc_root/Common/release-dependencies"
# dependency <key>: its value in Common/release-dependencies, or nothing
dependency() {
    /usr/bin/sed -n "s/^$1=\\([^ ]*\\) *\$/\\1/p" "$dependencies_file" | /usr/bin/head -n 1
}
if [ ! -f "$dependencies_file" ]; then
    fail "$dependencies_file is missing"
fi
actionui_tag="$(dependency actionui)"
python_embedding_tag="$(dependency python_embedding)"
python_version="$(dependency python)"
openssl_version="$(dependency openssl)"
xz_version="$(dependency xz)"
zstd_version="$(dependency zstd)"
if [ -z "$actionui_tag" ] || [ -z "$python_embedding_tag" ] || [ -z "$python_version" ] || [ -z "$openssl_version" ] || [ -z "$xz_version" ] || [ -z "$zstd_version" ]; then
    fail "$dependencies_file must name actionui, python_embedding, python, openssl, xz and zstd"
fi

version="$(/usr/bin/sed -n 's/^OMC_BUNDLE_VERSION *= *\([0-9][0-9.]*\) *$/\1/p' "$omc_root/Common/OmcVersion.xcconfig")"
if [ -z "$version" ]; then
    fail "cannot read OMC_BUNDLE_VERSION from $omc_root/Common/OmcVersion.xcconfig"
fi

# checkout_commit <folder>: the commit checked out there, or nothing
checkout_commit() {
    /usr/bin/git -C "$1" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null
}
# tag_commit <folder> <tag>: the commit the tag names there, or nothing
tag_commit() {
    /usr/bin/git -C "$1" rev-parse --verify --quiet "refs/tags/$2^{commit}" 2>/dev/null
}

if [ ! -d "$actionui_root/ActionUI" ]; then
    fail "ActionUI is not checked out beside OMC ($actionui_root)"
fi
actionui_head="$(checkout_commit "$actionui_root")"
actionui_pinned="$(tag_commit "$actionui_root" "$actionui_tag")"
if [ "$trial" -eq 0 ]; then
    if [ -z "$actionui_pinned" ]; then
        fail "ActionUI has no tag $actionui_tag (Common/release-dependencies): fetch the tags, or use --trial"
    fi
    if [ "$actionui_head" != "$actionui_pinned" ]; then
        fail "ActionUI beside OMC is at ${actionui_head:-an unknown commit}, not at its tag $actionui_tag: check out the tag, or use --trial"
    fi
fi

if [ -z "$python_folder" ]; then
    if [ ! -x "$python_embedding/build-embedded-python.sh" ]; then
        fail "Python-Embedding is not checked out at $python_embedding (or pass --python <folder>)"
    fi
    python_embedding_head="$(checkout_commit "$python_embedding")"
    python_embedding_pinned="$(tag_commit "$python_embedding" "$python_embedding_tag")"
    if [ "$trial" -eq 0 ]; then
        if [ -z "$python_embedding_pinned" ]; then
            fail "Python-Embedding has no tag $python_embedding_tag (Common/release-dependencies): fetch the tags, or use --trial"
        fi
        if [ "$python_embedding_head" != "$python_embedding_pinned" ]; then
            fail "Python-Embedding is at ${python_embedding_head:-an unknown commit}, not at its tag $python_embedding_tag: check out the tag, or use --trial"
        fi
    fi
elif [ ! -x "$python_folder/bin/python3" ]; then
    fail "--python $python_folder has no bin/python3"
else
    # A Python built before must still be the pinned version, so both systems ship the same Python.
    given_python_version="$("$python_folder/bin/python3" -I -c 'import platform; print(platform.python_version())' 2>/dev/null)"
    if [ "$trial" -eq 0 ] && [ "$given_python_version" != "$python_version" ]; then
        fail "--python $python_folder is Python ${given_python_version:-of an unknown version}, not $python_version (Common/release-dependencies): build the pinned one, or use --trial"
    fi
fi

architecture="$(/usr/bin/uname -m)"
if [ -e "$output" ]; then
    leftover="$(/usr/bin/find "$output" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)"
    if [ -n "$leftover" ]; then
        fail "the output folder $output is not empty"
    fi
fi
/bin/mkdir -p "$output" || fail "cannot create $output"
output="$(CDPATH= cd -P -- "$output" && pwd)"
if [ -z "$output" ]; then
    fail "cannot resolve the output folder"
fi
if [ -z "$work_folder" ]; then
    work_folder="$output.work"
fi
/bin/mkdir -p "$work_folder" || fail "cannot create $work_folder"
work_folder="$(CDPATH= cd -P -- "$work_folder" && pwd)"
if [ -z "$work_folder" ]; then
    fail "cannot resolve the work folder"
fi
case "$work_folder/" in
    "$output"/*)
        fail "the work folder $work_folder must not be inside the output folder $output"
        ;;
esac
if [ -z "$private_folder" ]; then
    private_folder="$output.private"
fi
if [ -e "$private_folder" ]; then
    leftover="$(/usr/bin/find "$private_folder" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)"
    if [ -n "$leftover" ]; then
        fail "the private folder $private_folder is not empty"
    fi
fi
/bin/mkdir -p "$private_folder" || fail "cannot create $private_folder"
private_folder="$(CDPATH= cd -P -- "$private_folder" && pwd)"
if [ -z "$private_folder" ]; then
    fail "cannot resolve the private folder"
fi
case "$private_folder/" in
    "$output"/*)
        fail "the private folder $private_folder must not be inside the output folder $output"
        ;;
esac

printf 'Command Workshop %s, Linux %s\n' "$version" "$architecture"
printf '  ActionUI          %s (%s)\n' "$actionui_tag" "${actionui_head:-?}"
if [ -z "$python_folder" ]; then
    printf '  Python-Embedding  %s (%s), Python %s, OpenSSL %s, xz %s, zstd %s\n' "$python_embedding_tag" "${python_embedding_head:-?}" "$python_version" "$openssl_version" "$xz_version" "$zstd_version"
else
    printf '  Python            %s (built before)\n' "$python_folder"
fi
if [ "$trial" -eq 1 ]; then
    printf '  TRIAL: the pinned revisions are not checked; these files are not a release.\n'
fi
printf '  Output            %s\n  Private           %s\n  Work              %s\n' "$output" "$private_folder" "$work_folder"

# --- ActionUI's symbol icons ---------------------------------------------------------------------

# Generated into the ActionUI checkout before the build (gitignored there). ActionUI builds without
# them and only warns, and every SF Symbol in AppletBuilder and the applets would then show the
# missing-icon picture, so the release checks the result.
step "Preparing ActionUI's symbol icons"
/bin/bash "$actionui_root/Scripts/prepare-linux-symbols.sh" > "$work_folder/prepare-linux-symbols.log" 2>&1
status=$?
if [ "$status" -ne 0 ]; then
    /usr/bin/tail -n 20 "$work_folder/prepare-linux-symbols.log" >&2
    fail "ActionUI's prepare-linux-symbols.sh failed (status $status); the whole log: $work_folder/prepare-linux-symbols.log"
fi
if [ ! -s "$actionui_root/ActionUIAdwaita/CSymbolResource/generated/symbols-resource.inc" ]; then
    fail "prepare-linux-symbols.sh made no symbols-resource.inc in $actionui_root/ActionUIAdwaita/CSymbolResource/generated"
fi

# --- The engine, twice --------------------------------------------------------------------------

# build_engine <debug|release>: builds it into the work folder and prints the products folder
build_engine() {
    local configuration="$1"
    local log="$work_folder/build-linux-$configuration.log"
    local arguments=("$configuration" --scratch-path "$work_folder/build-$configuration")
    if [ -n "$jobs" ]; then
        arguments+=(--jobs "$jobs")
    fi
    /bin/bash "$omc_root/build-linux.sh" "${arguments[@]}" > "$log" 2>&1
    local status=$?
    if [ "$status" -ne 0 ]; then
        /usr/bin/tail -n 40 "$log" >&2
        printf 'Error: build-linux.sh %s failed (status %s); the whole log: %s\n' "$configuration" "$status" "$log" >&2
        return 1
    fi
    local products
    products="$(/usr/bin/sed -n 's/^The master applet: \(.*\)\/CommandApplet\.app$/\1/p' "$log" | /usr/bin/tail -n 1)"
    if [ -z "$products" ] || [ ! -f "$products/swift-runtime-info" ]; then
        printf 'Error: build-linux.sh %s did not name its products folder (log: %s)\n' "$configuration" "$log" >&2
        return 1
    fi
    printf '%s\n' "$products"
}

step "Building the engine (release)"
release_products="$(build_engine release)"
if [ -z "$release_products" ]; then
    exit 1
fi

# Every file manager plug-in is part of the release: a build machine without one's development
# files would quietly leave its package out. A trial goes on without it, and says so. Checked
# before the debug build, so a release stops early.
plugins="$release_products/file-manager-services"
# plugin_path <nautilus|thunar|dolphin>: where build-linux.sh (Linux/FileManagerServices/build.sh)
# puts that file manager's plug-in
plugin_path() {
    case "$1" in
        nautilus) printf '%s\n' "$plugins/nautilus/libcommand-services-nautilus.so" ;;
        thunar) printf '%s\n' "$plugins/thunar/libcommand-services-thunar.so" ;;
        dolphin) printf '%s\n' "$plugins/dolphin/command-services-dolphin.so" ;;
    esac
}
file_managers=""
for file_manager in nautilus thunar dolphin; do
    plugin="$(plugin_path "$file_manager")"
    if [ -f "$plugin" ]; then
        # Without its debug file, crash reports of this plug-in could not be read
        plugin_debug_file="$release_products/debug-symbols/$(/usr/bin/basename "$plugin").debug"
        if [ ! -f "$plugin_debug_file" ]; then
            fail "no $plugin_debug_file: build-linux.sh release splits the debug information of the $file_manager plug-in"
        fi
        file_managers="$file_managers $file_manager"
    elif [ "$trial" -eq 1 ]; then
        printf 'TRIAL: no %s plug-in was built (no development files here); its package is left out.\n' "$file_manager" >&2
    else
        fail "the file manager plug-in $plugin was not built: install that file manager's development files (Linux/FileManagerServices/build.sh says which)"
    fi
done

step "Building the engine (debug, for the debug tests archive)"
debug_products="$(build_engine debug)"
if [ -z "$debug_products" ]; then
    exit 1
fi

# --- The Linux Python AppletBuilder carries ------------------------------------------------------

if [ -z "$python_folder" ]; then
    step "Building Python $python_version (Python-Embedding)"
    python_folder="$work_folder/python"
    python_log="$work_folder/python.log"
    (
        CDPATH= cd -P -- "$python_embedding" || exit 1
        /bin/bash ./build-embedded-python.sh --version="$python_version" --openssl-version="$openssl_version" --lzma-version="$xz_version" --zstd-version="$zstd_version" --output="$python_folder"
    ) > "$python_log" 2>&1
    status=$?
    if [ "$status" -ne 0 ] || [ ! -x "$python_folder/bin/python3" ]; then
        /usr/bin/tail -n 40 "$python_log" >&2
        fail "Python did not build (status $status); the whole log: $python_log"
    fi
fi

# --- AppletBuilder.app --------------------------------------------------------------------------

step "Making AppletBuilder.app"
applet="$work_folder/AppletBuilder/AppletBuilder.app"
/bin/rm -rf "$work_folder/AppletBuilder"
/bin/mkdir -p "$work_folder/AppletBuilder" || fail "cannot create $work_folder/AppletBuilder"
# make-appletbuilder.sh: the bundle (make-applet-bundle.sh) and the parts of AppletBuilder git does
# not track: ActionUI's viewer and verifier, and mistune for Help
/bin/bash "$script_folder/make-appletbuilder.sh" --python "$python_folder" "$release_products" "$applet"
status=$?
if [ "$status" -ne 0 ]; then
    fail "make-appletbuilder.sh could not make AppletBuilder.app (status $status)"
fi

# --- The packages --------------------------------------------------------------------------------

step "Making the packages"
packages="$work_folder/packages"
/bin/rm -rf "$packages"
/bin/mkdir -p "$packages" || fail "cannot create $packages"
/bin/bash "$script_folder/make-swift-runtime-deb.sh" "$release_products" "$packages"
status=$?
if [ "$status" -ne 0 ]; then
    fail "make-swift-runtime-deb.sh failed (status $status)"
fi
/bin/bash "$script_folder/make-engine-deb.sh" "$release_products" "$packages"
status=$?
if [ "$status" -ne 0 ]; then
    fail "make-engine-deb.sh failed (status $status)"
fi
/bin/bash "$script_folder/make-rpms-from-debs.sh" "$release_products" "$packages" "$packages"
status=$?
if [ "$status" -ne 0 ]; then
    fail "make-rpms-from-debs.sh failed (status $status)"
fi
plugin_packages="$work_folder/plugin-packages"
/bin/rm -rf "$plugin_packages"
/bin/mkdir -p "$plugin_packages" || fail "cannot create $plugin_packages"
for file_manager in $file_managers; do
    plugin="$(plugin_path "$file_manager")"
    /bin/bash "$script_folder/make-file-manager-deb.sh" "$file_manager" "$plugin" "$plugin_packages"
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "make-file-manager-deb.sh $file_manager failed (status $status)"
    fi
done
# The same plug-ins for Fedora, from those packages
for plugin_deb in "$plugin_packages"/command-engine-files-*.deb; do
    if [ ! -f "$plugin_deb" ]; then
        continue
    fi
    /bin/bash "$script_folder/make-file-manager-rpm.sh" "$plugin_deb" "$plugin_packages"
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "make-file-manager-rpm.sh $plugin_deb failed (status $status)"
    fi
done

# --- The archives --------------------------------------------------------------------------------

step "Making the tests archives (private)"
for products in "$release_products" "$debug_products"; do
    /bin/bash "$script_folder/make-tests-archive.sh" "$products" "$private_folder"
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "make-tests-archive.sh $products failed (status $status)"
    fi
done

step "Making the debug symbols archive (private)"
# What build-linux.sh split from the release programs and plug-ins (Linux/split-debug-info.sh), with
# the build's swift-runtime-info: the Swift release the programs were built with
if [ ! -f "$release_products/debug-symbols/build-ids" ]; then
    fail "no debug-symbols/build-ids in $release_products: build-linux.sh release splits the debug information"
fi
symbols_name="command-engine-debug-symbols-$version-$architecture"
symbols_stage="$work_folder/debug-symbols-archive"
/bin/rm -rf "$symbols_stage"
/bin/mkdir -p "$symbols_stage" || fail "cannot create $symbols_stage"
/bin/cp -a "$release_products/debug-symbols" "$symbols_stage/$symbols_name" || fail "cannot copy $release_products/debug-symbols"
/bin/cp "$release_products/swift-runtime-info" "$symbols_stage/$symbols_name/" || fail "cannot copy $release_products/swift-runtime-info"
/usr/bin/tar -c -z -f "$private_folder/$symbols_name.tar.gz" --owner=0 --group=0 -C "$symbols_stage" "$symbols_name"
status=$?
if [ "$status" -ne 0 ]; then
    fail "cannot make $private_folder/$symbols_name.tar.gz (tar status $status)"
fi

step "Making the AppletBuilder archive"
# make-applet-archive.sh reads the bundle with the bundle's own plister, which loads the Swift runtime
# from the runtime package's folder (bundle_runpath); a build machine has not installed that package,
# so the loader is pointed at the copy in the package just made.
runtime_package_folder="$(/usr/bin/sed -n 's/^bundle_runpath=//p' "$release_products/swift-runtime-info" | /usr/bin/head -n 1)"
if [ -z "$runtime_package_folder" ]; then
    fail "no bundle_runpath in $release_products/swift-runtime-info"
fi
runtime_deb=""
for candidate in "$packages"/command-engine-swift-*.deb; do
    if [ -f "$candidate" ]; then
        runtime_deb="$candidate"
    fi
done
if [ -z "$runtime_deb" ]; then
    fail "no command-engine-swift .deb in $packages"
fi
runtime_unpacked="$work_folder/runtime-package"
/bin/rm -rf "$runtime_unpacked"
/usr/bin/dpkg-deb -x "$runtime_deb" "$runtime_unpacked"
status=$?
if [ "$status" -ne 0 ] || [ ! -d "$runtime_unpacked$runtime_package_folder" ]; then
    fail "cannot unpack $runtime_deb to find $runtime_package_folder in it (dpkg-deb status $status)"
fi
LD_LIBRARY_PATH="$runtime_unpacked$runtime_package_folder" /bin/bash "$applet/Contents/Resources/Linux/make-applet-archive.sh" --packages "$packages" "$applet" "$output"
status=$?
if [ "$status" -ne 0 ]; then
    fail "make-applet-archive.sh failed (status $status)"
fi

for package in "$packages"/* "$plugin_packages"/*; do
    if [ -f "$package" ]; then
        /bin/cp "$package" "$output/" || fail "cannot copy $package into $output"
    fi
done

# --- The C library floor -------------------------------------------------------------------------

step "Checking the C library floor (glibc 2.41, Debian 13)"
unpacked="$work_folder/unpacked"
/bin/rm -rf "$unpacked"
/bin/mkdir -p "$unpacked" || fail "cannot create $unpacked"
for deb in "$output"/*.deb; do
    deb_name="$(/usr/bin/basename "$deb" .deb)"
    /usr/bin/dpkg-deb -x "$deb" "$unpacked/$deb_name"
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "dpkg-deb could not unpack $deb (status $status)"
    fi
done
/bin/bash "$actionui_root/Scripts/check-linux-glibc-floor.sh" 2.41 "$output"/AppletBuilder-*.tar.gz "$unpacked"
status=$?
if [ "$status" -ne 0 ]; then
    fail "a program needs a newer C library than Debian 13's (check-linux-glibc-floor.sh status $status)"
fi

# --- Checksums -----------------------------------------------------------------------------------

step "Writing the checksums"
for folder in "$output" "$private_folder"; do
    (
        CDPATH= cd -P -- "$folder" || exit 1
        /bin/rm -f SHA256SUMS
        for file in *; do
            case "$file" in
                *.sha256|SHA256SUMS) continue ;;
            esac
            /usr/bin/sha256sum "$file" > "$file.sha256" || exit 1
            /bin/cat "$file.sha256" >> SHA256SUMS || exit 1
        done
    )
    status=$?
    if [ "$status" -ne 0 ]; then
        fail "cannot write the checksums in $folder"
    fi
done

step "Done"
/bin/ls -l "$output"
printf 'Kept privately:\n'
/bin/ls -l "$private_folder"
exit 0
