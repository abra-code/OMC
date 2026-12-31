#!/usr/bin/python3
"""Waits for a dialog of an applet with a Cancel button (its file chooser) and presses it, through the accessibility bus.

Usage: cancel-panel.py <process id> [--wait-only]
The button is found by its English name. Needs python3-gi and gir1.2-atspi-2.0, and a chooser in the applet's own process (GDK_DEBUG=no-portals).
Exit status: 0 done, 1 no Cancel button within 15 seconds (or no gi modules), 2 the button could not be pressed.
"""
import sys
import time

import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib


def find_cancel(node, depth=0):
    if node is None or depth > 25:
        return None
    if node.get_role() in (Atspi.Role.PUSH_BUTTON, Atspi.Role.BUTTON) and node.get_name() == "Cancel":
        return node
    for i in range(node.get_child_count()):
        found = find_cancel(node.get_child_at_index(i), depth + 1)
        if found is not None:
            return found
    return None


pid = int(sys.argv[1])
deadline = time.monotonic() + 15
while time.monotonic() < deadline:
    try:
        desktop = Atspi.get_desktop(0)
        for i in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(i)
            if app is None or app.get_process_id() != pid:
                continue
            button = find_cancel(app)
            if button is None:
                continue
            if "--wait-only" in sys.argv:
                sys.exit(0)
            sys.exit(0 if button.do_action(0) else 2)
    except GLib.Error:
        pass  # the applet is still starting
    time.sleep(0.2)
sys.exit(1)
