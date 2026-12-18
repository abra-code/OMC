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
//  - The main thread waiting for a command (WAIT_FOR_TASK_COMPLETION) does not run this context,
//    so that command's own requests are answered only after it ends; its tool gives up first.
//

#include "OMCClipboardServer.h"
#include "OMCClipboardPort.h"
#include "OMCUnixSocketAddress.h"
#include "OMCTestHost.h"
#include "OMCLog.h"
#include <gtk/gtk.h>
#include <glib-unix.h>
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
	while(connection->sent < connection->reply.size())
	{
		// MSG_NOSIGNAL: a tool that exits meanwhile gives EPIPE rather than SIGPIPE killing the applet
		ssize_t n = send(connection->fd, connection->reply.data() + connection->sent, connection->reply.size() - connection->sent, MSG_NOSIGNAL);
		if(n < 0)
		{
			if(errno == EINTR)
				continue;
			if((errno == EAGAIN) || (errno == EWOULDBLOCK))
				return G_SOURCE_CONTINUE; // the rest when the tool has read some
			break;
		}
		connection->sent += (size_t)n;
	}
	Close(connection); // sent, or failed
	return G_SOURCE_REMOVE;
}

// Sends inStatus and inText as the connection's reply, from the default main context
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
	inConnection->watch = g_unix_fd_add(inConnection->fd, (GIOCondition)(G_IO_OUT | G_IO_HUP | G_IO_ERR), ConnectionWritable, inConnection);
	if(inConnection->watch == 0)
		Close(inConnection);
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

void
Handle(Connection *inConnection)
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
		Reply(inConnection, OMC_CLIPBOARD_PORT_DONE, std::string());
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

gboolean
ConnectionReadable(gint inFD, GIOCondition inCondition, gpointer inData)
{
	(void)inFD;
	Connection *connection = static_cast<Connection *>(inData);
	while(connection->have < connection->need)
	{
		ssize_t n = read(connection->fd, connection->request.data() + connection->have, connection->need - connection->have);
		if(n < 0)
		{
			if(errno == EINTR)
				continue;
			if((errno == EAGAIN) || (errno == EWOULDBLOCK))
			{
				if((inCondition & (G_IO_HUP | G_IO_ERR)) != 0)
					break; // ended before its request was complete
				return G_SOURCE_CONTINUE; // the rest when it arrives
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
				return G_SOURCE_REMOVE;
			}
			connection->need = 4 + (size_t)length;
			connection->request.resize(connection->need);
		}
	}
	if(connection->have < connection->need)
	{
		Close(connection); // removes this watch
		return G_SOURCE_REMOVE;
	}
	// A tool that gave up waiting (the applet was busy: WAIT_FOR_TASK_COMPLETION) has hung up and
	// reported a failure: its request is not carried out late
	if((inCondition & (G_IO_HUP | G_IO_ERR)) != 0)
	{
		Close(connection); // removes this watch
		return G_SOURCE_REMOVE;
	}
	// The whole request: no more reading. Handle replaces this watch with the reply's, or closes.
	g_source_remove(connection->watch);
	connection->watch = 0;
	Handle(connection);
	return G_SOURCE_REMOVE;
}

gboolean
ListenerReadable(gint inFD, GIOCondition inCondition, gpointer inData)
{
	(void)inCondition;
	(void)inData;
	for(;;)
	{
		int fd = accept4(inFD, nullptr, nullptr, SOCK_NONBLOCK | SOCK_CLOEXEC);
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
