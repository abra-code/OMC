//
//  pasteboard.c (Linux)
//  Abracode
//
//  pasteboard - set or get a named pasteboard string: the macOS tool's command line (pasteboard/
//  pasteboard/main.m), for the applets' scripts on Linux. It is in Command.framework's Support folder
//  ($OMC_OMC_SUPPORT_PATH/pasteboard), so every applet has it.
//
//    pasteboard <name> put|set [<string>]   store <string>, or stdin when there is none
//    pasteboard <name> get                  print the stored string, as stored
//
//  A named pasteboard is a file in a private folder of the user's: $XDG_RUNTIME_DIR/omc-pasteboards
//  (a per-user folder that lives as long as the login session, as macOS's pasteboard server does),
//  or ${TMPDIR:-/tmp}/omc-pasteboards-<uid> when XDG_RUNTIME_DIR is not set; OMC_PASTEBOARD_PATH, a
//  folder, takes their place (omcitest sets it to the run's own folder, so a test's pasteboards go
//  with the run). Applets use named pasteboards to keep state between handlers and to pass strings
//  between processes. The folder and the file names are the ones the earlier shell version of this
//  tool used, so applets built with either share their boards.
//
//  The "general" pasteboard is the desktop's clipboard. A command-line tool cannot keep the
//  clipboard on Wayland after it exits (the application that set it must serve it to whoever
//  pastes), so the tool asks the running applet, through its clipboard port (OMCClipboardPort.h),
//  named by OMC_APP_PROCESS_ID, which every handler has. With no applet to ask (a script run from a
//  terminal) "general" fails with a message, status 1. Linux has no "find" pasteboard: "find" is a
//  named pasteboard here.
//
//  Semantics, as the macOS tool (and omctest's file-backed stub, which pins them):
//    put|set <string>  store the argument, with no newline added
//    put|set           store stdin verbatim, trailing newline and all
//    get               print the value raw; a board never written prints nothing, status 0
//    an empty string   empties the board
//    anything else     a message on stderr, status 255: an unknown operation, a name with no
//                      operation, no arguments at all
//  Arguments past the value are ignored.
//
//  OMC_TEST_PASTEBOARD_PREFIX, set by the engine for the handlers of an OMC test launch: every
//  pasteboard, general and find included, is the named board "<prefix>.<name>", so a test never
//  reads or writes the user's boards or clipboard. It must be 1 to 100 characters of
//  A-Z a-z 0-9 . _ - (status 255 otherwise, and nothing is read or written).
//
//  Differences from macOS: a name that merely starts with "general" ("generalNotes") is a named
//  pasteboard here; on macOS it is the general pasteboard.
//

#ifndef _GNU_SOURCE
#define _GNU_SOURCE // O_PATH (OMCUnixSocketAddress.h)
#endif
#include "OMCClipboardPort.h"
#include "OMCUnixSocketAddress.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/types.h>
#include <unistd.h>

enum
{
	kStatusDone = 0,
	kStatusFailed = 1,
	kStatusUsage = 255
};

// A name of these characters only, this long or shorter, is a board's file name as it is
enum { kPlainNameMaxLength = 96 };

// How long the tool waits for the applet: it may be busy for a moment (a window being built), and
// it waits up to 2 seconds itself for another app that owns the clipboard. A command that keeps the
// applet waiting for it (WAIT_FOR_TASK_COMPLETION) is not answered until it ends: the tool gives up.
enum { kSendTimeoutSeconds = 5, kReplyTimeoutSeconds = 10 };

typedef struct
{
	char *bytes;
	size_t length;
	size_t capacity;
} Buffer;

static void
PrintUsage(void)
{
	fprintf(stderr, "USAGE\n\tpasteboard \"Pasteboard Name\" put[set]|get \"String To Set\"\n");
}

static bool
BufferAppend(Buffer *ioBuffer, const char *inBytes, size_t inLength)
{
	if(inLength > (SIZE_MAX - 1 - ioBuffer->length))
		return false;
	size_t needed = ioBuffer->length + inLength + 1;
	if(needed > ioBuffer->capacity)
	{
		size_t capacity = (ioBuffer->capacity > 0) ? ioBuffer->capacity : 4096;
		while(capacity < needed)
		{
			if(capacity > (SIZE_MAX / 2))
			{
				capacity = needed;
				break;
			}
			capacity *= 2;
		}
		char *bytes = (char *)realloc(ioBuffer->bytes, capacity);
		if(bytes == NULL)
			return false;
		ioBuffer->bytes = bytes;
		ioBuffer->capacity = capacity;
	}
	if(inLength > 0)
		memcpy(ioBuffer->bytes + ioBuffer->length, inBytes, inLength);
	ioBuffer->length += inLength;
	ioBuffer->bytes[ioBuffer->length] = '\0';
	return true;
}

// Reads inFD to its end into ioBuffer, refusing more than inLimit bytes. False on a read error or
// too much input (errno EFBIG).
static bool
ReadToEnd(int inFD, Buffer *ioBuffer, size_t inLimit)
{
	char chunk[65536];
	for(;;)
	{
		ssize_t n = read(inFD, chunk, sizeof(chunk));
		if(n < 0)
		{
			if(errno == EINTR)
				continue;
			return false;
		}
		if(n == 0)
			return true;
		if((size_t)n > (inLimit - ioBuffer->length))
		{
			errno = EFBIG;
			return false;
		}
		if(!BufferAppend(ioBuffer, chunk, (size_t)n))
		{
			errno = ENOMEM;
			return false;
		}
	}
}

static bool
WriteAll(int inFD, const char *inBytes, size_t inLength)
{
	size_t written = 0;
	while(written < inLength)
	{
		ssize_t n = write(inFD, inBytes + written, inLength - written);
		if(n < 0)
		{
			if(errno == EINTR)
				continue;
			return false;
		}
		written += (size_t)n;
	}
	return true;
}

static bool
IsNameCharacter(unsigned char inCharacter)
{
	return ((inCharacter >= 'A') && (inCharacter <= 'Z')) || ((inCharacter >= 'a') && (inCharacter <= 'z')) ||
			((inCharacter >= '0') && (inCharacter <= '9')) || (inCharacter == '.') || (inCharacter == '_') || (inCharacter == '-');
}

// The checksum POSIX cksum prints for these bytes (CRC-32, polynomial 0x04C11DB7, most significant
// bit first, the length appended): the shell version named a board's file with it
static uint32_t
PosixChecksum(const unsigned char *inBytes, size_t inLength)
{
	uint32_t table[256];
	for(uint32_t i = 0; i < 256; i++)
	{
		uint32_t value = i << 24;
		for(int bit = 0; bit < 8; bit++)
			value = (value & 0x80000000u) ? ((value << 1) ^ 0x04C11DB7u) : (value << 1);
		table[i] = value;
	}
	uint32_t crc = 0;
	for(size_t i = 0; i < inLength; i++)
		crc = (crc << 8) ^ table[((crc >> 24) ^ inBytes[i]) & 0xFFu];
	for(size_t length = inLength; length != 0; length >>= 8)
		crc = (crc << 8) ^ table[((crc >> 24) ^ (length & 0xFFu)) & 0xFFu];
	return ~crc;
}

// OMC_TEST_PASTEBOARD_PREFIX: 1 when it is set and usable (*outPrefix is it), 0 when it is not
// set, -1 (with the reason on stderr) when it is set but unusable
static int
TestPrefix(const char **outPrefix)
{
	*outPrefix = NULL;
	const char *prefix = getenv("OMC_TEST_PASTEBOARD_PREFIX");
	if(prefix == NULL)
		return 0;
	size_t length = strlen(prefix);
	bool usable = (length > 0) && (length <= 100);
	for(size_t i = 0; usable && (i < length); i++)
		usable = IsNameCharacter((unsigned char)prefix[i]);
	if(!usable)
	{
		fprintf(stderr, "pasteboard: OMC_TEST_PASTEBOARD_PREFIX must be 1 to 100 characters of A-Z a-z 0-9 . _ -\n");
		return -1;
	}
	*outPrefix = prefix;
	return 1;
}

// The private folder of the boards: made with mode 700 when there is none; one that is already
// there must be a real folder (not a link) owned by this user, or another user could have made it
// first to read the boards. False, with the reason on stderr, when it cannot be used.
static bool
GetBoardFolder(char *outFolder, size_t inSize)
{
	const char *override = getenv("OMC_PASTEBOARD_PATH");
	const char *runtimeFolder = getenv("XDG_RUNTIME_DIR");
	struct stat info;
	int n;
	if((override != NULL) && (override[0] != '\0'))
	{
		size_t length = strlen(override);
		if(override[length - 1] == '/') // one trailing slash, as the shell version's ${OMC_PASTEBOARD_PATH%/}
			length--;
		n = snprintf(outFolder, inSize, "%.*s", (int)length, override);
	}
	else if((runtimeFolder != NULL) && (runtimeFolder[0] != '\0') && (stat(runtimeFolder, &info) == 0) && S_ISDIR(info.st_mode))
	{
		n = snprintf(outFolder, inSize, "%s/omc-pasteboards", runtimeFolder);
	}
	else
	{
		const char *tempFolder = getenv("TMPDIR");
		if((tempFolder == NULL) || (tempFolder[0] == '\0'))
			tempFolder = "/tmp";
		size_t length = strlen(tempFolder);
		if(tempFolder[length - 1] == '/')
			length--;
		n = snprintf(outFolder, inSize, "%.*s/omc-pasteboards-%lu", (int)length, tempFolder, (unsigned long)getuid());
	}
	if((n < 0) || ((size_t)n >= inSize))
	{
		fprintf(stderr, "pasteboard: the pasteboards' folder path is too long\n");
		return false;
	}

	if((stat(outFolder, &info) != 0) || !S_ISDIR(info.st_mode))
	{
		if(mkdir(outFolder, 0700) == 0)
			(void)chmod(outFolder, 0700); // mode 700 whatever the umask, as mkdir -m 700
	}
	if((lstat(outFolder, &info) != 0) || !S_ISDIR(info.st_mode) || (info.st_uid != geteuid()))
	{
		fprintf(stderr, "pasteboard: %s is not a folder of this user's; refusing to use it\n", outFolder);
		return false;
	}
	return true;
}

// A name is an arbitrary string, so it is mapped to a file name rather than trusted: a name of
// [A-Za-z0-9._-] only, 96 characters or fewer, is used as it is with ".plain" appended; any other
// name has every other byte made "_", is cut to 96 bytes, and gets "." and the POSIX checksum of
// the original appended, so two names that map alike still get two files, and "/", ".." or a
// newline cannot leave the folder. The two forms cannot meet: a mapped name ends in "." and digits.
static bool
GetBoardFile(const char *inFolder, const char *inName, char *outFile, size_t inSize)
{
	size_t length = strlen(inName);
	bool plain = (length <= kPlainNameMaxLength);
	for(size_t i = 0; plain && (i < length); i++)
		plain = IsNameCharacter((unsigned char)inName[i]);
	int n;
	if(plain)
	{
		n = snprintf(outFile, inSize, "%s/%s.plain", inFolder, inName);
	}
	else
	{
		char safeName[kPlainNameMaxLength + 1];
		size_t safeLength = (length < kPlainNameMaxLength) ? length : kPlainNameMaxLength;
		for(size_t i = 0; i < safeLength; i++)
			safeName[i] = IsNameCharacter((unsigned char)inName[i]) ? inName[i] : '_';
		safeName[safeLength] = '\0';
		uint32_t checksum = PosixChecksum((const unsigned char *)inName, length);
		n = snprintf(outFile, inSize, "%s/%s.%lu", inFolder, safeName, (unsigned long)checksum);
	}
	if((n < 0) || ((size_t)n >= inSize))
	{
		fprintf(stderr, "pasteboard: the pasteboard's file path is too long\n");
		return false;
	}
	return true;
}

// Stores the value in the board's file: written beside it and renamed over it, so a reader never
// sees half a value and two writers leave one whole value
static int
PutBoard(const char *inFile, const char *inValue)
{
	char tempFile[PATH_MAX];
	int n = snprintf(tempFile, sizeof(tempFile), "%s.%ld.tmp", inFile, (long)getpid());
	if((n < 0) || ((size_t)n >= sizeof(tempFile)))
	{
		fprintf(stderr, "pasteboard: cannot write %s\n", inFile);
		return kStatusFailed;
	}
	int fd = open(tempFile, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
	if(fd < 0)
	{
		fprintf(stderr, "pasteboard: cannot write %s (%s)\n", inFile, strerror(errno));
		return kStatusFailed;
	}
	bool written;
	if(inValue != NULL)
	{
		written = WriteAll(fd, inValue, strlen(inValue));
	}
	else
	{
		// Copied as it arrives: a named board has no size limit, as in the shell version
		written = true;
		char chunk[65536];
		for(;;)
		{
			ssize_t got = read(STDIN_FILENO, chunk, sizeof(chunk));
			if(got < 0)
			{
				if(errno == EINTR)
					continue;
				written = false;
				break;
			}
			if(got == 0)
				break;
			if(!WriteAll(fd, chunk, (size_t)got))
			{
				written = false;
				break;
			}
		}
	}
	int writeErrno = errno;
	int closed = close(fd);
	if(closed != 0)
		writeErrno = errno;
	if(!written || (closed != 0) || (rename(tempFile, inFile) != 0))
	{
		if(written && (closed == 0))
			writeErrno = errno;
		(void)unlink(tempFile);
		fprintf(stderr, "pasteboard: cannot write %s (%s)\n", inFile, strerror(writeErrno));
		return kStatusFailed;
	}
	return kStatusDone;
}

// Prints the board's value; a board never written (no file) prints nothing
static int
GetBoard(const char *inFile)
{
	// O_NONBLOCK: a FIFO at a board's name is not waited on; it is not a board (below), as the shell
	// version's -f test had it. A regular file ignores the flag.
	int fd = open(inFile, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	if(fd < 0)
	{
		if(errno == ENOENT)
			return kStatusDone;
		fprintf(stderr, "pasteboard: cannot read %s (%s)\n", inFile, strerror(errno));
		return kStatusFailed;
	}
	struct stat info;
	if((fstat(fd, &info) != 0) || !S_ISREG(info.st_mode))
	{
		close(fd);
		return kStatusDone; // not a board's file: nothing was stored there
	}
	char chunk[65536];
	int status = kStatusDone;
	for(;;)
	{
		ssize_t got = read(fd, chunk, sizeof(chunk));
		if(got < 0)
		{
			if(errno == EINTR)
				continue;
			fprintf(stderr, "pasteboard: cannot read %s (%s)\n", inFile, strerror(errno));
			status = kStatusFailed;
			break;
		}
		if(got == 0)
			break;
		if(!WriteAll(STDOUT_FILENO, chunk, (size_t)got))
		{
			status = kStatusFailed;
			break;
		}
	}
	close(fd);
	return status;
}

static bool
SendAll(int inFD, const char *inBytes, size_t inLength)
{
	size_t sent = 0;
	while(sent < inLength)
	{
		// MSG_NOSIGNAL: an applet that quits meanwhile gives EPIPE here rather than SIGPIPE killing the tool
		ssize_t n = send(inFD, inBytes + sent, inLength - sent, MSG_NOSIGNAL);
		if(n < 0)
		{
			if(errno == EINTR)
				continue;
			return false;
		}
		sent += (size_t)n;
	}
	return true;
}

static bool
ReceiveAll(int inFD, char *outBytes, size_t inLength)
{
	size_t received = 0;
	while(received < inLength)
	{
		ssize_t n = recv(inFD, outBytes + received, inLength - received, 0);
		if(n < 0)
		{
			if(errno == EINTR)
				continue;
			return false;
		}
		if(n == 0)
		{
			errno = ECONNRESET; // the applet closed before its whole reply
			return false;
		}
		received += (size_t)n;
	}
	return true;
}

// The applet that runs this command: OMC_APP_PROCESS_ID, a positive number. 0 when there is none.
static long
AppletProcessID(void)
{
	const char *text = getenv("OMC_APP_PROCESS_ID");
	if((text == NULL) || (text[0] == '\0') || (strlen(text) > 10))
		return 0;
	for(const char *c = text; *c != '\0'; c++)
	{
		if((*c < '0') || (*c > '9'))
			return 0;
	}
	long processID = strtol(text, NULL, 10);
	return (processID > 0) ? processID : 0;
}

// The "general" pasteboard: the desktop's clipboard, through the running applet's clipboard port
static int
UseClipboard(bool inSet, const char *inValue)
{
	long processID = AppletProcessID();
	if(processID == 0)
	{
		fprintf(stderr, "pasteboard: the \"general\" pasteboard (the clipboard) is reached through the running applet, from a command it runs; OMC_APP_PROCESS_ID is not set\n");
		return kStatusFailed;
	}

	Buffer request = { NULL, 0, 0 };
	char operation = inSet ? OMC_CLIPBOARD_PORT_SET : OMC_CLIPBOARD_PORT_GET;
	bool built = BufferAppend(&request, "\0\0\0\0", 4) && BufferAppend(&request, &operation, 1);
	if(built && inSet)
	{
		if(inValue != NULL)
		{
			size_t length = strlen(inValue);
			if(length > (OMC_CLIPBOARD_PORT_MAX_MESSAGE - 1))
			{
				fprintf(stderr, "pasteboard: the text is too large for the clipboard\n");
				free(request.bytes);
				return kStatusFailed;
			}
			built = BufferAppend(&request, inValue, length);
		}
		else if(!ReadToEnd(STDIN_FILENO, &request, 4 + (size_t)OMC_CLIPBOARD_PORT_MAX_MESSAGE))
		{
			fprintf(stderr, "pasteboard: cannot read the text from stdin (%s)\n", (errno == EFBIG) ? "too large for the clipboard" : strerror(errno));
			free(request.bytes);
			return kStatusFailed;
		}
	}
	if(!built)
	{
		fprintf(stderr, "pasteboard: out of memory\n");
		free(request.bytes);
		return kStatusFailed;
	}
	uint32_t requestLength = (uint32_t)(request.length - 4);
	memcpy(request.bytes, &requestLength, 4);

	char portPath[PATH_MAX];
	struct sockaddr_un address;
	int folderFD = -1;
	if(OMCGetClipboardPortPath(processID, false, portPath, sizeof(portPath)))
		folderFD = OMCMakeUnixSocketAddress(portPath, &address, NULL);
	int socketFD = -1;
	int connected = -1;
	if(folderFD >= 0)
	{
		socketFD = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
		if(socketFD >= 0)
		{
			struct timeval sendTimeout = { kSendTimeoutSeconds, 0 };
			struct timeval replyTimeout = { kReplyTimeoutSeconds, 0 };
			(void)setsockopt(socketFD, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, sizeof(sendTimeout));
			(void)setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &replyTimeout, sizeof(replyTimeout));
			connected = connect(socketFD, (struct sockaddr *)&address, sizeof(address));
		}
		close(folderFD); // the connection no longer needs the folder's descriptor
	}
	if(connected != 0)
	{
		fprintf(stderr, "pasteboard: no running applet with process id %ld answers for the clipboard\n", processID);
		if(socketFD >= 0)
			close(socketFD);
		free(request.bytes);
		return kStatusFailed;
	}

	bool sent = SendAll(socketFD, request.bytes, request.length);
	free(request.bytes);
	uint32_t replyLength = 0;
	bool replied = sent && ReceiveAll(socketFD, (char *)&replyLength, 4);
	if(replied && ((replyLength == 0) || (replyLength > OMC_CLIPBOARD_PORT_MAX_MESSAGE)))
	{
		errno = EPROTO;
		replied = false;
	}
	char *reply = NULL;
	if(replied)
	{
		reply = (char *)malloc((size_t)replyLength + 1);
		if(reply == NULL)
		{
			errno = ENOMEM;
			replied = false;
		}
		else
		{
			replied = ReceiveAll(socketFD, reply, replyLength);
		}
	}
	int connectionErrno = errno;
	close(socketFD);
	if(!replied)
	{
		if((connectionErrno == EAGAIN) || (connectionErrno == EWOULDBLOCK))
			fprintf(stderr, "pasteboard: the applet did not answer for the clipboard in time (a command it waits for cannot use the clipboard)\n");
		else
			fprintf(stderr, "pasteboard: the applet's clipboard port failed (%s)\n", strerror(connectionErrno));
		free(reply);
		return kStatusFailed;
	}
	reply[replyLength] = '\0';

	int status = kStatusDone;
	if(reply[0] == OMC_CLIPBOARD_PORT_DONE)
	{
		if(!inSet && (replyLength > 1) && !WriteAll(STDOUT_FILENO, reply + 1, (size_t)replyLength - 1))
			status = kStatusFailed;
	}
	else
	{
		fprintf(stderr, "pasteboard: %s\n", (replyLength > 1) ? (reply + 1) : "the clipboard could not be used");
		status = kStatusFailed;
	}
	free(reply);
	return status;
}

int
main(int argc, char *argv[])
{
	if(argc < 3)
	{
		PrintUsage();
		return kStatusUsage;
	}
	const char *operation = argv[2];
	bool isSet = (strcmp(operation, "put") == 0) || (strcmp(operation, "set") == 0);
	bool isGet = (strcmp(operation, "get") == 0);
	if(!isSet && !isGet)
	{
		fprintf(stderr, "Unknown pasteboard operation. Allowed operations are 'put' and 'get'\n");
		return kStatusUsage;
	}
	const char *value = (isSet && (argc > 3)) ? argv[3] : NULL; // NULL: stdin

	const char *prefix = NULL;
	int prefixState = TestPrefix(&prefix);
	if(prefixState < 0)
		return kStatusUsage; // set but unusable: never fall back to the user's boards
	const char *name = argv[1];
	char *prefixedName = NULL;
	if(prefixState > 0)
	{
		size_t length = strlen(prefix) + 1 + strlen(name) + 1;
		prefixedName = (char *)malloc(length);
		if(prefixedName == NULL)
		{
			fprintf(stderr, "pasteboard: out of memory\n");
			return kStatusFailed;
		}
		snprintf(prefixedName, length, "%s.%s", prefix, name);
		name = prefixedName;
	}
	else if(strcmp(name, "general") == 0)
	{
		return UseClipboard(isSet, value);
	}

	char folder[PATH_MAX];
	char file[PATH_MAX];
	int status = kStatusFailed;
	if(GetBoardFolder(folder, sizeof(folder)) && GetBoardFile(folder, name, file, sizeof(file)))
		status = isSet ? PutBoard(file, value) : GetBoard(file);
	free(prefixedName);
	return status;
}
