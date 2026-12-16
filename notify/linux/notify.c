// notify/linux/notify.c - the notify tool on Linux: a desktop notification.
//
// The same options, help and exit codes as the macOS tool (notify/notify/main.m): it posts one
// notification and exits, 0 once the desktop's notification server took it, -1 (255) for help, a
// usage error, or no server to take it. It speaks the freedesktop.org notification protocol on the
// session bus (org.freedesktop.Notifications), with GLib alone.
//
// What maps how:
// - --title is the summary; without it, the applet's name, else "notify".
// - --subtitle is the body's first line, the message after it. The body is escaped when the server
//   reads markup in it (its "body-markup" capability), so text shows as written.
// - --sound default asks for the desktop's message sound (the sound theme's "message-new-instant");
//   macOS's sound names have no counterpart there and play nothing.
// - --button and --user-info are accepted and do nothing, as on macOS, where a click on the
//   notification only removes it.
// - The application name, icon and desktop entry are the applet's, when the tool runs from one: its
//   bundle is $OMC_APP_BUNDLE_PATH, which the engine exports to every command; its icon file and
//   identifier are read as its desktop entry has them (the file manager plug-ins' reader, which
//   uses GLib alone).

#include "../../Linux/FileManagerServices/command-services-core.h"
#include <gio/gio.h>
#include <stdio.h>
#include <string.h>

enum
{
	kNotifyDelivered = 0,
	kNotifyError = -1
};

// How long each call to the notification server may take, in milliseconds
#define kNotifyCallTimeout 10000

typedef struct NotifyRequest
{
	const char *title;
	const char *subtitle;
	const char *message;
	const char *sound;
} NotifyRequest;

static void print_help(void)
{
	fprintf(stdout, "\nNAME\n");
	fprintf(stdout, "\tnotify - send user notification\n\n");
	fprintf(stdout, "SYNOPSIS\n");
	fprintf(stdout, "\tnotify [options] \"Notification Message\"\n\n");
	fprintf(stdout, "DESCRIPTION\n");
	fprintf(stdout, "\tnotify sends user notification\n");
	fprintf(stdout, "OPTIONS\n");
	fprintf(stdout, "\t-h,--help\n");
	fprintf(stdout, "\t\tPrint this help and exit\n");
	fprintf(stdout, "\t-t,--title\n");
	fprintf(stdout, "\t\tNotification title string. \"notify\" is default if not specified\n");
	fprintf(stdout, "\t\tOn Linux the default title is the applet's name\n");
	fprintf(stdout, "\t-s,--subtitle\n");
	fprintf(stdout, "\t\tSubtitle string\n");
	fprintf(stdout, "\t-d,--sound\n");
	fprintf(stdout, "\t\tSound name. Use \"default\" or any system sound name:\n");
	fprintf(stdout, "\t\tBasso, Blow, Bottle, Frog, Funk, Glass, Hero, Morse, Ping, Pop, Purr, Sosumi, Submarine, Tink\n");
	fprintf(stdout, "\t\tOn Linux only \"default\" plays a sound (the desktop's message sound)\n");
	fprintf(stdout, "\t-b,--button\n");
	fprintf(stdout, "\t\tButton string\n");
	fprintf(stdout, "\t-u,--user-info\n");
	fprintf(stdout, "\t\tUser info string\n");
	fprintf(stdout, "EXAMPLES\n");
	fprintf(stdout, "\tnotify -t \"My Title\" -s \"My Subtitle\" \"My Notification\"\n");
}

static void print_usage(void)
{
	fprintf(stderr, "Usage: notify [params] \"Notification Message\"\nType notify --help for more information\n\n");
}

// The options, as macOS reads them: key and value pairs, then the message last. kNotifyError for
// help (printed) or a usage error (said), else kNotifyDelivered with outRequest filled.
static int parse_arguments(int argc, const char *argv[], NotifyRequest *outRequest)
{
	memset(outRequest, 0, sizeof(*outRequest));
	if((argc == 1) || ((argc > 1) && ((strcmp(argv[1], "--help") == 0) || (strcmp(argv[1], "-h") == 0))))
	{
		print_help();
		return kNotifyError;
	}
	int paramIndex = 1;
	int messageIndex = argc - 1;
	while(paramIndex < messageIndex)
	{
		const char *param = argv[paramIndex++];
		const char *value = argv[paramIndex++]; // at most argv[messageIndex], never past argv's end
		if((strcmp(param, "-t") == 0) || (strcmp(param, "--title") == 0))
			outRequest->title = value;
		else if((strcmp(param, "-s") == 0) || (strcmp(param, "--subtitle") == 0))
			outRequest->subtitle = value;
		else if((strcmp(param, "-d") == 0) || (strcmp(param, "--sound") == 0))
			outRequest->sound = value;
		else if((strcmp(param, "-b") == 0) || (strcmp(param, "--button") == 0) ||
				(strcmp(param, "-u") == 0) || (strcmp(param, "--user-info") == 0))
			; // accepted, as on macOS; nothing acts on them
		else
		{
			print_usage();
			return kNotifyError;
		}
	}
	if(paramIndex == messageIndex)
		outRequest->message = argv[messageIndex];
	if(outRequest->message == NULL)
	{
		print_usage();
		return kNotifyError;
	}
	return kNotifyDelivered;
}

// The applet the tool runs from, from $OMC_APP_BUNDLE_PATH: its name (the bundle folder's, without
// ".app"), its icon file, and its desktop entry's name (CFBundleIdentifier: linux-app-entry.py names
// the entry <identifier>.desktop). Each NULL when unknown; all NULL outside an applet.
typedef struct AppletIdentity
{
	char *name;
	char *icon;
	char *desktopEntry;
} AppletIdentity;

static void applet_identity_clear(AppletIdentity *ioIdentity)
{
	g_clear_pointer(&ioIdentity->name, g_free);
	g_clear_pointer(&ioIdentity->icon, g_free);
	g_clear_pointer(&ioIdentity->desktopEntry, g_free);
}

static void applet_identity(AppletIdentity *outIdentity)
{
	memset(outIdentity, 0, sizeof(*outIdentity));
	const char *bundle = g_getenv("OMC_APP_BUNDLE_PATH");
	if((bundle == NULL) || (bundle[0] == '\0'))
		return;
	g_autofree char *trimmed = g_strdup(bundle);
	gsize length = strlen(trimmed);
	while((length > 1) && (trimmed[length - 1] == '/'))
		trimmed[--length] = '\0';
	g_autofree char *folder = g_path_get_basename(trimmed);
	if(g_str_has_suffix(folder, ".app") && (strlen(folder) > 4))
		folder[strlen(folder) - 4] = '\0';
	if((folder[0] != '\0') && (strcmp(folder, "/") != 0) && (strcmp(folder, ".") != 0))
		outIdentity->name = g_strdup(folder);
	outIdentity->icon = command_applet_icon(trimmed);
	outIdentity->desktopEntry = command_applet_identifier(trimmed);
}

// The body: the subtitle's line, then the message, escaped when the server reads markup. Bytes that
// are not UTF-8 become U+FFFD: a D-Bus string must be UTF-8 (g_variant_new_string refuses anything
// else) and so must g_markup_escape_text's text.
static char *notification_body(const NotifyRequest *inRequest, gboolean inMarkup)
{
	g_autofree char *raw = ((inRequest->subtitle != NULL) && (inRequest->subtitle[0] != '\0'))
		? g_strconcat(inRequest->subtitle, "\n", inRequest->message, NULL)
		: g_strdup(inRequest->message);
	g_autofree char *text = g_utf8_make_valid(raw, -1);
	return inMarkup ? g_markup_escape_text(text, -1) : g_steal_pointer(&text);
}

// The parameters of org.freedesktop.Notifications.Notify, (susssasa{sv}i). Every string UTF-8, as
// D-Bus requires: the others made valid as the body is, an icon path or desktop entry name that is
// not UTF-8 left out. The "desktop-entry" hint lets the desktop show the notification as the
// applet's and apply its per-application notification settings (GNOME's).
static GVariant *notify_parameters(const NotifyRequest *inRequest, const AppletIdentity *inApplet, gboolean inMarkup)
{
	g_autofree char *appName = g_utf8_make_valid((inApplet->name != NULL) ? inApplet->name : "notify", -1);
	g_autofree char *summary = g_utf8_make_valid(((inRequest->title != NULL) && (inRequest->title[0] != '\0')) ? inRequest->title : appName, -1);
	const char *appIcon = ((inApplet->icon != NULL) && g_utf8_validate(inApplet->icon, -1, NULL)) ? inApplet->icon : "";
	g_autofree char *body = notification_body(inRequest, inMarkup);
	GVariantBuilder hints;
	g_variant_builder_init(&hints, G_VARIANT_TYPE("a{sv}"));
	if((inRequest->sound != NULL) && (strcmp(inRequest->sound, "default") == 0))
		g_variant_builder_add(&hints, "{sv}", "sound-name", g_variant_new_string("message-new-instant"));
	if((inApplet->desktopEntry != NULL) && g_utf8_validate(inApplet->desktopEntry, -1, NULL))
		g_variant_builder_add(&hints, "{sv}", "desktop-entry", g_variant_new_string(inApplet->desktopEntry));
	GVariantBuilder actions;
	g_variant_builder_init(&actions, G_VARIANT_TYPE("as"));
	return g_variant_new("(susssasa{sv}i)", appName, (guint32)0, appIcon,
						 summary, body, &actions, &hints, (gint32)-1);
}

// Whether the server reads markup in a body (GetCapabilities); no answer counts as no markup
static gboolean server_reads_markup(GDBusConnection *inBus)
{
	g_autoptr(GVariant) reply = g_dbus_connection_call_sync(inBus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
		"org.freedesktop.Notifications", "GetCapabilities", NULL, G_VARIANT_TYPE("(as)"),
		G_DBUS_CALL_FLAGS_NONE, kNotifyCallTimeout, NULL, NULL);
	if(reply == NULL)
		return FALSE;
	g_autofree const char **capabilities = NULL;
	g_variant_get(reply, "(^a&s)", &capabilities);
	return (capabilities != NULL) && g_strv_contains((const char *const *)capabilities, "body-markup");
}

int main(int argc, const char *argv[])
{
	NotifyRequest request;
	if(parse_arguments(argc, argv, &request) != kNotifyDelivered)
		return kNotifyError;

	g_autoptr(GError) error = NULL;
	g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &error);
	if(bus == NULL)
	{
		fprintf(stderr, "notify: no session bus to send the notification on (%s): %s\n", error->message, request.message);
		return kNotifyError;
	}
	AppletIdentity applet;
	applet_identity(&applet);
	gboolean markup = server_reads_markup(bus);
	g_autoptr(GVariant) reply = g_dbus_connection_call_sync(bus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
		"org.freedesktop.Notifications", "Notify", notify_parameters(&request, &applet, markup), G_VARIANT_TYPE("(u)"),
		G_DBUS_CALL_FLAGS_NONE, kNotifyCallTimeout, NULL, &error);
	applet_identity_clear(&applet);
	if(reply == NULL)
	{
		fprintf(stderr, "notify: the desktop's notification server did not take the notification (%s): %s\n", error->message, request.message);
		return kNotifyError;
	}
	return kNotifyDelivered;
}
