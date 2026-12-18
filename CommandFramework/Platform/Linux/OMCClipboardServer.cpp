//
//  OMCClipboardServer.cpp (Linux)
//  Abracode
//
//  See OMCClipboardServer.h and Common/Linux/OMCClipboardPort.h (the protocol).
//  - A Unix domain socket in the engine's private folder, served from the default GLib main
//    context: accepted and read without blocking, one request and one reply per connection. Only
//    connections from this user are accepted (SO_PEERCRED), as on the dialogs' ports.
//  - Set: this applet takes the clipboard with the text (gdk_clipboard_set_text) and serves it to
//    whoever pastes while it runs. On Wayland the compositor may refuse an app with no focused
//    window (GNOME does); GDK does not report that, so the reply is "done" either way. A read
//    without focus finds no text there either.
//  - Get: the clipboard's text, read as OMCClipboard.cpp does but without a nested loop: the reply
//    goes out when the read ends, or after 2 seconds with no text, for an owner that never answers.
//  - In an OMC test launch the desktop's clipboard is never used (OMCTestHost.h): the handlers'
//    tool uses the run's own boards, and a request that arrives anyway is refused.
//  - The main thread waiting for a command (WAIT_FOR_TASK_COMPLETION) does not run this context; its
//    passes call OMCServiceClipboardRequests instead, which accepts, reads and replies without it.
//    There a set is done as usual and a get reads only text this applet owns: another app's
//    clipboard comes by a transfer that needs the main context, so that get fails at once.
//

#include "OMCClipboardServer.h"
#include "OMCClipboard.h"
#include "OMCClipboardPort.h"
#include "OMCUnixSocketAddress.h"
#include "OMCTestHost.h"
#include "OMCLog.h"
#include <gtk/gtk.h>
#include <glib-unix.h>
#include <poll.h>
#include <sys/socket.h>
#include <cerrno>
#include <climits>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace
{

const guint kReadTimeoutMilliseconds = 2000;

struct Connection
{
	int					fd { -1 };
	guint				watch { 0 };
	std::vector<char>	request;		// the length, then the request
	size_t				have { 0 };		// bytes read so far
	size_t				need { 4 };		// 4 until the length is known, then 4 + the length
	std::string			reply;			// the length, then the reply, once it is known
	size_t				sent { 0 };
	bool					answered { false };	// a reply is set: a read that ends after its time limit is dropped
	GCancellable *		cancellable { nullptr };	// a clipboard read's, while it runs
	guint				readTimeout { 0 };
};

// One clipboard read: the connection it answers, if that is still open when the read ends
struct PendingRead
{
	std::weak_ptr<Connection> connection;
};

struct Server
{
	int									folderFD { -1 };
	std::string							leaf;
	int									listenFD { -1 };
	guint								listenWatch { 0 };
	std::vector<std::shared_ptr<Connection>>	connections;
};

Server *sServer = nullptr;

void Close(Connection *inConnection);

GdkClipboard *
DesktopClipboard()
{
	if(!gtk_is_initialized())
		return nullptr;
	GdkDisplay *display = gdk_display_get_default();
	return (display != nullptr) ? gdk_display_get_clipboard(display) : nullptr;
}

gboolean ConnectionWritable(gint inFD, GIOCondition inCondition, gpointer inData);

// Sends what the socket takes of the reply now. True while part of it is left: a watch sends the
// rest from the main context, or the next OMCServiceClipboardRequests pass of a wait does. False
// once the connection is closed (all sent, or failed): the caller must not touch it then.
bool
SendPending(Connection *inConnection)
{
	while(inConnection->sent < inConnection->reply.size())
	{
		// MSG_NOSIGNAL: a tool that exits meanwhile gives EPIPE rather than SIGPIPE killing the applet
		ssize_t n = send(inConnection->fd, inConnection->reply.data() + inConnection->sent, inConnection->reply.size() - inConnection->sent, MSG_NOSIGNAL);
		if(n < 0)
		{
			if(errno == EINTR)
				continue;
			if((errno == EAGAIN) || (errno == EWOULDBLOCK))
			{
				// The rest when the tool has read some
				if(inConnection->watch == 0)
					inConnection->watch = g_unix_fd_add(inConnection->fd, (GIOCondition)(G_IO_OUT | G_IO_HUP | G_IO_ERR), ConnectionWritable, inConnection);
				if(inConnection->watch != 0)
					return true;
			}
			break;
		}
		inConnection->sent += (size_t)n;
	}
	Close(inConnection); // sent, or failed
	return false;
}

gboolean
ConnectionWritable(gint inFD, GIOCondition inCondition, gpointer inData)
{
	(void)inFD;
	Connection *connection = static_cast<Connection *>(inData);
	if((inCondition & (G_IO_HUP | G_IO_ERR)) != 0)
	{
		Close(connection); // the tool gave up: removes this watch
		return G_SOURCE_REMOVE;
	}
	return SendPending(connection) ? G_SOURCE_CONTINUE : G_SOURCE_REMOVE; // closed: SendPending removed this watch
}

// Sends inStatus and inText as the connection's reply: what the socket takes at once, the rest later
// (SendPending). Sending at once is what lets a wait's pass answer without the main context.
void
Reply(Connection *inConnection, char inStatus, const std::string &inText)
{
	if(inConnection->watch != 0)
	{
		g_source_remove(inConnection->watch);
		inConnection->watch = 0;
	}
	size_t length = 1 + inText.size();
	if(length > OMC_CLIPBOARD_PORT_MAX_MESSAGE)
	{
		Reply(inConnection, OMC_CLIPBOARD_PORT_FAILED, "the clipboard's text is too large");
		return;
	}
	inConnection->answered = true;
	uint32_t header = (uint32_t)length;
	inConnection->reply.assign(reinterpret_cast<const char *>(&header), 4);
	inConnection->reply.push_back(inStatus);
	inConnection->reply.append(inText);
	inConnection->sent = 0;
	(void)SendPending(inConnection);
}

void
OnTextRead(GObject *inClipboard, GAsyncResult *inResult, gpointer inData)
{
	std::unique_ptr<PendingRead> pending(static_cast<PendingRead *>(inData));
	GError *error = nullptr;
	char *text = gdk_clipboard_read_text_finish(GDK_CLIPBOARD(inClipboard), inResult, &error);
	std::string value;
	if(text != nullptr)
	{
		value = text;
		g_free(text);
	}
	bool canceled = (error != nullptr) && g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED);
	if((error != nullptr) && !canceled)
		OMCLogMessage("the clipboard could not be read for the pasteboard tool: %s", error->message);
	if(error != nullptr)
		g_error_free(error);

	std::shared_ptr<Connection> connection = pending->connection.lock();
	if((connection == nullptr) || canceled || connection->answered) // closed, or the time limit answered already
		return;
	if(connection->readTimeout != 0)
	{
		g_source_remove(connection->readTimeout);
		connection->readTimeout = 0;
	}
	if(connection->cancellable != nullptr)
	{
		g_object_unref(connection->cancellable);
		connection->cancellable = nullptr;
	}
	// No text (empty, or not text, or no answer) is an empty clipboard, as on macOS
	Reply(connection.get(), OMC_CLIPBOARD_PORT_DONE, value);
}

gboolean
ReadTimedOut(gpointer inData)
{
	Connection *connection = static_cast<Connection *>(inData);
	connection->readTimeout = 0;
	if(connection->cancellable != nullptr)
	{
		// Detached first: the read's callback, if it ran inside the cancel, must find no cancellable to release
		GCancellable *cancellable = connection->cancellable;
		connection->cancellable = nullptr;
		g_cancellable_cancel(cancellable); // its callback comes later and finds it answered
		g_object_unref(cancellable);
	}
	OMCLogMessage("the clipboard could not be read for the pasteboard tool: no answer in %u ms", kReadTimeoutMilliseconds);
	Reply(connection, OMC_CLIPBOARD_PORT_DONE, std::string());
	return G_SOURCE_REMOVE;
}

std::shared_ptr<Connection>
FindShared(Connection *inConnection)
{
	if(sServer != nullptr)
	{
		for(std::shared_ptr<Connection> &connection : sServer->connections)
		{
			if(connection.get() == inConnection)
				return connection;
		}
	}
	return nullptr;
}

// The text of a clipboard this applet owns, from its own content, with no transfer: a read that a
// wait's pass can make. False when the applet does not own the clipboard.
bool
CopyLocalText(GdkClipboard *inClipboard, std::string &outText)
{
	outText.clear();
	if(!gdk_clipboard_is_local(inClipboard))
		return false;
	GdkContentProvider *content = gdk_clipboard_get_content(inClipboard);
	if(content == nullptr)
		return true; // emptied by this applet
	GValue value = G_VALUE_INIT;
	g_value_init(&value, G_TYPE_STRING);
	if(gdk_content_provider_get_value(content, &value, nullptr))
	{
		const char *text = g_value_get_string(&value);
		if(text != nullptr)
			outText = text;
	}
	g_value_unset(&value);
	return true; // owned but not text: no text, as on macOS
}

// inInWait: called from a wait's pass (OMCServiceClipboardRequests), where the main context does not
// run, so nothing may wait for it
void
Handle(Connection *inConnection, bool inInWait)
{
	char operation = inConnection->request[4];
	GdkClipboard *clipboard = DesktopClipboard();
	if(OMCTestHostIsActive())
	{
		Reply(inConnection, OMC_CLIPBOARD_PORT_FAILED, "an OMC test launch does not use the desktop's clipboard");
		return;
	}
	if(clipboard == nullptr)
	{
		Reply(inConnection, OMC_CLIPBOARD_PORT_FAILED, "the applet has no display, so no clipboard");
		return;
	}

	if(operation == OMC_CLIPBOARD_PORT_SET)
	{
		std::string text(inConnection->request.data() + 5, inConnection->request.size() - 5);
		if(text.empty())
		{
			gdk_clipboard_set_content(clipboard, nullptr); // empties it, as an empty string does on macOS
		}
		else if((text.find('\0') != std::string::npos) || !g_utf8_validate(text.data(), (gssize)text.size(), nullptr))
		{
			Reply(inConnection, OMC_CLIPBOARD_PORT_FAILED, "the clipboard takes UTF-8 text only");
			return;
		}
		else
		{
			gdk_clipboard_set_text(clipboard, text.c_str());
		}
		// Sent to the desktop now: in a wait's pass the main context would not send it until the wait ends
		gdk_display_flush(gdk_clipboard_get_display(clipboard));
		Reply(inConnection, OMC_CLIPBOARD_PORT_DONE, std::string());
	}
	else if((operation == OMC_CLIPBOARD_PORT_GET) && inInWait)
	{
		// Another app's clipboard comes by a transfer that needs the main context, which a wait does
		// not run: refused at once rather than left to the tool's time limit
		std::string text;
		if(CopyLocalText(clipboard, text))
			Reply(inConnection, OMC_CLIPBOARD_PORT_DONE, text);
		else
			Reply(inConnection, OMC_CLIPBOARD_PORT_FAILED, "a command the applet waits for (WAIT_FOR_TASK_COMPLETION) can read only the text its applet put on the clipboard");
	}
	else if(operation == OMC_CLIPBOARD_PORT_GET)
	{
		std::shared_ptr<Connection> shared = FindShared(inConnection);
		if(shared == nullptr)
			return;
		inConnection->cancellable = g_cancellable_new();
		inConnection->readTimeout = g_timeout_add(kReadTimeoutMilliseconds, ReadTimedOut, inConnection);
		PendingRead *pending = new PendingRead;
		pending->connection = shared;
		gdk_clipboard_read_text_async(clipboard, inConnection->cancellable, OnTextRead, pending);
	}
	else
	{
		Reply(inConnection, OMC_CLIPBOARD_PORT_FAILED, "unknown clipboard request");
	}
}

// Whether the tool has hung up (or the connection failed): it has reported a failure already
bool
PeerHungUp(int inFD)
{
	struct pollfd poller = { inFD, POLLIN, 0 };
	int ready = poll(&poller, 1, 0);
	return (ready > 0) && ((poller.revents & (POLLHUP | POLLERR)) != 0);
}

// Reads what has arrived of the request, and handles it once it is whole. True while more is to
// come (the connection's read watch stays); false once that watch is gone: the request was handled
// (its reply sent or on its way) or the connection closed, and the caller must not touch it then.
bool
ReadRequest(Connection *inConnection, bool inInWait)
{
	Connection *connection = inConnection;
	while(connection->have < connection->need)
	{
		ssize_t n = read(connection->fd, connection->request.data() + connection->have, connection->need - connection->have);
		if(n < 0)
		{
			if(errno == EINTR)
				continue;
			if((errno == EAGAIN) || (errno == EWOULDBLOCK))
			{
				if(PeerHungUp(connection->fd))
					break; // ended before its request was complete
				return true; // the rest when it arrives
			}
			break;
		}
		if(n == 0)
			break; // ended before its request was complete
		connection->have += (size_t)n;
		if((connection->have == 4) && (connection->need == 4))
		{
			uint32_t length = 0;
			memcpy(&length, connection->request.data(), 4);
			if((length == 0) || (length > OMC_CLIPBOARD_PORT_MAX_MESSAGE))
			{
				Close(connection); // not one of ours (have == need here, so the check below would not catch it)
				return false;
			}
			connection->need = 4 + (size_t)length;
			connection->request.resize(connection->need);
		}
	}
	if(connection->have < connection->need)
	{
		Close(connection); // removes the read watch
		return false;
	}
	// A tool that gave up waiting (the applet was busy) has hung up and reported a failure: its
	// request is not carried out late
	if(PeerHungUp(connection->fd))
	{
		Close(connection); // removes the read watch
		return false;
	}
	// The whole request: no more reading. Handle replies (and closes once sent), or starts a read.
	g_source_remove(connection->watch);
	connection->watch = 0;
	Handle(connection, inInWait);
	return false;
}

gboolean
ConnectionReadable(gint inFD, GIOCondition inCondition, gpointer inData)
{
	(void)inFD;
	(void)inCondition;
	// ReadRequest removes this watch itself when it returns false
	return ReadRequest(static_cast<Connection *>(inData), false /*in wait*/) ? G_SOURCE_CONTINUE : G_SOURCE_REMOVE;
}

// Accepts every connection waiting, from this user only
void
AcceptAll()
{
	if((sServer == nullptr) || (sServer->listenFD < 0))
		return;
	for(;;)
	{
		int fd = accept4(sServer->listenFD, nullptr, nullptr, SOCK_NONBLOCK | SOCK_CLOEXEC);
		if(fd < 0)
		{
			if(errno == EINTR)
				continue;
			break; // EAGAIN: nothing more waiting
		}
		struct ucred peer;
		socklen_t peerSize = sizeof(peer);
		if((sServer == nullptr) || (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &peerSize) != 0) || (peer.uid != getuid()))
		{
			close(fd);
			continue;
		}
		std::shared_ptr<Connection> connection = std::make_shared<Connection>();
		connection->fd = fd;
		connection->request.resize(4);
		connection->watch = g_unix_fd_add(fd, (GIOCondition)(G_IO_IN | G_IO_HUP | G_IO_ERR), ConnectionReadable, connection.get());
		if(connection->watch == 0)
		{
			close(fd);
			continue;
		}
		sServer->connections.push_back(connection);
	}
}

gboolean
ListenerReadable(gint inFD, GIOCondition inCondition, gpointer inData)
{
	(void)inFD;
	(void)inCondition;
	(void)inData;
	AcceptAll();
	return G_SOURCE_CONTINUE; // OMCStopClipboardServer removes this watch
}

// Ends a connection: its watch, its read and timer, its descriptor, and its place in the list. The
// caller must not touch inConnection afterwards.
void
Close(Connection *inConnection)
{
	if(inConnection->watch != 0)
	{
		g_source_remove(inConnection->watch);
		inConnection->watch = 0;
	}
	if(inConnection->readTimeout != 0)
	{
		g_source_remove(inConnection->readTimeout);
		inConnection->readTimeout = 0;
	}
	if(inConnection->cancellable != nullptr)
	{
		GCancellable *cancellable = inConnection->cancellable; // detached first, as in ReadTimedOut
		inConnection->cancellable = nullptr;
		g_cancellable_cancel(cancellable);
		g_object_unref(cancellable);
	}
	if(inConnection->fd >= 0)
	{
		close(inConnection->fd);
		inConnection->fd = -1;
	}
	if(sServer == nullptr)
		return;
	std::vector<std::shared_ptr<Connection>> &connections = sServer->connections;
	for(auto it = connections.begin(); it != connections.end(); ++it)
	{
		if(it->get() == inConnection)
		{
			connections.erase(it); // may free inConnection
			break;
		}
	}
}

} // namespace

bool
OMCStartClipboardServer()
{
	if(sServer != nullptr)
		return true;
	char socketPath[PATH_MAX];
	if(!OMCGetClipboardPortPath((long)getpid(), true /*listener*/, socketPath, sizeof(socketPath)))
	{
		OMCLogMessage("clipboard port: no private folder for it");
		return false;
	}
	std::unique_ptr<Server> server(new Server);
	struct sockaddr_un address;
	const char *leaf = nullptr;
	server->folderFD = OMCMakeUnixSocketAddress(socketPath, &address, &leaf);
	if(server->folderFD < 0)
	{
		OMCLogMessage("clipboard port: cannot use the folder of %s (errno %d)", socketPath, errno);
		return false;
	}
	server->leaf = leaf;
	server->listenFD = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	if(server->listenFD < 0)
	{
		OMCLogMessage("clipboard port: cannot make a socket (errno %d)", errno);
		close(server->folderFD);
		return false;
	}
	// A socket file left by an applet that crashed with this process id makes the bind fail; the
	// folder is this user's private one, so whatever is there is a stale port of ours
	(void)unlinkat(server->folderFD, server->leaf.c_str(), 0);
	if((bind(server->listenFD, (struct sockaddr *)&address, sizeof(address)) != 0) || (listen(server->listenFD, 16) != 0))
	{
		OMCLogMessage("clipboard port: cannot listen on %s (errno %d)", socketPath, errno);
		close(server->listenFD);
		close(server->folderFD);
		return false;
	}
	server->listenWatch = g_unix_fd_add(server->listenFD, G_IO_IN, ListenerReadable, nullptr);
	if(server->listenWatch == 0)
	{
		(void)unlinkat(server->folderFD, server->leaf.c_str(), 0);
		close(server->listenFD);
		close(server->folderFD);
		return false;
	}
	sServer = server.release();
	return true;
}

void
OMCStopClipboardServer()
{
	if(sServer == nullptr)
		return;
	// Each Close takes its connection off the list
	while(!sServer->connections.empty())
		Close(sServer->connections.back().get());
	if(sServer->listenWatch != 0)
		g_source_remove(sServer->listenWatch);
	if(sServer->listenFD >= 0)
		close(sServer->listenFD);
	if(sServer->folderFD >= 0)
	{
		(void)unlinkat(sServer->folderFD, sServer->leaf.c_str(), 0);
		close(sServer->folderFD);
	}
	delete sServer;
	sServer = nullptr;
}

void
OMCServiceClipboardRequests()
{
	if(sServer == nullptr)
		return;
	AcceptAll();
	// A copy: a connection that closes leaves the list, and stays alive until this pass is done
	std::vector<std::shared_ptr<Connection>> connections = sServer->connections;
	for(std::shared_ptr<Connection> &connection : connections)
	{
		if(connection->fd < 0)
			continue; // closed earlier in this pass
		if(connection->answered)
			(void)SendPending(connection.get()); // the rest of a reply the socket did not take at once
		else if(connection->cancellable == nullptr)
			(void)ReadRequest(connection.get(), true /*in wait*/);
		// Otherwise a read started before the wait: it ends, or times out, once the wait is over
	}
}
