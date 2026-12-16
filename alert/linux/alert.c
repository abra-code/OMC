// alert/linux/alert.c - the alert tool on Linux: a libadwaita alert in a window of its own.
//
// The same options, help and exit codes as the macOS tool (alert/main.c, CFUserNotification): a
// separate process, so a script's alert never blocks the applet that started it, as on macOS. Its
// window is its own: Wayland gives a program no way to place a dialog over another program's
// window, so the desktop places it.
//
// Buttons from left to right: other, cancel, OK, the order macOS uses. OK is the default (Enter);
// Escape or closing the window answers Cancel when there is a Cancel button, else OK, as the
// engine's own alerts do (OMCPlatformAlerts.cpp). libadwaita's alert has no icon for --level; a
// stop alert that offers Cancel shows its OK button as destructive (red), as the engine's own stop
// alerts do; otherwise OK keeps the suggested (accent) look.
//
// Exit status: 0 OK, 1 Cancel, 2 Other, 3 timed out, 255 (-1) help or an error, as on macOS.
// Needs a desktop session (WAYLAND_DISPLAY or DISPLAY); without one it says so and exits 255.

#include <adwaita.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum
{
	kAlertOK = 0,
	kAlertCancel = 1,
	kAlertOther = 2,
	kAlertTimedOut = 3,
	kAlertError = -1
};

typedef struct AlertWait
{
	GMainLoop *loop;
	int result;
	gboolean answered;
	guint timeoutSource; // 0 once it has fired: a dispatch that answers can run it in the same pass
} AlertWait;

static void print_help(void)
{
	fprintf(stdout, "\nNAME\n");
	fprintf(stdout, "\talert - display GUI alert dialog\n\n");
	fprintf(stdout, "SYNOPSIS\n");
	fprintf(stdout, "\talert [options] \"Alert Message\"\n\n");
	fprintf(stdout, "DESCRIPTION\n");
	fprintf(stdout, "\talert presents a dialog for user to respond\n");
	fprintf(stdout, "\tIt waits until one of the buttons is hit or it times out\n\n");
	fprintf(stdout, "OPTIONS\n");
	fprintf(stdout, "\t-h,--help\n");
	fprintf(stdout, "\t\tPrint this help and exit\n");
	fprintf(stdout, "\t-t,--title\n");
	fprintf(stdout, "\t\tAlert title string. \"Alert\" is default if not specified\n");
	fprintf(stdout, "\t-b0,--ok\n");
	fprintf(stdout, "\t\tDefault button string. \"OK\" is default if not specified\n");
	fprintf(stdout, "\t-b1,--cancel\n");
	fprintf(stdout, "\t\tCancel button string. Cancel button is not shown if this string\n");
	fprintf(stdout, "\t\tis not specified\n");
	fprintf(stdout, "\t-b2,--other\n");
	fprintf(stdout, "\t\tOther button string. Other button is not shown if this string\n");
	fprintf(stdout, "\t\tis not specified\n");
	fprintf(stdout, "\t-o,--timeout\n");
	fprintf(stdout, "\t\tTimeout in seconds. The dialog will be dismissed after\n");
	fprintf(stdout, "\t\tspecified number of seconds.\n");
	fprintf(stdout, "\t\tBy default the dialog never times out (timeout = 0)\n");
	fprintf(stdout, "\t-l,--level\n");
	fprintf(stdout, "\t\tSpecify alert level. Each level uses different icon.\n");
	fprintf(stdout, "\t\tAllowed values are:\n");
	fprintf(stdout, "\t\tplain (default if not specified)\n");
	fprintf(stdout, "\t\tstop\n");
	fprintf(stdout, "\t\tnote\n");
	fprintf(stdout, "\t\tcaution\n");
	fprintf(stdout, "\t\tOn Linux there is no icon; a stop alert with a cancel button\n");
	fprintf(stdout, "\t\tshows its OK button in red, as a destructive choice.\n\n");
	fprintf(stdout, "RETURN VALUES\n");
	fprintf(stdout, "The alert utility exits with one of the following values:\n");
	fprintf(stdout, "\t 0 - user pressed OK button\n");
	fprintf(stdout, "\t 1 - user pressed Cancel button\n");
	fprintf(stdout, "\t 2 - user pressed Other button\n");
	fprintf(stdout, "\t 3 - dialog timed out\n");
	fprintf(stdout, "\t-1 - an error occurred\n\n");
	fprintf(stdout, "EXAMPLES\n");
	fprintf(stdout, "\talert --level caution --timeout 10 --title \"Warning\" --ok \"Continue\" --cancel \"Cancel\" \"Do you wish to continue?\"\n");
	fprintf(stdout, "\tresult=$?\n");
	fprintf(stdout, "\tif test $result -ne 0; then echo \"Cancelled\"; exit 1; fi;\n");
}

static void print_usage(void)
{
	fprintf(stderr, "Usage: alert [params] \"Alert Message\"\nType alert --help for more information\n\n");
}

static void on_response(AdwAlertDialog *dialog, const char *response, gpointer user_data)
{
	(void)dialog;
	AlertWait *wait = (AlertWait *)user_data;
	if(wait->answered)
		return;
	wait->answered = TRUE;
	if(strcmp(response, "cancel") == 0)
		wait->result = kAlertCancel;
	else if(strcmp(response, "other") == 0)
		wait->result = kAlertOther;
	else
		wait->result = kAlertOK;
	g_main_loop_quit(wait->loop);
}

// The dialog's window went without an answer (closed from outside): as Escape would answer
static void on_closed(AdwDialog *dialog, gpointer user_data)
{
	(void)dialog;
	AlertWait *wait = (AlertWait *)user_data;
	if(!wait->answered)
		g_main_loop_quit(wait->loop);
}

static gboolean on_timeout(gpointer user_data)
{
	AlertWait *wait = (AlertWait *)user_data;
	wait->timeoutSource = 0; // removed by returning G_SOURCE_REMOVE
	if(!wait->answered)
	{
		wait->answered = TRUE;
		wait->result = kAlertTimedOut;
		g_main_loop_quit(wait->loop);
	}
	return G_SOURCE_REMOVE;
}

int main(int argc, const char *argv[])
{
	double timeout = 0.0;
	const char *title = "Alert";
	const char *message = "";
	const char *okTitle = "OK";
	const char *cancelTitle = NULL;
	const char *otherTitle = NULL;
	gboolean stopLevel = FALSE;

	if((argc == 1) || ((argc > 1) && ((strcmp(argv[1], "--help") == 0) || (strcmp(argv[1], "-h") == 0))))
	{
		print_help();
		return kAlertError;
	}

	// key and value pairs, then the message last
	int paramIndex = 1;
	int messageIndex = argc - 1;
	while(paramIndex < messageIndex)
	{
		const char *param = argv[paramIndex++];
		const char *value = argv[paramIndex++]; // at most argv[messageIndex], never past argv's end
		if((strcmp(param, "-t") == 0) || (strcmp(param, "--title") == 0))
			title = value;
		else if((strcmp(param, "-b0") == 0) || (strcmp(param, "--ok") == 0))
			okTitle = value;
		else if((strcmp(param, "-b1") == 0) || (strcmp(param, "--cancel") == 0))
			cancelTitle = value;
		else if((strcmp(param, "-b2") == 0) || (strcmp(param, "--other") == 0))
			otherTitle = value;
		else if((strcmp(param, "-o") == 0) || (strcmp(param, "--timeout") == 0))
			timeout = strtod(value, NULL);
		else if((strcmp(param, "-l") == 0) || (strcmp(param, "--level") == 0))
		{
			// The levels macOS takes; an unknown name leaves the earlier one, as there. Only stop has a
			// look here
			if((strcmp(value, "plain") == 0) || (strcmp(value, "note") == 0) || (strcmp(value, "caution") == 0))
				stopLevel = FALSE;
			else if(strcmp(value, "stop") == 0)
				stopLevel = TRUE;
		}
		else
		{
			print_usage();
			return kAlertError;
		}
	}
	if(paramIndex == messageIndex)
		message = argv[messageIndex];

	g_set_prgname("alert"); // before GTK starts: the window's application id
	if(!gtk_init_check())
	{
		fprintf(stderr, "alert: no desktop session to show the alert in (WAYLAND_DISPLAY or DISPLAY): %s\n", message);
		return kAlertError;
	}
	adw_init();

	AdwDialog *dialog = adw_alert_dialog_new(title, (message[0] != '\0') ? message : NULL);
	g_object_ref_sink(dialog); // ours until the answer is read
	adw_dialog_set_title(dialog, title);
	// A window of its own is as narrow as the dialog, which then stacks its buttons; the wide layout
	// keeps them side by side in macOS's order when they fit
	adw_alert_dialog_set_prefer_wide_layout(ADW_ALERT_DIALOG(dialog), TRUE);
	if(otherTitle != NULL)
		adw_alert_dialog_add_response(ADW_ALERT_DIALOG(dialog), "other", otherTitle);
	if(cancelTitle != NULL)
		adw_alert_dialog_add_response(ADW_ALERT_DIALOG(dialog), "cancel", cancelTitle);
	adw_alert_dialog_add_response(ADW_ALERT_DIALOG(dialog), "ok", okTitle);
	// Red for a stop alert that offers a way out: the risky choice. An OK-only stop alert (an error
	// message) keeps the suggested look, as OK destroys nothing there
	adw_alert_dialog_set_response_appearance(ADW_ALERT_DIALOG(dialog), "ok",
		(stopLevel && (cancelTitle != NULL)) ? ADW_RESPONSE_DESTRUCTIVE : ADW_RESPONSE_SUGGESTED);
	adw_alert_dialog_set_default_response(ADW_ALERT_DIALOG(dialog), "ok");
	adw_alert_dialog_set_close_response(ADW_ALERT_DIALOG(dialog), (cancelTitle != NULL) ? "cancel" : "ok");

	AlertWait wait = { g_main_loop_new(NULL, FALSE), (cancelTitle != NULL) ? kAlertCancel : kAlertOK, FALSE, 0 };
	g_signal_connect(dialog, "response", G_CALLBACK(on_response), &wait);
	g_signal_connect(dialog, "closed", G_CALLBACK(on_closed), &wait);
	if(timeout > 0.0)
	{
		double milliseconds = timeout * 1000.0;
		if(milliseconds > (double)G_MAXUINT)
			milliseconds = (double)G_MAXUINT;
		wait.timeoutSource = g_timeout_add((guint)milliseconds, on_timeout, &wait);
	}

	adw_dialog_present(dialog, NULL); // no parent: the dialog gets a window of its own
	g_main_loop_run(wait.loop);

	if(wait.timeoutSource != 0)
		g_source_remove(wait.timeoutSource);
	if(wait.result == kAlertTimedOut)
		adw_dialog_force_close(dialog); // still open; an answered dialog has closed itself
	g_object_unref(dialog);
	g_main_loop_unref(wait.loop);
	return wait.result;
}
