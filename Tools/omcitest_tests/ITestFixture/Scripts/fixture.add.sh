#!/bin/bash
# What an "add" button of a window gets: the window's own files (none when it opened empty), then
# the chosen ones. Kept in a file, which holds the last run only.
if [ -n "$ITEST_WORK" ]; then
    printf 'add:%s:%s\n' "${OMC_OBJ_PATH}" "${OMC_DLG_CHOOSE_OBJECT_PATH}" > "$ITEST_WORK/add.txt"
fi
