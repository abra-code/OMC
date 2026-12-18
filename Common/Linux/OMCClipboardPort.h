//
//  OMCClipboardPort.h (Linux)
//  Abracode
//
//  The applet's clipboard port: how the pasteboard tool (pasteboard/linux/pasteboard.c) reaches the
//  desktop's clipboard through the running applet. On Wayland only a running application can own
//  the clipboard (it serves the text to whoever pastes), so a command-line tool that exits cannot
//  set it; the applet does it for the tool. Both ends include this header.
//
//  The port is a Unix domain socket in the engine's private per-user folder (OMCEngineTempDir.h),
//  named by the applet's process id, which every handler has as OMC_APP_PROCESS_ID. The applet
//  makes it at startup (Platform/Linux/OMCClipboardServer.cpp) and accepts connections from its own
//  user only. Both ends reach it through the folder's descriptor (OMCUnixSocketAddress.h).
//
//  One request and one reply per connection, each a 4-byte length in this machine's byte order,
//  then that many bytes:
//    request  'S' then the text   own the clipboard with this text ('S' alone empties it)
//             'G'                 the clipboard's text
//    reply    0 then the text     done; the text for 'G' (none when the clipboard holds no text)
//             1 then a message    failed; the message says why, for the tool's stderr
//

#pragma once

#include "OMCEngineTempDir.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

// A request or a reply above this is refused: the clipboard's text is not this large
#define OMC_CLIPBOARD_PORT_MAX_MESSAGE (64u * 1024u * 1024u)

#define OMC_CLIPBOARD_PORT_SET 'S'
#define OMC_CLIPBOARD_PORT_GET 'G'
#define OMC_CLIPBOARD_PORT_DONE 0
#define OMC_CLIPBOARD_PORT_FAILED 1

// The socket's path for the applet with process id inProcessID. inForListener is true for the
// applet's own port, which makes the private folder when there is none; the tool only looks.
// False when there is no private folder or the path does not fit.
static inline bool OMCGetClipboardPortPath(long inProcessID, bool inForListener, char *outPath, size_t inSize)
{
	if((inProcessID <= 0) || (outPath == NULL) || (inSize == 0))
		return false;
	char leafName[64];
	int n = snprintf(leafName, sizeof(leafName), "OMCClipboardPort-%ld", inProcessID);
	if((n < 0) || ((size_t)n >= sizeof(leafName)))
		return false;
	return OMCGetEngineTempFilePath(leafName, inForListener, outPath, inSize);
}
