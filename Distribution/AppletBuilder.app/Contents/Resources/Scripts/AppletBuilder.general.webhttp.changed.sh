#!/bin/bash
# AppletBuilder.general.webhttp.changed - Save the "Allow plain http pages in web views" checkbox
#
# The checkbox is the App Transport Security exception NSAllowsArbitraryLoadsInWebContent in
# the applet's Info.plist. A new applet has none, so its web views refuse plain http pages,
# which anyone on the network path can read and rewrite (pages served by the same Mac still
# load). An applet that has to show an http page turns the checkbox on.

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.plist.sh"

project_path=$(load_project_path)
plist="$project_path/Contents/Info.plist"

if [ -z "$project_path" ] || [ ! -f "$plist" ]; then
    exit 0
fi

# Only a clear answer changes the file: a value that did not arrive must not take the
# exception out of an applet that needs it
case "${OMC_ACTIONUI_VIEW_310_VALUE}" in
    1|true) wanted="true" ;;
    0|false) wanted="false" ;;
    *) exit 0 ;;
esac

current="$(info_plist_web_http "$plist")"
if [ "$wanted" = "$current" ]; then
    exit 0
fi

known_hash="$(pb_get "$PB_PLIST_HASH")"
hash_before="$(file_hash "$plist")"

plist_edit "$plist" set_web_http "$wanted"
edit_status=$?
if [ "$edit_status" -ne 0 ]; then
    set_value "$GEN_WEB_HTTP_ID" "$current"
    set_value "$GEN_STATUS_ID" "The web view setting could not be saved to Info.plist"
    exit 1
fi

# The window's own change, not one made outside it (project.activated compares this). When the
# file already differed from what the pane shows, the hash stays, so that change is still found.
if [ "$known_hash" = "$hash_before" ]; then
    pb_set "$PB_PLIST_HASH" "$(file_hash "$plist")"
fi

if [ "$wanted" = "true" ]; then
    set_value "$GEN_STATUS_ID" "Web views may load plain http pages"
else
    set_value "$GEN_STATUS_ID" "Web views refuse plain http pages"
fi
