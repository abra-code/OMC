#!/bin/bash
# AppletBuilder.uifiles.template.show - Show the picked element's ActionUI JSON template in a window,
# for the user to copy from. Nothing is put on the clipboard.

source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.errors.sh"

element_name="$OMC_ACTIONUI_VIEW_728_VALUE"

if [ -z "$element_name" ]; then
    exit 0
fi

# A template's name is a file name in Documentation/Elements, never a path
case "$element_name" in
    */*|.*)
        set_value "$UI_EDITED_LABEL_ID" "Template not found: ${element_name}"
        exit 1
        ;;
esac

template_file="${OMC_APP_BUNDLE_PATH}/Contents/Resources/Documentation/Elements/${element_name}.json"

if [ ! -f "$template_file" ]; then
    set_value "$UI_EDITED_LABEL_ID" "Template not found: ${element_name}"
    exit 1
fi

content=$(/bin/cat "$template_file")

# View is a property reference, not an insertable element
if [ "$element_name" = "View" ]; then
    show_reference "These properties are available on all view types.
Copy individual properties as needed.

$content"
    exit 0
fi

# The template's ids are shifted together so its smallest is the next id free in the file being
# edited (one more than the largest there, 1 for a file with none), keeping their gaps: the copy
# can be pasted in as it is, and no id in it is already taken.
id_pattern='"id"[[:space:]]*:[[:space:]]*[0-9][0-9]*'
template_min_id=$(printf '%s\n' "$content" | /usr/bin/grep -o "$id_pattern" | /usr/bin/grep -o '[0-9]*$' | /usr/bin/sort -n | /usr/bin/head -1)
if [ -n "$template_min_id" ]; then
    next_id=1
    edited_max_id=$(printf '%s\n' "${OMC_ACTIONUI_VIEW_702_VALUE}" | /usr/bin/grep -o "$id_pattern" | /usr/bin/grep -o '[0-9]*$' | /usr/bin/sort -n | /usr/bin/tail -1)
    if [ -n "$edited_max_id" ]; then
        next_id=$((edited_max_id + 1))
    fi
    id_offset=$((next_id - template_min_id))
    if [ "$id_offset" -ne 0 ]; then
        shifted=$(printf '%s\n' "$content" | /usr/bin/awk -v offset="$id_offset" -f "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/shift_ids.awk")
        awk_status=$?
        if [ "$awk_status" -ne 0 ] || [ -z "$shifted" ]; then
            set_value "$UI_EDITED_LABEL_ID" "Template ids could not be renumbered: ${element_name}"
            exit 1
        fi
        content="$shifted"
    fi
fi

show_template "$content"
