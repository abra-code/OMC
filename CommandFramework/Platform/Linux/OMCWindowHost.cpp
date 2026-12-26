//
//  OMCWindowHost.cpp (Linux)
//  Abracode
//
//  The Linux implementation of Platform/OMCWindowHost.h: an AdwApplicationWindow of the applet's
//  application (EntryPoints/Linux/OMCAppletMain.cpp), filled with the ActionUI document by
//  actionUILoadIntoHostWindowFromURL, which builds its header bar, toasts and the document's modals
//  and registers the window under its UUID. The rules are the macOS host's
//  (Platform/Apple/OMCWindowHost.mm): a window is counted once it is shown until it closes; Close()
//  and the destructor do not run the closed-by-user callback; a callback runs from a copy, since it
//  may delete the window object; the document's model stays until the destructor removes it (unless
//  the spec keeps it).
//  Where Linux differs:
//  - placement, cascading, levels: a Wayland desktop places windows itself; a floating window is
//    kept above the app's active window (transient), nothing more;
//  - sizes: the layout area is below ActionUI's header bar, whose height ActionUI measured when it
//    filled the window (actionUIGetWindowBarsHeight), added to a content or layout size;
//  - the saved frame (frameAutosaveName) is not kept yet (the design note's question 3);
//  - a maximum size: GTK 4 windows have none. A document whose root frame declares the same minimum
//    and maximum height (or width) gets a window the mouse resizes in the other direction only
//    (OMCEdgeResizer); a maximum above the minimum has no effect;
//  - a modal run is a nested GLib main loop, with the window modal over the app's active window.
//  Main thread only.
//

#include "OMCWindowHost.h"
#include "OMCActionUIDeclaredMaximum.h"
#include "Linux/OMCModalLoop.h"
#include "OMCEngineBundle.h"
#include "OMCLog.h"
#include "ACFString.h"
#include "CFObj.h"
#include "ActionUIC.h"
#include <adwaita.h>
#include <cstring>
#include <string>

namespace
{

int sOpenHostedWindowCount = 0;

// The height of the bars ActionUI put above the layout area (its header bar, a subtitle line), as
// it measured them when it filled the window: what a size below the bars adds to make the window's
int
BarsHeight(CFStringRef inWindowUUID)
{
	std::string uuid = ACFStringToUTF8(inWindowUUID);
	double height = actionUIGetWindowBarsHeight(uuid.c_str());
	return (height > 0) ? (int)height : 0;
}

// Resizing a window by its edges in one direction only. GTK 4 has no maximum size to give the
// desktop, and ignores a smaller size the window answers while it is resized, but an edge drag
// starts inside the application: GTK shows a resize cursor over the edge and asks the desktop for
// the resize on the press. This takes the press first: an edge of the direction that is kept does
// nothing, a corner resizes in the other direction only. The cursor says so too. Resizing by other
// means (the desktop's keyboard and modifier-key resizing, tiling, maximizing) is the desktop's.
class OMCEdgeResizer
{
public:
	// Adds the controllers to inWindow, which owns them, and this object, deleted after them
	static void				Attach(GtkWindow *inWindow, bool inKeepsHeight)
							{
								OMCEdgeResizer *self = new OMCEdgeResizer(inWindow, inKeepsHeight);
								g_object_set_data_full(G_OBJECT(inWindow), "omc-one-way-resize", self,
									[](gpointer inSelf) { delete static_cast<OMCEdgeResizer *>(inSelf); });
								// Bubble phase: after GTK's own handler, which sets the edge's cursor in the capture phase
								GtkEventController *motion = gtk_event_controller_motion_new();
								self->mMotion = GTK_EVENT_CONTROLLER_MOTION(motion);
								gtk_event_controller_set_name(motion, "omc-one-way-resize-cursor");
								gtk_event_controller_set_propagation_phase(motion, GTK_PHASE_BUBBLE);
								g_signal_connect(motion, "enter", G_CALLBACK(OnMotion), self);
								g_signal_connect(motion, "motion", G_CALLBACK(OnMotion), self);
								g_signal_connect(motion, "leave", G_CALLBACK(OnLeave), self);
								gtk_widget_add_controller(GTK_WIDGET(inWindow), motion);
								// Capture phase: before GTK's own gesture, which starts the resize in the bubble phase
								GtkGesture *press = gtk_gesture_click_new();
								gtk_event_controller_set_name(GTK_EVENT_CONTROLLER(press), "omc-one-way-resize");
								gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(press), GTK_PHASE_CAPTURE);
								g_signal_connect(press, "pressed", G_CALLBACK(OnPressed), self);
								gtk_widget_add_controller(GTK_WIDGET(inWindow), GTK_EVENT_CONTROLLER(press));
							}

private:
							OMCEdgeResizer(GtkWindow *inWindow, bool inKeepsHeight)
								: mWindow(inWindow), mKeepsHeight(inKeepsHeight) { }

	enum class Edge { none, kept, start, end }; // start, end: the edge that resizes (west or north, east or south)

	// The edge under the pointer, from the cursor GTK chose for it
	Edge					FindEdge(GdkSurface *inSurface, GdkDevice *inDevice) const
							{
								GdkCursor *cursor = gdk_surface_get_device_cursor(inSurface, inDevice);
								const char *name = (cursor != nullptr) ? gdk_cursor_get_name(cursor) : nullptr;
								if(name == nullptr)
									return Edge::none;
								static const struct { const char *name; Edge horizontal; Edge vertical; } sEdges[] =
								{
									{"n-resize", Edge::kept, Edge::start}, {"s-resize", Edge::kept, Edge::end},
									{"w-resize", Edge::start, Edge::kept}, {"e-resize", Edge::end, Edge::kept},
									{"nw-resize", Edge::start, Edge::start}, {"ne-resize", Edge::end, Edge::start},
									{"sw-resize", Edge::start, Edge::end}, {"se-resize", Edge::end, Edge::end}
								};
								for(const auto &edge : sEdges)
								{
									if(strcmp(edge.name, name) == 0)
										return mKeepsHeight ? edge.horizontal : edge.vertical;
								}
								return Edge::none;
							}

	static void				OnMotion(GtkEventControllerMotion *inMotion, double, double, gpointer inSelf)
							{
								OMCEdgeResizer *self = static_cast<OMCEdgeResizer *>(inSelf);
								self->mEdge = Edge::none;
								GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(self->mWindow));
								GdkDevice *device = gtk_event_controller_get_current_event_device(GTK_EVENT_CONTROLLER(inMotion));
								// The pointer is over the window itself, not a widget in it (whose cursor is its own)
								if( (surface == nullptr) || (device == nullptr) || !gtk_event_controller_motion_is_pointer(inMotion) )
									return;
								self->mEdge = self->FindEdge(surface, device);
								if(self->mEdge == Edge::none)
									return;
								const char *name = "default";
								if(self->mEdge != Edge::kept)
								{
									bool isStart = (self->mEdge == Edge::start);
									name = self->mKeepsHeight ? (isStart ? "w-resize" : "e-resize") : (isStart ? "n-resize" : "s-resize");
								}
								GdkCursor *cursor = gdk_cursor_new_from_name(name, nullptr);
								gdk_surface_set_device_cursor(surface, device, cursor);
								if(cursor != nullptr)
									g_object_unref(cursor);
							}

	static void				OnLeave(GtkEventControllerMotion *, gpointer inSelf)
							{
								static_cast<OMCEdgeResizer *>(inSelf)->mEdge = Edge::none;
							}

	static void				OnPressed(GtkGestureClick *inPress, int, double, double, gpointer inSelf)
							{
								OMCEdgeResizer *self = static_cast<OMCEdgeResizer *>(inSelf);
								GdkEvent *event = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(inPress));
								GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(self->mWindow));
								if( (self->mEdge == Edge::none) || (event == nullptr) || (surface == nullptr) )
									return;
								// The edge can be out of date: no motion is reported while a press on a kept edge is
								// held, so the pointer may be over the content now, and a touch has no pointer at all
								if( !gtk_event_controller_motion_is_pointer(self->mMotion) || (gdk_event_get_event_type(event) != GDK_BUTTON_PRESS) )
									return;
								gtk_gesture_set_state(GTK_GESTURE(inPress), GTK_EVENT_SEQUENCE_CLAIMED);
								if(self->mEdge == Edge::kept)
									return;
								bool isStart = (self->mEdge == Edge::start);
								GdkSurfaceEdge edge = self->mKeepsHeight ? (isStart ? GDK_SURFACE_EDGE_WEST : GDK_SURFACE_EDGE_EAST)
																		: (isStart ? GDK_SURFACE_EDGE_NORTH : GDK_SURFACE_EDGE_SOUTH);
								double x = 0;
								double y = 0;
								gdk_event_get_position(event, &x, &y);
								gdk_toplevel_begin_resize(GDK_TOPLEVEL(surface), edge, gdk_event_get_device(event), GDK_BUTTON_PRIMARY,
														x, y, gdk_event_get_time(event));
								// The release goes to the desktop: without this the next press would not count as one
								gtk_event_controller_reset(GTK_EVENT_CONTROLLER(inPress));
							}

	GtkWindow *				mWindow; // not retained: it owns this
	GtkEventControllerMotion *	mMotion {nullptr}; // the window's too
	bool					mKeepsHeight; // else the width
	Edge					mEdge {Edge::none};
};

class OMCLinuxHostedWindow : public OMCHostedWindow
{
public:
							OMCLinuxHostedWindow(GtkWindow *inWindow, CFStringRef inWindowUUID, const OMCHostedWindowSpec &inSpec,
												std::function<void()> inOnClosedByUser)
								: mWindow(GTK_WINDOW(g_object_ref(inWindow))), mWindowUUID(inWindowUUID, kCFObjRetain),
								mOnClosedByUser(std::move(inOnClosedByUser)), mSpec(inSpec)
							{
								// only the sizes and flags are kept: the references are not retained
								// (a document's own size limits need its file only here)
								if(mSpec.sizeLimitsFromDocument)
									mDeclaredMaximum = OMCGetActionUIDeclaredMaximum(mSpec.documentURL, {CFSTR("linux")});
								mSpec.documentName = nullptr;
								mSpec.documentURL = nullptr;
								mSpec.windowUUID = nullptr;
								mSpec.title = nullptr;
								mSpec.frameAutosaveName = nullptr;
								g_signal_connect(mWindow, "close-request", G_CALLBACK(OnCloseRequest), this);
								g_signal_connect(mWindow, "notify::is-active", G_CALLBACK(OnActiveChanged), this);
								g_signal_connect(mWindow, "map", G_CALLBACK(OnMap), this);
								// Ctrl+W closes a closable window, as Command-W does on macOS (GtkWindow's own
								// window.close action, which asks close-request)
								if(mSpec.closable)
								{
									GtkEventController *shortcuts = gtk_shortcut_controller_new();
									gtk_shortcut_controller_add_shortcut(GTK_SHORTCUT_CONTROLLER(shortcuts),
										gtk_shortcut_new(gtk_shortcut_trigger_parse_string("<Control>w"), gtk_named_action_new("window.close")));
									gtk_widget_add_controller(GTK_WIDGET(mWindow), shortcuts);
								}
							}

	virtual					~OMCLinuxHostedWindow() override
							{
								g_signal_handlers_disconnect_by_data(mWindow, this);
								Close();
								g_object_unref(mWindow);
								if(mSpec.removesModelWhenDestroyed)
								{
									std::string uuid = ACFStringToUTF8(mWindowUUID);
									actionUIRemoveWindow(uuid.c_str());
								}
							}

	virtual CFStringRef		GetWindowUUID() const override { return mWindowUUID; }

	virtual void			Show() override
							{
								if(mClosed)
									return;
								if(!mShown)
								{
									mShown = true;
									sOpenHostedWindowCount++;
								}
								gtk_window_present(mWindow);
							}

	virtual void			SizeToContent() override
							{
								if(mClosed || mShown)
									return;
								// -1: the content's natural size, in each dimension the spec left at 0
								int width = 0;
								int height = 0;
								gtk_window_get_default_size(mWindow, &width, &height);
								gtk_window_set_default_size(mWindow, (mSpec.contentWidth > 0) ? width : -1, (mSpec.contentHeight > 0) ? height : -1);
							}

	virtual void			Close() override
							{
								if(mClosed)
									return;
								MarkClosed(); // before the window goes: its close request then knows it was not the user
								gtk_window_destroy(mWindow);
							}

	virtual void			SetRepresentedFile(CFURLRef inFileURL) override
							{
								if(inFileURL == nullptr)
									return;
								CFObj<CFStringRef> name(CFURLCopyLastPathComponent(inFileURL));
								SetTitle(name);
							}

	virtual void			SetTitle(CFStringRef inTitle) override
							{
								if(inTitle == nullptr)
									return;
								std::string title = ACFStringToUTF8(inTitle);
								gtk_window_set_title(mWindow, title.c_str());
							}

	virtual bool			IsKey() const override { return !mClosed && gtk_window_is_active(mWindow); }

	virtual void			SetTopLeftPosition(double inLeft, double inTop) override
							{
								(void)inLeft; // the desktop places windows (Wayland)
								(void)inTop;
							}

	virtual void			SetLayoutSize(double inWidth, double inHeight) override
							{
								if(mClosed || (inWidth <= 0) || (inHeight <= 0))
									return;
								if(mKeptWidth > 0)
									inWidth = mKeptWidth;
								if(mKeptHeight > 0)
									inHeight = mKeptHeight;
								gtk_window_set_default_size(mWindow, (int)inWidth, (int)inHeight + BarsHeight(mWindowUUID));
							}

	virtual void			SetKeyChangeCallbacks(std::function<void()> inOnBecameKey, std::function<void()> inOnResignedKey) override
							{
								mOnBecameKey = std::move(inOnBecameKey);
								mOnResignedKey = std::move(inOnResignedKey);
							}

	virtual void *			GetNativeWindow() const override { return mWindow; }

	virtual void			RunModal() override
							{
								if(mClosed || (mModalLoop != nullptr))
									return;
								GtkApplication *app = gtk_window_get_application(mWindow);
								GtkWindow *active = (app != nullptr) ? gtk_application_get_active_window(app) : nullptr;
								if((active != nullptr) && (active != mWindow))
									gtk_window_set_transient_for(mWindow, active);
								gtk_window_set_modal(mWindow, TRUE);
								Show();
								// Showing may run the key callback (an activation subcommand), which may close
								// the window: a run would then wait for nothing
								if(mClosed)
									return;
								mModalLoop = g_main_loop_new(nullptr, FALSE);
								OMCRunModalLoop(mModalLoop); // a quit ends it too (OMCModalLoop.h)
								g_main_loop_unref(mModalLoop);
								mModalLoop = nullptr;
								if(!mClosed)
									gtk_window_set_modal(mWindow, FALSE);
							}

	virtual void			EndModal() override
							{
								if((mModalLoop != nullptr) && g_main_loop_is_running(mModalLoop))
									g_main_loop_quit(mModalLoop);
							}

private:
	void					MarkClosed()
							{
								EndModal();
								mClosed = true;
								if(mShown)
								{
									mShown = false;
									sOpenHostedWindowCount--;
								}
							}

	// The user closed the window (its close button, Ctrl+W, the desktop, or a close by other code):
	// the closed-by-user callback, then the window goes (false lets GTK destroy it). A window that is
	// not closable refuses: only the engine closes it (Close), as the progress window on macOS has
	// no close button and no Command-W.
	static gboolean			OnCloseRequest(GtkWindow *inWindow, gpointer inSelf)
							{
								(void)inWindow;
								OMCLinuxHostedWindow *self = static_cast<OMCLinuxHostedWindow *>(inSelf);
								if(self->mClosed)
									return FALSE;
								if(!self->mSpec.closable)
									return TRUE;
								self->MarkClosed();
								// a copy: the callback may delete self, and with it the member while it runs;
								// self's destructor then finds it closed and leaves the window to GTK, which
								// destroys it after this
								std::function<void()> callback = self->mOnClosedByUser;
								if(callback)
									callback(); // may delete self
								return FALSE;
							}

	static void				OnActiveChanged(GObject *inWindow, GParamSpec *, gpointer inSelf)
							{
								OMCLinuxHostedWindow *self = static_cast<OMCLinuxHostedWindow *>(inSelf);
								if(self->mClosed)
									return;
								// a copy: the callback may delete self, and with it the member while it runs
								std::function<void()> callback = gtk_window_is_active(GTK_WINDOW(inWindow)) ? self->mOnBecameKey : self->mOnResignedKey;
								if(callback)
									callback(); // may delete self
							}

	// The first time the window is on screen: the document's size limits can be read now (GTK
	// measures styled widgets only)
	static void				OnMap(GtkWidget *inWindow, gpointer inSelf)
							{
								(void)inWindow;
								OMCLinuxHostedWindow *self = static_cast<OMCLinuxHostedWindow *>(inSelf);
								if(self->mLimitsApplied || !self->mSpec.sizeLimitsFromDocument)
									return;
								self->mLimitsApplied = true;
								self->ApplyDocumentSizeLimits();
							}

	// A document whose minimum and maximum are the same makes a window of fixed size, as on macOS.
	// The minimum needs nothing: GTK keeps a window at least as large as its content's measured
	// minimum plus the bars (and a size request here would defeat the scrolling ActionUI gives a
	// document larger than the screen). GTK 4 has no maximum window size, but a declared height (or
	// width) that is the same as the minimum is kept as the mouse resizes the window.
	void					ApplyDocumentSizeLimits()
							{
								std::string uuid = ACFStringToUTF8(mWindowUUID);
								double minWidth = 0, minHeight = 0, maxWidth = 0, maxHeight = 0;
								if(!actionUIGetContentSizeLimits(uuid.c_str(), &minWidth, &minHeight, &maxWidth, &maxHeight))
									return;
								if((minWidth <= 10.0) || (minHeight <= 10.0))
									return; // as macOS: no limits worth keeping
								bool isFixedSize = ((maxWidth - minWidth) < 1.0) && ((maxHeight - minHeight) < 1.0);
								if(isFixedSize)
								{
									gtk_window_set_resizable(mWindow, FALSE);
									return;
								}
								if(mDeclaredMaximum.height && ((maxHeight - minHeight) < 1.0))
									mKeptHeight = maxHeight;
								else if(mDeclaredMaximum.width && ((maxWidth - minWidth) < 1.0))
									mKeptWidth = maxWidth;
								if((mKeptHeight <= 0) && (mKeptWidth <= 0))
									return;
								// ActionUI opens a window whose content can grow at a comfortable height, also when
								// the document's maximum is less: the window would keep that height
								int width = 0;
								int height = 0;
								gtk_window_get_default_size(mWindow, &width, &height);
								SetLayoutSize(width, height - BarsHeight(mWindowUUID));
								if(gtk_window_get_resizable(mWindow))
									OMCEdgeResizer::Attach(mWindow, mKeptHeight > 0);
							}

	GtkWindow *				mWindow;
	CFObj<CFStringRef>		mWindowUUID;
	std::function<void()>	mOnClosedByUser;
	std::function<void()>	mOnBecameKey;
	std::function<void()>	mOnResignedKey;
	OMCHostedWindowSpec		mSpec;
	GMainLoop *				mModalLoop {nullptr};
	bool					mShown {false};
	bool					mClosed {false};
	bool					mLimitsApplied {false};
	OMCDeclaredMaximum		mDeclaredMaximum;
	double					mKeptWidth {0};		// the layout width, or height, the window keeps; 0: it changes
	double					mKeptHeight {0};
};

// The document's file path, from the spec's URL or the engine's resource of that name
std::string
DocumentPath(const OMCHostedWindowSpec &inSpec)
{
	CFObj<CFURLRef> documentURL;
	if(inSpec.documentURL != nullptr)
	{
		documentURL.Adopt(inSpec.documentURL, kCFObjRetain);
	}
	else if(inSpec.documentName != nullptr)
	{
		CFBundleRef engineBundle = OMCGetEngineBundle();
		if(engineBundle != nullptr)
			documentURL.Adopt(CFBundleCopyResourceURL(engineBundle, inSpec.documentName, CFSTR("json"), nullptr));
		if(documentURL == nullptr)
			OMCLogMessage("the built-in document %s is missing from the engine's bundle", OMCLogCString(inSpec.documentName).c_str());
	}
	char path[PATH_MAX];
	if((documentURL == nullptr) || !CFURLGetFileSystemRepresentation(documentURL, true, (UInt8 *)path, sizeof(path)))
		return std::string();
	return path;
}

} // namespace

std::unique_ptr<OMCHostedWindow>
OMCCreateHostedWindow(const OMCHostedWindowSpec &inSpec, std::function<void()> inOnClosedByUser)
{
	std::string documentPath = DocumentPath(inSpec);
	if(documentPath.empty())
		return nullptr;

	GApplication *app = g_application_get_default();
	if(!GTK_IS_APPLICATION(app))
	{
		OMCLogMessage("no window for %s: the process has no GTK application", documentPath.c_str());
		return nullptr;
	}

	CFObj<CFStringRef> windowUUID;
	if(inSpec.windowUUID != nullptr)
	{
		windowUUID.Adopt(inSpec.windowUUID, kCFObjRetain);
	}
	else
	{
		CFObj<CFUUIDRef> uuid(CFUUIDCreate(kCFAllocatorDefault));
		windowUUID.Adopt(CFUUIDCreateString(kCFAllocatorDefault, uuid));
	}
	std::string uuidText = ACFStringToUTF8(windowUUID);

	GtkWidget *window = adw_application_window_new(GTK_APPLICATION(app));
	g_object_ref(window); // not floating (GTK's toplevel list holds it): a reference of ours until the hosted window takes its own
	if(!actionUILoadIntoHostWindowFromURL(window, documentPath.c_str(), uuidText.c_str(), nullptr))
	{
		OMCLogMessage("cannot load the ActionUI document %s", documentPath.c_str());
		gtk_window_destroy(GTK_WINDOW(window));
		g_object_unref(window);
		return nullptr;
	}

	if(inSpec.title != nullptr)
	{
		std::string title = ACFStringToUTF8(inSpec.title);
		gtk_window_set_title(GTK_WINDOW(window), title.c_str());
	}
	gtk_window_set_deletable(GTK_WINDOW(window), inSpec.closable);
	gtk_window_set_resizable(GTK_WINDOW(window), inSpec.resizable);
	if((inSpec.contentWidth > 0) || (inSpec.contentHeight > 0))
	{
		// The spec's content size is the layout area's, below the bars: the bars' height is added
		int width = 0;
		int height = 0;
		gtk_window_get_default_size(GTK_WINDOW(window), &width, &height);
		gtk_window_set_default_size(GTK_WINDOW(window), (inSpec.contentWidth > 0) ? (int)inSpec.contentWidth : width,
									(inSpec.contentHeight > 0) ? (int)inSpec.contentHeight + BarsHeight(windowUUID) : height);
	}
	if(inSpec.level != OMCHostedWindowLevel::normal)
	{
		GtkWindow *active = gtk_application_get_active_window(GTK_APPLICATION(app));
		if((active != nullptr) && (active != GTK_WINDOW(window)))
			gtk_window_set_transient_for(GTK_WINDOW(window), active);
	}

	std::unique_ptr<OMCHostedWindow> hosted(new OMCLinuxHostedWindow(GTK_WINDOW(window), windowUUID, inSpec, std::move(inOnClosedByUser)));
	g_object_unref(window); // the hosted window keeps its own reference
	return hosted;
}

void
OMCResetHostedWindowCascading()
{
	// nothing to reset: the desktop places windows
}

int
OMCOpenHostedWindowCount()
{
	return sOpenHostedWindowCount;
}
