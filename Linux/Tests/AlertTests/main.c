//
//  AlertTests/main.c
//
//  Linux checks of the alert tool (alert/linux/alert.c): its exit status for each button, for
//  Escape with and without a Cancel button, and for a timeout, the order of its buttons, the look of
//  its levels, and its refusals. The tool's own code runs here, its main renamed: a timer set before
//  each run finds the alert among this process's windows and clicks a button or closes it, as a person
//  would.
//  It can save what the alert looks like: AlertTests [folder for PNG files].
//
//  Needs a desktop session (on the agent-vm box: XDG_RUNTIME_DIR, WAYLAND_DISPLAY and
//  DBUS_SESSION_BUS_ADDRESS of its GNOME session), except for the refusal checks.
//  Exit status: 0 all passed, 1 a check failed.
//

#define main alert_main
#include "../../../alert/linux/alert.c"
#undef main


static int sFailures = 0;
static const char *sPNGFolder = NULL;

static void check(const char *inWhat, int inExpected, int inActual)
{
	if(inExpected == inActual)
		printf("ok   %s\n", inWhat);
	else
	{
		printf("FAIL %s: expected %d, got %d\n", inWhat, inExpected, inActual);
		sFailures++;
	}
}

static GtkWidget *find_widget(GtkWidget *inWidget, GType inType)
{
	if(inWidget == NULL)
		return NULL;
	if(G_TYPE_CHECK_INSTANCE_TYPE(inWidget, inType))
		return inWidget;
	for(GtkWidget *child = gtk_widget_get_first_child(inWidget); child != NULL; child = gtk_widget_get_next_sibling(child))
	{
		GtkWidget *found = find_widget(child, inType);
		if(found != NULL)
			return found;
	}
	return NULL;
}

// The alert shown now, in any of the process's windows
static GtkWidget *find_alert(void)
{
	GListModel *toplevels = gtk_window_get_toplevels();
	guint count = g_list_model_get_n_items(toplevels);
	GtkWidget *found = NULL;
	for(guint i = 0; (i < count) && (found == NULL); i++)
	{
		GtkWidget *window = GTK_WIDGET(g_list_model_get_item(toplevels, i));
		if(gtk_widget_get_visible(window))
			found = find_widget(window, ADW_TYPE_ALERT_DIALOG);
		g_object_unref(window);
	}
	return found;
}

static GtkWidget *find_button(GtkWidget *inWidget, const char *inTitle)
{
	if(inWidget == NULL)
		return NULL;
	if(GTK_IS_BUTTON(inWidget))
	{
		const char *label = gtk_button_get_label(GTK_BUTTON(inWidget));
		if((label != NULL) && (strcmp(label, inTitle) == 0))
			return inWidget;
	}
	for(GtkWidget *child = gtk_widget_get_first_child(inWidget); child != NULL; child = gtk_widget_get_next_sibling(child))
	{
		GtkWidget *found = find_button(child, inTitle);
		if(found != NULL)
			return found;
	}
	return NULL;
}

// Saves the window the alert is in as <folder>/<inName>.png, when a folder was given
static void capture(GtkWidget *inWidget, const char *inName)
{
	if((sPNGFolder == NULL) || (inName == NULL) || (inWidget == NULL))
		return;
	GtkWidget *window = GTK_WIDGET(gtk_widget_get_root(inWidget));
	int width = gtk_widget_get_width(window);
	int height = gtk_widget_get_height(window);
	GdkPaintable *paintable = gtk_widget_paintable_new(window);
	GtkSnapshot *snapshot = gtk_snapshot_new();
	gdk_paintable_snapshot(paintable, snapshot, width, height);
	GskRenderNode *node = gtk_snapshot_free_to_node(snapshot);
	if(node != NULL)
	{
		GskRenderer *renderer = gtk_native_get_renderer(GTK_NATIVE(window));
		graphene_rect_t bounds = GRAPHENE_RECT_INIT(0, 0, (float)width, (float)height);
		GdkTexture *texture = gsk_renderer_render_texture(renderer, node, &bounds);
		char *path = g_strdup_printf("%s/%s.png", sPNGFolder, inName);
		(void)gdk_texture_save_to_png(texture, path);
		g_free(path);
		g_object_unref(texture);
		gsk_render_node_unref(node);
	}
	g_object_unref(paintable);
}

// What the timer does to the alert: click the button titled click, or close it (Escape) when
// click is NULL. It records whether it found the alert, and the left-to-right order of the buttons
// named in order (each one's x position), and the look of the button titled look: libadwaita's
// "destructive-action" (red) or "suggested-action" style class.
typedef struct Answer
{
	const char *click;
	const char *capture_name;
	const char *order[3];
	gboolean found;
	gboolean in_order;
	const char *look;
	gboolean destructive;
	gboolean suggested;
	char classes[160]; // the button's style classes, for a failed check
} Answer;

static gboolean answer_alert(gpointer inData)
{
	Answer *answer = (Answer *)inData;
	GtkWidget *alert = find_alert();
	if((alert == NULL) || !gtk_widget_get_mapped(alert) || (gtk_widget_get_width(alert) == 0))
		return G_SOURCE_CONTINUE; // not shown, or not laid out, yet
	answer->found = TRUE;
	capture(alert, answer->capture_name);
	answer->in_order = TRUE;
	double lastX = -1.0;
	for(int i = 0; (i < 3) && (answer->order[i] != NULL); i++)
	{
		GtkWidget *button = find_button(alert, answer->order[i]);
		graphene_point_t point = GRAPHENE_POINT_INIT(0, 0);
		graphene_point_t inAlert;
		if((button == NULL) || !gtk_widget_compute_point(button, alert, &point, &inAlert) || (inAlert.x <= lastX))
			answer->in_order = FALSE;
		else
			lastX = inAlert.x;
	}
	GtkWidget *looked = (answer->look != NULL) ? find_button(alert, answer->look) : NULL;
	if(looked != NULL)
	{
		answer->destructive = gtk_widget_has_css_class(looked, "destructive-action");
		answer->suggested = gtk_widget_has_css_class(looked, "suggested-action");
		g_auto(GStrv) classes = gtk_widget_get_css_classes(looked);
		g_autofree char *joined = g_strjoinv(" ", classes);
		g_strlcpy(answer->classes, joined, sizeof(answer->classes));
	}
	if(answer->click == NULL)
		adw_dialog_close(ADW_DIALOG(alert));
	else
	{
		GtkWidget *button = find_button(alert, answer->click);
		if(button != NULL)
			gtk_widget_activate(button);
	}
	return G_SOURCE_REMOVE;
}

// Whether the button inAnswer looked at was destructive (inDestructive) or suggested, and not the
// other; a failure shows the button's style classes
static void check_look(const char *inWhat, gboolean inDestructive, const Answer *inAnswer)
{
	gboolean fits = inDestructive ? (inAnswer->destructive && !inAnswer->suggested) : (inAnswer->suggested && !inAnswer->destructive);
	if(fits)
		printf("ok   %s\n", inWhat);
	else
	{
		printf("FAIL %s: the button's style classes are [%s]\n", inWhat, inAnswer->classes);
		sFailures++;
	}
}

// Runs the tool with inArgs (NULL-terminated, without the program name), answered by inAnswer. The
// answered runs carry a 20 second timeout: an alert the timer never finds then fails as 3, not a hang
static int run_alert(Answer *inAnswer, const char **inArgs)
{
	const char *argv[16] = { "alert" };
	int argc = 1;
	for(int i = 0; (inArgs[i] != NULL) && (argc < 15); i++)
		argv[argc++] = inArgs[i];
	argv[argc] = NULL;
	guint source = (inAnswer != NULL) ? g_timeout_add(150, answer_alert, inAnswer) : 0;
	int status = alert_main(argc, argv);
	if((inAnswer != NULL) && !inAnswer->found)
		g_source_remove(source);
	// let the closed window go before the next run
	for(int i = 0; i < 20; i++)
		g_main_context_iteration(NULL, FALSE);
	return status;
}

int main(int argc, char *argv[])
{
	if(argc > 1)
		sPNGFolder = argv[1];

	// Refusals, before any window
	{
		const char *args[] = { "--help", NULL };
		check("--help (printed above) exits -1, as on macOS", kAlertError, run_alert(NULL, args));
	}
	{
		const char *args[] = { "--bogus", "x", "message", NULL };
		check("an unknown option exits -1", kAlertError, run_alert(NULL, args));
	}

	if(!gtk_init_check())
	{
		printf("FAIL no desktop session: the remaining checks need one\n");
		return 1;
	}

	{
		Answer answer = { "Continue", "alert-three-buttons", { "Later", "Stop", "Continue" }, FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--title", "Warning", "--ok", "Continue", "--cancel", "Stop", "--other", "Later", "Do you wish to continue?", NULL };
		check("OK exits 0", kAlertOK, run_alert(&answer, args));
		check("the alert was shown", TRUE, answer.found);
		check("buttons left to right: other, cancel, OK", TRUE, answer.in_order);
	}
	{
		Answer answer = { "Stop", NULL, { NULL }, FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--ok", "Continue", "--cancel", "Stop", "--other", "Later", "Sure?", NULL };
		check("Cancel exits 1", kAlertCancel, run_alert(&answer, args));
	}
	{
		Answer answer = { "Later", NULL, { NULL }, FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--ok", "Continue", "--cancel", "Stop", "--other", "Later", "Sure?", NULL };
		check("Other exits 2", kAlertOther, run_alert(&answer, args));
	}
	{
		Answer answer = { NULL, NULL, { NULL }, FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--cancel", "Cancel", "Sure?", NULL };
		check("Escape with a Cancel button exits 1", kAlertCancel, run_alert(&answer, args));
	}
	{
		Answer answer = { NULL, "alert-ok-only", { NULL }, FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--level", "caution", "Done.", NULL };
		check("Escape with only OK exits 0", kAlertOK, run_alert(&answer, args));
	}
	// The level's look: red (destructive) only for a stop alert that offers Cancel
	{
		Answer answer = { "Cancel", "alert-stop", { NULL }, FALSE, FALSE, "Delete", FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--level", "stop", "--ok", "Delete", "--cancel", "Cancel", "Delete the file?", NULL };
		check("a stop alert with Cancel: Cancel exits 1", kAlertCancel, run_alert(&answer, args));
		check_look("and its OK button is destructive", TRUE, &answer);
	}
	{
		Answer answer = { "Cancel", NULL, { NULL }, FALSE, FALSE, "Delete", FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--level", "stop", "--level", "unknown", "--ok", "Delete", "--cancel", "Cancel", "Sure?", NULL };
		check("stop, then an unknown level: Cancel exits 1", kAlertCancel, run_alert(&answer, args));
		check_look("and stop stays, as on macOS", TRUE, &answer);
	}
	{
		Answer answer = { "OK", NULL, { NULL }, FALSE, FALSE, "OK", FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--level", "stop", "It failed.", NULL };
		check("a stop alert with only OK: OK exits 0", kAlertOK, run_alert(&answer, args));
		check_look("and OK keeps the suggested look", FALSE, &answer);
	}
	{
		Answer answer = { "Cancel", NULL, { NULL }, FALSE, FALSE, "Go", FALSE, FALSE };
		const char *args[] = { "--timeout", "20", "--level", "caution", "--ok", "Go", "--cancel", "Cancel", "Sure?", NULL };
		check("a caution alert with Cancel: Cancel exits 1", kAlertCancel, run_alert(&answer, args));
		check_look("and OK keeps the suggested look", FALSE, &answer);
	}
	{
		const char *args[] = { "--timeout", "0.5", "--cancel", "Cancel", "Waiting", NULL };
		gint64 start = g_get_monotonic_time();
		int status = run_alert(NULL, args);
		gint64 elapsed = (g_get_monotonic_time() - start) / 1000;
		check("a timeout exits 3", kAlertTimedOut, status);
		check("after about the time asked for", TRUE, (elapsed >= 450) && (elapsed < 5000));
	}
	{
		Answer answer = { "OK", NULL, { NULL }, FALSE, FALSE };
		const char *args[] = { "--timeout", "30", "Quick", NULL };
		check("an answer before the timeout wins", kAlertOK, run_alert(&answer, args));
	}

	printf("%s\n", (sFailures == 0) ? "all passed" : "FAILED");
	return (sFailures == 0) ? 0 : 1;
}
