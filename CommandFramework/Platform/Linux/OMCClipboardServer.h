//
//  OMCClipboardServer.h (Linux)
//  Abracode
//
//  The applet's clipboard port (Common/Linux/OMCClipboardPort.h): the pasteboard tool's "general"
//  requests, answered with the desktop's clipboard. Linux only; main thread only.
//

#pragma once

// Makes the port for this process and serves it from the default GLib main context. Called once GTK
// is initialized (the applet's startup). False, logged, when it cannot be made: the tool then says
// no applet answers.
bool OMCStartClipboardServer();

// Closes the port and every open connection, and removes the socket file. At the applet's shutdown.
void OMCStopClipboardServer();
