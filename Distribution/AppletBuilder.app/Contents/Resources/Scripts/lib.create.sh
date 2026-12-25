#!/bin/bash
# lib.create.sh - Create a new applet from a template (or by cloning one)
#
# The build pipeline lives in lib.build.sh; this lib adds the create-only helpers
# and the top-level applet_create_from_template orchestrator. Progress and errors
# go through the reporters from lib.common.sh (ab_log / ab_report): a GUI handler
# overrides them to drive its status field, the agent CLI keeps the stderr defaults.
#
# Codesigning honors the same knobs as the build pipeline:
#   AB_IDENTITY      signing identity (default "-" ad-hoc)
#   AB_NO_CODESIGN   "1" = skip codesigning entirely. For AppletBuilder's own tests of
#                    creations that fail; the agent CLI never sets it. An unsigned
#                    applet does not launch on Apple silicon.

[ -n "$__LIB_CREATE_SH" ] && return 0
__LIB_CREATE_SH=1

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.build.sh"
source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.prefs.sh"

# Update creator code in PkgInfo and Info.plist
applet_set_creator_code() {
    local app_path="$1"
    local creator="$2"

    if [ -z "$creator" ] || [ ${#creator} -ne 4 ]; then
        return 1
    fi

    local pkginfo="$app_path/Contents/PkgInfo"
    if [ -f "$pkginfo" ]; then
        printf 'APPL%s' "$creator" > "$pkginfo"
    fi

    local plist="$app_path/Contents/Info.plist"
    if [ -f "$plist" ]; then
        plist_write "$plist" "CFBundleSignature" "$creator"
    fi
}

# Install runtime binaries (executable + Command.framework) from AppletBuilder
applet_install_binaries() {
    local app_path="$1"
    local app_name="$2"

    local builder_exe="$(applet_executable_folder "$OMC_APP_BUNDLE_PATH")/$(/usr/bin/basename "${OMC_APP_BUNDLE_PATH%.app}")"
    local builder_fw="${OMC_APP_BUNDLE_PATH}/Contents/Frameworks/Command.framework"

    # Copy executable, renamed to match the applet
    local exe_folder="$(applet_executable_folder "$app_path")"
    /bin/mkdir -p "$exe_folder"
    /bin/cp "$builder_exe" "$exe_folder/$app_name"
    /bin/chmod +x "$exe_folder/$app_name"
    # Linux: the applet's install script beside it (lib.build.sh; nothing on macOS)
    update_linux_installer "$app_path"

    # Copy framework if AppletBuilder's is newer or destination doesn't have one
    local dest_fw="$app_path/Contents/Frameworks/Command.framework"
    if [ -d "$builder_fw" ]; then
        local need_copy=0
        if [ ! -d "$dest_fw" ]; then
            need_copy=1
        else
            local src_ver=$("$plister_tool" get value "$(framework_info_plist "$builder_fw")" /CFBundleVersion 2>/dev/null)
            local dst_ver=$("$plister_tool" get value "$(framework_info_plist "$dest_fw")" /CFBundleVersion 2>/dev/null)
            if [ "$src_ver" != "$dst_ver" ]; then
                need_copy=1
            fi
        fi
        if [ "$need_copy" -eq 1 ]; then
            /bin/mkdir -p "$app_path/Contents/Frameworks"
            /bin/rm -rf "$dest_fw"
            /bin/cp -Rp "$builder_fw" "$dest_fw"
        fi
    fi

    # Linux: a clone of an applet built by AppletBuilder 6.0 lists what it needs under the older key,
    # which the install script it just got does not read, and it may never be built before it is used.
    # A failure is logged by the function; the first build halts on it.
    if ! ab_on_macos; then
        update_linux_dependencies "$app_path"
    fi
}

# Install Python runtime from AppletBuilder into target applet
applet_install_python() {
    local app_path="$1"
    local src="${OMC_APP_BUNDLE_PATH}/Contents/Library/Python"
    if [ -d "$src" ]; then
        /bin/mkdir -p "$app_path/Contents/Library"
        /bin/cp -Rp "$src" "$app_path/Contents/Library/Python"
    fi
}

# Remove stale .icns files that don't match the given name
applet_cleanup_icons() {
    local app_path="$1"
    local keep_name="$2"
    local old_icns

    for old_icns in "$app_path/Contents/Resources/"*.icns; do
        [ ! -f "$old_icns" ] && continue
        local old_base=$(/usr/bin/basename "${old_icns%.icns}")
        if [ "$old_base" != "$keep_name" ]; then
            /bin/rm -f "$old_icns"
        fi
    done
}

# Create a new applet from a template (or clone an existing applet).
#
# Args:
#   1 template_path    .applet/.app to copy (for a clone, the source applet)
#   2 applet_name      new applet name (executable + script prefix)
#   3 dest_folder      directory to create <applet_name>.app in
#   4 bundle_id        CFBundleIdentifier; empty → remembered prefix + name
#   5 icon_path        .icon/.icns/image to install; empty → keep template icon
#   6 requires_python  "1"/"true" → embed Python and start from a .py main script
#   7 is_clone         "1" → source is an existing applet (auto-detect Python use)
#
# On success the applet is left at "$dest_folder/$applet_name.app" (the caller
# can compute that path). Returns 0 on success, 1 on any validation/copy failure.
applet_create_from_template() {
    local template_path="$1"
    local applet_name="$2"
    local dest_folder="$3"
    local bundle_id="$4"
    local icon_path="$5"
    local requires_python="$6"
    local is_clone="$7"

    # ── Validation ──
    if [ -z "$applet_name" ]; then
        ab_report "Applet name is required"
        return 1
    fi
    if [ -z "$template_path" ] || [ ! -d "$template_path" ]; then
        ab_report "Template .app not found: $template_path"
        return 1
    fi
    if [ -z "$dest_folder" ] || [ ! -d "$dest_folder" ]; then
        ab_report "Invalid destination folder: $dest_folder"
        return 1
    fi

    local new_app_path="${dest_folder}/${applet_name}.app"
    if [ -e "$new_app_path" ]; then
        ab_report "Already exists: ${applet_name}.app"
        return 1
    fi

    # ── Detect original name from template ──
    local original_name=$(plist_read "$template_path/Contents/Info.plist" CFBundleExecutable)
    if [ -z "$original_name" ]; then
        original_name=$(/usr/bin/basename "${template_path%.app}")
    fi

    # ── Build the applet ──
    ab_log "Creating applet..."

    # Copy and clean
    /bin/cp -Rp "$template_path" "$new_app_path"
    if [ $? -ne 0 ]; then
        ab_report "Failed to copy template"
        return 1
    fi
    /bin/rm -rf "$new_app_path/Contents/_CodeSignature" 2>/dev/null
    if ab_on_macos; then
        /usr/bin/xattr -dr com.apple.quarantine "$new_app_path" 2>/dev/null
    fi

    # A clone of an applet built before 6.0: its Abracode.framework goes, and so does its
    # executable, which links that framework by name. Left in place, the executable would be
    # renamed over the new one below and the clone would keep running on the old engine.
    if [ -d "$new_app_path/Contents/Frameworks/Abracode.framework" ]; then
        /bin/rm -rf "$new_app_path/Contents/Frameworks/Abracode.framework" \
            "$(applet_executable_folder "$new_app_path")/$original_name"
    fi

    # Install runtime binaries
    applet_install_binaries "$new_app_path" "$applet_name"

    # Set creator to '????' (neutral for applets)
    applet_set_creator_code "$new_app_path" "????"

    # Install icon
    if [ -n "$icon_path" ] && [ -e "$icon_path" ]; then
        applet_install_icon "$icon_path" "$new_app_path"
        if [ $? -eq 0 ]; then
            local icon_base=$(/usr/bin/basename "${icon_path%.*}")
            applet_cleanup_icons "$new_app_path" "$icon_base"
        fi
    fi

    # Rename executable (may not exist in templates, but handle clones)
    local new_exe_folder="$(applet_executable_folder "$new_app_path")"
    /bin/mv "$new_exe_folder/$original_name" "$new_exe_folder/$applet_name" 2>/dev/null

    # Full rename pipeline (plist, scripts, credits, URL scheme)
    applet_rename_contents "$new_app_path" "$original_name" "$applet_name"
    if [ $? -ne 0 ]; then
        # The reason was already reported; a second ab_report would overwrite it in the
        # GUI's one-line status field. Remove the copy, which this call created (it did
        # not exist above), rather than leave an applet carrying the template's URL
        # scheme - and so that a retry is not refused with "Already exists".
        /bin/rm -rf "$new_app_path"
        return 1
    fi

    # Update bundle ID and remember prefix
    if [ -z "$bundle_id" ]; then
        local prefix=$(get_bundle_id_prefix)
        bundle_id="${prefix}${applet_name}"
    fi
    applet_set_bundle_id "$new_app_path" "$bundle_id"
    save_bundle_id_prefix "$bundle_id"

    # Install Python if needed
    local needs_python=0
    if [ "$requires_python" = "1" ] || [ "$requires_python" = "true" ]; then
        needs_python=1
        # Replace .sh main script with .py
        local scripts_dir="$new_app_path/Contents/Resources/Scripts"
        local sh_script="$scripts_dir/${applet_name}.main.sh"
        local py_script="$scripts_dir/${applet_name}.main.py"
        if [ -f "$sh_script" ]; then
            /bin/rm -f "$sh_script"
        fi
        if [ ! -f "$py_script" ]; then
            cat > "$py_script" << 'PYEOF'
#!/usr/bin/env python3
print("Hello from Python!")
PYEOF
            chmod +x "$py_script"
        fi
    elif [ "$is_clone" = "1" ]; then
        # For clones, detect Python usage from .py files in the template
        if /usr/bin/find "$new_app_path/Contents/Resources/Scripts" -name '*.py' -print -quit | /usr/bin/grep -q .; then
            needs_python=1
        fi
    fi

    if [ "$needs_python" -eq 1 ]; then
        applet_install_python "$new_app_path"
        # A new applet is signed here and may never be Built before it is first run, so the
        # OMC modules have to land now rather than on the first applet_build. A failure is
        # reported by the function itself and left non-fatal here: the applet is otherwise
        # complete, and the first Build halts on it with the same message.
        update_python_packages "$new_app_path"
    fi

    # Finalize and codesign
    applet_finalize "$new_app_path"
    if [ "$AB_NO_CODESIGN" != "1" ]; then
        local identity="$AB_IDENTITY"
        [ -z "$identity" ] && identity="-"
        applet_codesign "$new_app_path" "$identity" > /dev/null 2>&1
    fi

    return 0
}
