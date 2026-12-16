//
//  NotifyTests/main.c
//
//  Linux checks of the notify tool (notify/linux/notify.c): the real program, run against a
//  notification server this test puts on the session bus in place of the desktop's, which records
//  what each run sends. Checked: the summary and body (escaped only for a server that reads markup),
//  the application name and icon of the applet the tool runs from, the sound hint, the exit status
//  when the server took it, and the refusals (help, usage, no server, no session bus).
//
//  Run it on a session bus of its own, so it never takes the desktop's server's name:
//      dbus-run-session -- NotifyTests <path to the notify program>
//  It refuses to run when another program owns org.freedesktop.Notifications.
//  Exit status: 0 all passed, 1 a check failed or it could not run.
//

#include <gio/gio.h>
#include <glib/gstdio.h>
#include <stdio.h>
#include <string.h>

static int sFailures = 0;
static const char *sNotify = NULL;

// What the fake server answers and records
static gboolean sServerReadsMarkup = TRUE;
static GVariant *sLastNotify = NULL; // the last Notify call's parameters
static int sNotifyCalls = 0;

static const char *kInterface =
	"<node><interface name='org.freedesktop.Notifications'>"
	"<method name='GetCapabilities'><arg type='as' direction='out'/></method>"
	"<method name='Notify'><arg type='s' direction='in'/><arg type='u' direction='in'/><arg type='s' direction='in'/>"
	"<arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='as' direction='in'/>"
	"<arg type='a{sv}' direction='in'/><arg type='i' direction='in'/><arg type='u' direction='out'/></method>"
	"</interface></node>";

static void check_int(const char *inWhat, int inExpected, int inActual)
{
	if(inExpected == inActual)
		printf("ok   %s\n", inWhat);
	else
	{
		printf("FAIL %s: expected %d, got %d\n", inWhat, inExpected, inActual);
		sFailures++;
	}
}

static void check_string(const char *inWhat, const char *inExpected, const char *inActual)
{
	if(g_strcmp0(inExpected, inActual) == 0)
		printf("ok   %s\n", inWhat);
	else
	{
		printf("FAIL %s: expected [%s], got [%s]\n", inWhat, inExpected ? inExpected : "(none)", inActual ? inActual : "(none)");
		sFailures++;
	}
}

static void on_method(GDBusConnection *inConnection, const char *inSender, const char *inPath, const char *inInterface,
					  const char *inMethod, GVariant *inParameters, GDBusMethodInvocation *inInvocation, gpointer inData)
{
	(void)inConnection; (void)inSender; (void)inPath; (void)inInterface; (void)inData;
	if(strcmp(inMethod, "GetCapabilities") == 0)
	{
		const char *withMarkup[] = { "body", "body-markup", NULL };
		const char *plain[] = { "body", NULL };
		g_dbus_method_invocation_return_value(inInvocation,
			g_variant_new("(^as)", sServerReadsMarkup ? withMarkup : plain));
	}
	else
	{
		g_clear_pointer(&sLastNotify, g_variant_unref);
		sLastNotify = g_variant_ref(inParameters);
		sNotifyCalls++;
		g_dbus_method_invocation_return_value(inInvocation, g_variant_new("(u)", (guint32)7));
	}
}

typedef struct RunState
{
	GMainLoop *loop;
	int status;
	gboolean done;
} RunState;

static void on_exited(GObject *inSource, GAsyncResult *inResult, gpointer inData)
{
	RunState *state = (RunState *)inData;
	GSubprocess *process = G_SUBPROCESS(inSource);
	if(g_subprocess_wait_finish(process, inResult, NULL) && g_subprocess_get_if_exited(process))
		state->status = g_subprocess_get_exit_status(process);
	state->done = TRUE;
	g_main_loop_quit(state->loop);
}

static gboolean on_too_long(gpointer inData)
{
	g_main_loop_quit(((RunState *)inData)->loop);
	return G_SOURCE_REMOVE;
}

// Runs notify with inArgs (NULL-terminated, without the program name) and the environment changes
// inEnv ("NAME=value", or "NAME" alone to remove it), while this process's main loop serves the fake
// server. The exit status, or -2 when it did not end within 20 seconds (then it is stopped).
static int run_notify(const char **inArgs, const char **inEnv)
{
	g_autoptr(GSubprocessLauncher) launcher = g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_STDOUT_SILENCE);
	for(int i = 0; (inEnv != NULL) && (inEnv[i] != NULL); i++)
	{
		const char *equals = strchr(inEnv[i], '=');
		if(equals == NULL)
			g_subprocess_launcher_unsetenv(launcher, inEnv[i]);
		else
		{
			g_autofree char *name = g_strndup(inEnv[i], (gsize)(equals - inEnv[i]));
			g_subprocess_launcher_setenv(launcher, name, equals + 1, TRUE);
		}
	}
	GPtrArray *argv = g_ptr_array_new();
	g_ptr_array_add(argv, (gpointer)sNotify);
	for(int i = 0; inArgs[i] != NULL; i++)
		g_ptr_array_add(argv, (gpointer)inArgs[i]);
	g_ptr_array_add(argv, NULL);
	g_autoptr(GError) error = NULL;
	g_autoptr(GSubprocess) process = g_subprocess_launcher_spawnv(launcher, (const char *const *)argv->pdata, &error);
	g_ptr_array_unref(argv);
	if(process == NULL)
	{
		printf("FAIL cannot start %s: %s\n", sNotify, error->message);
		sFailures++;
		return -3;
	}
	RunState state = { g_main_loop_new(NULL, FALSE), -1, FALSE };
	g_subprocess_wait_async(process, NULL, on_exited, &state);
	guint watchdog = g_timeout_add_seconds(20, on_too_long, &state);
	g_main_loop_run(state.loop);
	if(!state.done)
	{
		// Wait for on_exited, which still holds &state: returning before it ran would leave it a
		// dangling pointer for the next run's main loop
		g_subprocess_force_exit(process);
		while(!state.done)
			g_main_context_iteration(NULL, TRUE);
		state.status = -2;
	}
	else
		g_source_remove(watchdog);
	g_main_loop_unref(state.loop);
	return state.status;
}

// One field of the last Notify call, as a string (index into (susssasa{sv}i))
static char *last_field(int inIndex)
{
	if(sLastNotify == NULL)
		return NULL;
	g_autoptr(GVariant) field = g_variant_get_child_value(sLastNotify, (gsize)inIndex);
	return g_variant_dup_string(field, NULL);
}

// A string hint of the last Notify call, or NULL
static char *last_hint(const char *inName)
{
	if(sLastNotify == NULL)
		return NULL;
	g_autoptr(GVariant) hints = g_variant_get_child_value(sLastNotify, 6);
	const char *value = NULL;
	return g_variant_lookup(hints, inName, "&s", &value) ? g_strdup(value) : NULL;
}

// An applet bundle in the Contents layout with a Linux program and an SVG icon; its path
static char *make_applet(const char *inFolder)
{
	char *bundle = g_build_filename(inFolder, "Sample.app", NULL);
	g_autofree char *programs = g_build_filename(bundle, "Contents", "Linux", NULL);
	g_autofree char *resources = g_build_filename(bundle, "Contents", "Resources", NULL);
	g_mkdir_with_parents(programs, 0755);
	g_mkdir_with_parents(resources, 0755);
	g_autofree char *program = g_build_filename(programs, "Sample", NULL);
	g_file_set_contents(program, "#!/bin/sh\n", -1, NULL);
	g_chmod(program, 0755);
	g_autofree char *info = g_build_filename(bundle, "Contents", "Info.plist", NULL);
	g_file_set_contents(info, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict>"
						"<key>CFBundleExecutable</key><string>Sample</string>"
						"<key>CFBundleIdentifier</key><string>com.example.Sample</string>"
						"<key>CFBundleIconFile</key><string>SampleIcon</string></dict></plist>\n", -1, NULL);
	g_autofree char *icon = g_build_filename(resources, "SampleIcon.svg", NULL);
	g_file_set_contents(icon, "<svg xmlns=\"http://www.w3.org/2000/svg\"/>\n", -1, NULL);
	return bundle;
}

int main(int argc, char *argv[])
{
	if(argc < 2)
	{
		printf("Usage: dbus-run-session -- NotifyTests <path to the notify program>\n");
		return 1;
	}
	sNotify = argv[1];

	g_autoptr(GError) error = NULL;
	g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &error);
	if(bus == NULL)
	{
		printf("FAIL no session bus (run under dbus-run-session): %s\n", error->message);
		return 1;
	}

	// Before the fake server: the refusals, and a bus with no notification server on it
	{
		const char *help[] = { "--help", NULL };
		check_int("--help exits -1, as on macOS", 255, run_notify(help, NULL));
		const char *noMessage[] = { "--title", "T", NULL };
		check_int("an option with no message after it exits -1", 255, run_notify(noMessage, NULL));
		const char *unknown[] = { "--bogus", "x", "message", NULL };
		check_int("an unknown option exits -1", 255, run_notify(unknown, NULL));
		const char *noBusEnv[] = { "DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/notify-test-bus", NULL };
		const char *message[] = { "Hello", NULL };
		check_int("no session bus exits -1", 255, run_notify(message, noBusEnv));
		g_autoptr(GVariant) owner = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
			"org.freedesktop.DBus", "NameHasOwner", g_variant_new("(s)", "org.freedesktop.Notifications"), G_VARIANT_TYPE("(b)"),
			G_DBUS_CALL_FLAGS_NONE, -1, NULL, NULL);
		gboolean owned = FALSE;
		if(owner != NULL)
			g_variant_get(owner, "(b)", &owned);
		if(owned)
		{
			printf("FAIL this bus already has a notification server: run under dbus-run-session\n");
			return 1;
		}
		// A bus that can start a server by name (a desktop file in dbus-1/services, as Xfce's) would
		// start one here: notify lets it, as a desktop relies on that
		g_autoptr(GVariant) activatable = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
			"org.freedesktop.DBus", "ListActivatableNames", NULL, G_VARIANT_TYPE("(as)"), G_DBUS_CALL_FLAGS_NONE, -1, NULL, NULL);
		g_autofree const char **names = NULL;
		if(activatable != NULL)
			g_variant_get(activatable, "(^a&s)", &names);
		if((names != NULL) && g_strv_contains((const char *const *)names, "org.freedesktop.Notifications"))
			printf("skip no notification server: this bus starts one on demand\n");
		else
			check_int("no notification server exits -1", 255, run_notify(message, NULL));
	}

	// The fake server
	g_autoptr(GDBusNodeInfo) node = g_dbus_node_info_new_for_xml(kInterface, NULL);
	GDBusInterfaceVTable table = { on_method, NULL, NULL, { 0 } };
	guint registration = g_dbus_connection_register_object(bus, "/org/freedesktop/Notifications", node->interfaces[0], &table, NULL, NULL, &error);
	g_autoptr(GVariant) request = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
		"org.freedesktop.DBus", "RequestName", g_variant_new("(su)", "org.freedesktop.Notifications", (guint32)4), G_VARIANT_TYPE("(u)"),
		G_DBUS_CALL_FLAGS_NONE, -1, NULL, NULL);
	guint32 reply = 0;
	if(request != NULL)
		g_variant_get(request, "(u)", &reply);
	if((registration == 0) || (reply != 1))
	{
		printf("FAIL cannot be the notification server on this bus\n");
		return 1;
	}

	g_autofree char *folder = g_dir_make_tmp("notify-test-XXXXXX", NULL);
	if(folder == NULL)
	{
		printf("FAIL cannot make a temporary folder\n");
		return 1;
	}
	g_autofree char *applet = make_applet(folder);
	g_autofree char *appletEnv = g_strconcat("OMC_APP_BUNDLE_PATH=", applet, NULL);
	g_autofree char *icon = g_build_filename(applet, "Contents", "Resources", "SampleIcon.svg", NULL);

	{
		const char *args[] = { "--title", "Backup", "--subtitle", "Photos", "--sound", "default", "Copied <3> files & folders", NULL };
		const char *env[] = { "OMC_APP_BUNDLE_PATH", NULL };
		check_int("a notification the server took exits 0", 0, run_notify(args, env));
		check_int("one Notify call", 1, sNotifyCalls);
		g_autofree char *summary = last_field(3);
		g_autofree char *body = last_field(4);
		g_autofree char *appName = last_field(0);
		g_autofree char *appIcon = last_field(2);
		g_autofree char *sound = last_hint("sound-name");
		check_string("the title is the summary", "Backup", summary);
		check_string("the subtitle, then the message, escaped for a server that reads markup", "Photos\nCopied &lt;3&gt; files &amp; folders", body);
		check_string("outside an applet the application is notify", "notify", appName);
		check_string("and has no icon", "", appIcon);
		g_autofree char *entry = last_hint("desktop-entry");
		check_string("--sound default asks for the message sound", "message-new-instant", sound);
		check_string("and names no desktop entry", NULL, entry);
	}
	{
		sServerReadsMarkup = FALSE;
		const char *args[] = { "--sound", "Glass", "--button", "Open", "--user-info", "x", "Copied <3> files & folders", NULL };
		const char *env[] = { appletEnv, NULL };
		check_int("from an applet: exits 0", 0, run_notify(args, env));
		g_autofree char *summary = last_field(3);
		g_autofree char *body = last_field(4);
		g_autofree char *appName = last_field(0);
		g_autofree char *appIcon = last_field(2);
		g_autofree char *sound = last_hint("sound-name");
		check_string("with no title the summary is the applet's name", "Sample", summary);
		check_string("the body as written for a server that reads no markup", "Copied <3> files & folders", body);
		check_string("the application is the applet", "Sample", appName);
		check_string("with the applet's icon file", icon, appIcon);
		g_autofree char *entry = last_hint("desktop-entry");
		check_string("a macOS sound name asks for no sound", NULL, sound);
		check_string("the desktop entry is the applet's identifier", "com.example.Sample", entry);
	}
	{
		// Text that is not UTF-8 (a Latin-1 file name, say), which a D-Bus string cannot carry
		const char *args[] = { "--title", "Caf\xe9", "Copied caf\xe9.txt", NULL };
		const char *env[] = { "OMC_APP_BUNDLE_PATH", NULL };
		check_int("text that is not UTF-8: exits 0", 0, run_notify(args, env));
		check_int("three Notify calls", 3, sNotifyCalls);
		g_autofree char *summary = last_field(3);
		g_autofree char *body = last_field(4);
		check_string("a byte that is not UTF-8 becomes U+FFFD in the summary", "Caf\xef\xbf\xbd", summary);
		check_string("and in the body", "Copied caf\xef\xbf\xbd.txt", body);
	}

	g_dbus_connection_unregister_object(bus, registration);
	// The sample applet's files and folders, deepest first, then the temporary folder
	const char *made[] = { "Contents/Linux/Sample", "Contents/Info.plist", "Contents/Resources/SampleIcon.svg",
						   "Contents/Linux", "Contents/Resources", "Contents", NULL };
	for(int i = 0; made[i] != NULL; i++)
	{
		g_autofree char *path = g_build_filename(applet, made[i], NULL);
		g_remove(path);
	}
	g_remove(applet);
	g_remove(folder);
	printf("%s\n", (sFailures == 0) ? "all passed" : "FAILED");
	return (sFailures == 0) ? 0 : 1;
}
