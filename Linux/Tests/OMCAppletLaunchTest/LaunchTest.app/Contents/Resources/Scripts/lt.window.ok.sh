#!/bin/sh
# The window's END_OK_SUBCOMMAND_ID: logs the field's value the engine read from the window, and the
# value of the field in the pane its LoadableView loaded from Pane.json (empty when it did not load)
printf 'window.ok:%s\n' "$OMC_ACTIONUI_VIEW_2_VALUE" >> "$LAUNCHTEST_LOG"
printf 'window.pane:%s\n' "$OMC_ACTIONUI_VIEW_4_VALUE" >> "$LAUNCHTEST_LOG"
