#!/bin/bash
# Display an element's JSON template in an output window, read from a private pasteboard

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.common.sh"

APPLET_BUILDER_TEMPLATE_PB="APPLET_BUILDER_TEMPLATE"

content=$("$pasteboard_tool" "$APPLET_BUILDER_TEMPLATE_PB" get 2>/dev/null)
"$pasteboard_tool" "$APPLET_BUILDER_TEMPLATE_PB" set ""

if [ -n "$content" ]; then
    echo "$content"
fi
