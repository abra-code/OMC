//
//  OMCActionUIWindowTests.m
//  CommandTests
//
//  Pin tests for the window an ActionUI command opens (OMCActionUIWindow.cpp and the window host),
//  written before its logic moved to C++: where the title comes from, the size limits taken from
//  the content, a fixed-size window, a floating panel, and the frame: centered the first time,
//  restored from its autosave name after that. Also the window's toolbar for a TabView and
//  NavigationSplitView root (a regression of OMC 5.6.0).
//
//  The fixture is TestBundles/ActionUI-Window.omc. Each window is found by its frame autosave name,
//  "OMC.<JSON_NAME>". The window opened on a file (title from the file) is not tested here: in an
//  XCTest run the engine would add that file to the user's real recent documents.
//
//  The maximum size is held only on an axis where the root frame declares one: SwiftUI's hosting
//  view sets contentMaxSize to no limit at every layout, and the host's windows keep the declared
//  maximum (HeldMaxContentSize in Platform/Apple/OMCWindowHost.mm). The tests therefore read it
//  after further layouts, not only when the window opens.
//

#import <AppKit/AppKit.h>
#import "OMCTestCase.h"
#import "OMCCommandExecutor.h"
#import "OMCBundleTestHelper.h"
#import "OMCTestExecutionObserver.h"

#if CURRENT_OMC_VERSION >= 50000

static NSString * const kFixedAutosaveName = @"OMC.WindowFixed";
static NSString * const kFlexibleAutosaveName = @"OMC.WindowFlexible";
static NSString * const kFloatingAutosaveName = @"OMC.WindowFloating";
static NSString * const kSplitTabsAutosaveName = @"OMC.WindowSplitTabs";
static NSString * const kFixedHeightAutosaveName = @"OMC.WindowFixedHeight";
static NSString * const kMaximumToolbarAutosaveName = @"OMC.WindowMaximumToolbar";
static NSString * const kNaturalHeightAutosaveName = @"OMC.WindowNaturalHeight";
static NSString * const kIgnoredFrameAutosaveName = @"OMC.WindowIgnoredFrame";

// What the INVOKE test's messages recorded (see the categories at the end of the file)
static NSMutableArray<NSString *> *sRecordedInvokes = nil;

static BOOL OMCWindowNearlyEqual(CGFloat a, CGFloat b) {
    return fabs(a - b) < 0.5;
}

@interface OMCActionUIWindowTests : XCTestCase
@property (nonatomic, copy) NSString *bundlePath;
@end

@implementation OMCActionUIWindowTests

#pragma mark - Helpers

// The key under which NSWindow keeps a frame autosaved under `name`
static NSString *FrameDefaultsKey(NSString *name) {
    return [@"NSWindow Frame " stringByAppendingString:name];
}

- (void)removeSavedFrames {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *name in @[kFixedAutosaveName, kFlexibleAutosaveName, kFloatingAutosaveName, kSplitTabsAutosaveName,
                             kFixedHeightAutosaveName, kMaximumToolbarAutosaveName, kNaturalHeightAutosaveName,
                             kIgnoredFrameAutosaveName])
        [defaults removeObjectForKey:FrameDefaultsKey(name)];
}

- (void)setUp {
    [super setUp];
    NSURL *bundleURL = [OMCBundleTestHelper testBundleURL:@"ActionUI-Window"];
    XCTAssertNotNil(bundleURL, @"ActionUI-Window.omc should be in the test resources");
    self.bundlePath = [bundleURL path];
    [self removeSavedFrames];
}

- (void)tearDown {
    [self removeSavedFrames];
    [super tearDown];
}

- (void)spinUntil:(BOOL (^)(void))condition timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition() && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
}

- (NSWindow *)visibleWindowNamed:(NSString *)autosaveName {
    for (NSWindow *window in [NSApp windows]) {
        if (window.isVisible && [window.frameAutosaveName isEqualToString:autosaveName])
            return window;
    }
    return nil;
}

// Runs a command of the fixture; its first output line is its window's UUID when it opens one
- (NSString *)runCommand:(NSString *)nameOrID context:(id)context {
    OMCTestExecutionObserver *observer = OMCTestExecutionObserver.new;
    OSStatus err = [OMCCommandExecutor runCommand:nameOrID
                                   forCommandFile:self.bundlePath
                                      withContext:context
                                     useNavDialog:NO
                                         allowKeyWindowSubcommand:NO
                                         delegate:observer];
    XCTAssertEqual(err, noErr, @"Should execute %@", nameOrID);
    XCTAssertTrue([observer waitForCompletionWithTimeout:kDefaultExecutionTimeout], @"%@ should complete", nameOrID);
    NSString *firstLine = [observer waitForFirstOutputLineWithTimeout:1.0];
    return [firstLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

// Opens the window of a fixture command and returns it, found by its autosave name
- (NSWindow *)openWindowWithCommand:(NSString *)name autosaveName:(NSString *)autosaveName uuid:(NSString **)outUUID {
    NSString *uuid = [self runCommand:name context:nil];
    XCTAssertTrue(uuid.length > 0, @"%@ should print its window's UUID", name);
    __block NSWindow *window = nil;
    [self spinUntil:^BOOL{ window = [self visibleWindowNamed:autosaveName]; return window != nil; } timeout:5.0];
    XCTAssertNotNil(window, @"%@ should open its window", name);
    if (outUUID != NULL)
        *outUUID = uuid;
    return window;
}

- (void)closeWindowWithUUID:(NSString *)uuid autosaveName:(NSString *)autosaveName {
    (void)[self runCommand:@"window.close" context:uuid];
    [self spinUntil:^BOOL{ return [self visibleWindowNamed:autosaveName] == nil; } timeout:5.0];
    XCTAssertNil([self visibleWindowNamed:autosaveName], @"the window should close");
}

// The part of the content view under the titlebar: the content view spans the full window height
// (NSWindowStyleMaskFullSizeContentView), the layout area does not
static CGFloat TitlebarHeight(NSWindow *window) {
    return NSHeight(window.contentView.frame) - NSHeight(window.contentLayoutRect);
}

#pragma mark - Title

- (void)testWindowTitleComesFromWINDOW_TITLE {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window With A Title" autosaveName:kFixedAutosaveName uuid:&uuid];
    XCTAssertEqualObjects(window.title, @"A Title Of Its Own");
    [self closeWindowWithUUID:uuid autosaveName:kFixedAutosaveName];
}

- (void)testWindowTitleIsTheCommandNameWithoutWINDOW_TITLE {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Named By Its Command" autosaveName:kFlexibleAutosaveName uuid:&uuid];
    XCTAssertEqualObjects(window.title, @"Named By Its Command");
    XCTAssertNil(window.representedURL, @"a window opened on no file represents none");
    [self closeWindowWithUUID:uuid autosaveName:kFlexibleAutosaveName];
}

- (void)testOmcDialogControlSetsTheWindowTitle {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window With A Title" autosaveName:kFixedAutosaveName uuid:&uuid];
    (void)[self runCommand:@"window.retitle" context:uuid];
    // omc_dialog_control's message arrives through the dialog's port
    [self spinUntil:^BOOL{ return [window.title isEqualToString:@"Retitled By A Handler"]; } timeout:5.0];
    XCTAssertEqualObjects(window.title, @"Retitled By A Handler",
                          @"omc_dialog_control <window> omc_window <text> sets the title");
    [self closeWindowWithUUID:uuid autosaveName:kFixedAutosaveName];
}

#pragma mark - Size

- (void)testFixedSizeContentMakesAFixedSizeWindow {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window With A Title" autosaveName:kFixedAutosaveName uuid:&uuid];
    CGFloat titlebar = TitlebarHeight(window);
    XCTAssertTrue((window.styleMask & NSWindowStyleMaskResizable) == 0,
                  @"a root with an exact width and height gives a window the user cannot resize");
    XCTAssertTrue(OMCWindowNearlyEqual(window.contentMinSize.width, 320.0), @"min width %g", window.contentMinSize.width);
    XCTAssertTrue(OMCWindowNearlyEqual(window.contentMinSize.height, 180.0 + titlebar),
                  @"min height %g is the content's 180 plus the titlebar's %g", window.contentMinSize.height, titlebar);
    XCTAssertTrue(OMCWindowNearlyEqual(NSWidth(window.contentLayoutRect), 320.0), @"layout width %g", NSWidth(window.contentLayoutRect));
    XCTAssertTrue(OMCWindowNearlyEqual(NSHeight(window.contentLayoutRect), 180.0), @"layout height %g", NSHeight(window.contentLayoutRect));
    [self closeWindowWithUUID:uuid autosaveName:kFixedAutosaveName];
}

- (void)testFlexibleContentSetsTheWindowSizeLimits {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Named By Its Command" autosaveName:kFlexibleAutosaveName uuid:&uuid];
    CGFloat titlebar = TitlebarHeight(window);
    XCTAssertTrue((window.styleMask & NSWindowStyleMaskResizable) != 0, @"flexible content gives a resizable window");
    XCTAssertTrue((window.styleMask & NSWindowStyleMaskMiniaturizable) != 0, @"a regular non-blocking window minimizes");
    XCTAssertTrue((window.styleMask & NSWindowStyleMaskFullSizeContentView) != 0, @"the content view spans the titlebar");
    XCTAssertTrue(OMCWindowNearlyEqual(window.contentMinSize.width, 300.0), @"min width %g", window.contentMinSize.width);
    XCTAssertTrue(OMCWindowNearlyEqual(window.contentMinSize.height, 150.0 + titlebar),
                  @"min height %g is the content's 150 plus the titlebar's %g", window.contentMinSize.height, titlebar);
    [self closeWindowWithUUID:uuid autosaveName:kFlexibleAutosaveName];
}

// Lets SwiftUI lay the window out again, with a change of width, and set its limits again
- (void)layOutAgain:(NSWindow *)window {
    for (int pass = 0; pass < 3; pass++) {
        NSRect frame = window.frame;
        frame.size.width += 10.0;
        [window setFrame:frame display:YES];
        window.contentView.needsUpdateConstraints = YES;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
}

// The fixture's frame has the maximum only in "frame:macos"
- (void)testADeclaredMaximumHeightIsKept {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window Fixed Height" autosaveName:kFixedHeightAutosaveName uuid:&uuid];
    CGFloat titlebar = TitlebarHeight(window);
    [self layOutAgain:window];
    XCTAssertTrue((window.styleMask & NSWindowStyleMaskResizable) != 0, @"the width is still the user's to change");
    XCTAssertTrue(OMCWindowNearlyEqual(window.contentMaxSize.height, 160.0 + titlebar),
                  @"max height %g is the frame's 160 plus the titlebar's %g", window.contentMaxSize.height, titlebar);
    XCTAssertTrue(window.contentMaxSize.width > 10000.0, @"the width has no maximum: %g", window.contentMaxSize.width);

    CGFloat width = NSWidth(window.frame);
    [window zoom:nil];
    [self spinUntil:^BOOL{ return NSWidth(window.frame) > width + 100.0; } timeout:3.0];
    XCTAssertTrue(NSWidth(window.frame) > width + 100.0, @"zoom widens the window: %g, was %g", NSWidth(window.frame), width);
    XCTAssertTrue(OMCWindowNearlyEqual(NSHeight(window.contentLayoutRect), 160.0),
                  @"and leaves its height: %g", NSHeight(window.contentLayoutRect));
    [self closeWindowWithUUID:uuid autosaveName:kFixedHeightAutosaveName];
}

// AppKit restores a saved frame within the limits the window has then
- (void)testASavedFrameTallerThanTheMaximumIsCutToIt {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window Fixed Height" autosaveName:kFixedHeightAutosaveName uuid:&uuid];
    NSRect tall = NSInsetRect(window.frame, -20.0, -100.0);
    [window setFrame:tall display:NO];
    [window saveFrameUsingName:kFixedHeightAutosaveName];
    [self closeWindowWithUUID:uuid autosaveName:kFixedHeightAutosaveName];

    window = [self openWindowWithCommand:@"Window Fixed Height" autosaveName:kFixedHeightAutosaveName uuid:&uuid];
    [self spinUntil:^BOOL{ return OMCWindowNearlyEqual(NSHeight(window.contentLayoutRect), 160.0); } timeout:3.0];
    XCTAssertTrue(OMCWindowNearlyEqual(NSHeight(window.contentLayoutRect), 160.0), @"height %g", NSHeight(window.contentLayoutRect));
    XCTAssertTrue(OMCWindowNearlyEqual(NSWidth(window.frame), NSWidth(tall)), @"the saved width stays: %g, saved %g",
                  NSWidth(window.frame), NSWidth(tall));
    XCTAssertTrue(OMCWindowNearlyEqual(NSMinX(window.frame), NSMinX(tall)), @"and the saved position: x %g, saved %g",
                  NSMinX(window.frame), NSMinX(tall));
    XCTAssertTrue(OMCWindowNearlyEqual(NSMaxY(window.frame), NSMaxY(tall)), @"top %g, saved %g", NSMaxY(window.frame), NSMaxY(tall));
    [self closeWindowWithUUID:uuid autosaveName:kFixedHeightAutosaveName];
}

// The toolbar makes the titlebar taller after the window is made: the maximum follows it
- (void)testADeclaredMaximumIsForTheAreaBelowAToolbar {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window Maximum Toolbar" autosaveName:kMaximumToolbarAutosaveName uuid:&uuid];
    [self spinUntil:^BOOL{ return window.toolbar != nil; } timeout:5.0];
    XCTAssertNotNil(window.toolbar);
    [self layOutAgain:window];
    CGFloat titlebar = TitlebarHeight(window);
    XCTAssertTrue(titlebar > 33.0, @"the toolbar makes the titlebar taller: %g", titlebar);
    XCTAssertTrue(OMCWindowNearlyEqual(window.contentMaxSize.width, 500.0), @"max width %g", window.contentMaxSize.width);
    XCTAssertTrue(OMCWindowNearlyEqual(window.contentMaxSize.height, 240.0 + titlebar),
                  @"max height %g is the frame's 240 plus the titlebar's %g", window.contentMaxSize.height, titlebar);
    [self closeWindowWithUUID:uuid autosaveName:kMaximumToolbarAutosaveName];
}

// A frame with no maximum height, around content of a natural height: that height is no maximum,
// since content added later needs more
- (void)testANaturalHeightIsNotAMaximum {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window Natural Height" autosaveName:kNaturalHeightAutosaveName uuid:&uuid];
    [self layOutAgain:window];
    XCTAssertTrue(window.contentMaxSize.height > 10000.0, @"max height %g", window.contentMaxSize.height);

    NSString *element = @"'{\"id\":30,\"type\":\"Rectangle\",\"properties\":{\"frame\":{\"minHeight\":200,\"maxHeight\":\"infinity\"}}}'";
    (void)[self runCommand:@"window.control" context:[NSString stringWithFormat:@"%@ 1 omc_insert_element %@", uuid, element]];
    [self spinUntil:^BOOL{ return NSHeight(window.contentLayoutRect) >= 200.0; } timeout:5.0];
    XCTAssertTrue(NSHeight(window.contentLayoutRect) >= 200.0, @"the window grows with its content: %g", NSHeight(window.contentLayoutRect));
    XCTAssertTrue(window.contentMaxSize.height > 10000.0, @"max height %g", window.contentMaxSize.height);
    [self closeWindowWithUUID:uuid autosaveName:kNaturalHeightAutosaveName];
}

// ActionUI ignores a frame that mixes an exact size with a minimum: its width is no maximum either
- (void)testAFrameActionUIIgnoresDeclaresNoMaximum {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window Ignored Frame" autosaveName:kIgnoredFrameAutosaveName uuid:&uuid];
    [self layOutAgain:window];
    XCTAssertTrue(window.contentMaxSize.width > 10000.0, @"max width %g", window.contentMaxSize.width);
    [self closeWindowWithUUID:uuid autosaveName:kIgnoredFrameAutosaveName];
}

- (void)testFloatingWindowTypeIsAFloatingPanel {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window Floating" autosaveName:kFloatingAutosaveName uuid:&uuid];
    XCTAssertTrue([window isKindOfClass:[NSPanel class]], @"WINDOW_TYPE floating opens a panel");
    XCTAssertTrue([(NSPanel *)window isFloatingPanel]);
    XCTAssertEqual(window.level, NSFloatingWindowLevel);
    XCTAssertTrue((window.styleMask & NSWindowStyleMaskUtilityWindow) != 0, @"a utility window");
    XCTAssertTrue((window.styleMask & NSWindowStyleMaskMiniaturizable) == 0, @"panels do not minimize");
    [self layOutAgain:window];
    XCTAssertTrue(OMCWindowNearlyEqual(window.contentMaxSize.height, 300.0 + TitlebarHeight(window)),
                  @"a panel keeps a declared maximum height too: %g", window.contentMaxSize.height);
    [self closeWindowWithUUID:uuid autosaveName:kFloatingAutosaveName];
}

#pragma mark - Toolbar

// SwiftUI builds the window's toolbar from a TabView and NavigationSplitView root only when its
// first layout runs with the view already in the window. The window host measured the view before
// the window existed (OMC 5.6.0), and SwiftUI then treated it as plain content: no sidebar button,
// the tabs in a segmented control below the titlebar, the title shown, every tab's toolbar items at
// once. The sidebar button's toolbar item is what tells the two apart.
- (void)testASplitViewInATabViewGetsTheWindowsToolbar {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window Split Tabs" autosaveName:kSplitTabsAutosaveName uuid:&uuid];
    __block NSArray<NSString *> *identifiers = @[];
    [self spinUntil:^BOOL{
        identifiers = [window.toolbar.items valueForKey:@"itemIdentifier"] ?: @[];
        return [identifiers containsObject:@"com.apple.SwiftUI.navigationSplitView.toggleSidebar"];
    } timeout:5.0];
    XCTAssertTrue([identifiers containsObject:@"com.apple.SwiftUI.navigationSplitView.toggleSidebar"],
                  @"the window's toolbar should have the split view's sidebar button; it has %@", identifiers);
    [self closeWindowWithUUID:uuid autosaveName:kSplitTabsAutosaveName];
}

#pragma mark - Frame

- (void)testFirstOpenIsCenteredAndASavedFrameIsRestored {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Named By Its Command" autosaveName:kFlexibleAutosaveName uuid:&uuid];
    NSRect opened = window.frame;
    [window center];
    XCTAssertTrue(NSEqualRects(opened, window.frame), @"with no saved frame the window opens centered: %@ then %@",
                  NSStringFromRect(opened), NSStringFromRect(window.frame));

    NSRect moved = NSOffsetRect(opened, -37.0, -23.0);
    moved.size.width += 40.0;
    [window setFrame:moved display:NO];
    [window saveFrameUsingName:kFlexibleAutosaveName];
    [self closeWindowWithUUID:uuid autosaveName:kFlexibleAutosaveName];

    window = [self openWindowWithCommand:@"Named By Its Command" autosaveName:kFlexibleAutosaveName uuid:&uuid];
    XCTAssertTrue(NSEqualRects(window.frame, moved), @"the saved frame comes back: %@, expected %@",
                  NSStringFromRect(window.frame), NSStringFromRect(moved));
    [self closeWindowWithUUID:uuid autosaveName:kFlexibleAutosaveName];
}

- (void)testAFixedSizeWindowKeepsItsSizeOverASavedOne {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window With A Title" autosaveName:kFixedAutosaveName uuid:&uuid];
    NSRect stale = NSOffsetRect(window.frame, -31.0, 0.0);
    stale.size.width += 60.0;
    stale.size.height += 40.0;
    [window setFrame:stale display:NO];
    [window saveFrameUsingName:kFixedAutosaveName];
    [self closeWindowWithUUID:uuid autosaveName:kFixedAutosaveName];

    window = [self openWindowWithCommand:@"Window With A Title" autosaveName:kFixedAutosaveName uuid:&uuid];
    XCTAssertTrue(OMCWindowNearlyEqual(NSWidth(window.contentLayoutRect), 320.0),
                  @"a saved size does not override fixed content: width %g", NSWidth(window.contentLayoutRect));
    XCTAssertTrue(OMCWindowNearlyEqual(NSHeight(window.contentLayoutRect), 180.0),
                  @"height %g", NSHeight(window.contentLayoutRect));
    XCTAssertTrue(OMCWindowNearlyEqual(NSMinX(window.frame), NSMinX(stale)),
                  @"its saved position is kept: x %g, saved %g", NSMinX(window.frame), NSMinX(stale));
    [self closeWindowWithUUID:uuid autosaveName:kFixedAutosaveName];
}

#pragma mark - Activation subcommands

// The lines the window's WINDOW_DID_ACTIVATE / WINDOW_DID_DEACTIVATE subcommands appended
- (NSArray<NSString *> *)activationLinesForUUID:(NSString *)uuid {
    NSString *path = [@"/tmp/OMC_test_window_activation_" stringByAppendingString:uuid];
    NSString *contents = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [contents componentsSeparatedByString:@"\n"]) {
        if (line.length > 0)
            [lines addObject:line];
    }
    return lines;
}

// The test process is not the active app, so its windows never really become key, and activating
// it would take focus from whoever runs the tests. Instead each key change is posted as AppKit
// posts it: NSWindow delivers its own notifications to its delegate, whichever object that is.
- (void)testKeyChangesRunTheActivationSubcommands {
    NSString *uuid = nil;
    NSWindow *window = [self openWindowWithCommand:@"Window Activation" autosaveName:@"OMC.WindowActivation" uuid:&uuid];
    NSUInteger opened = [self activationLinesForUUID:uuid].count;

    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidResignKeyNotification object:window];
    [self spinUntil:^BOOL{ return [self activationLinesForUUID:uuid].count > opened; } timeout:5.0];
    NSArray<NSString *> *lines = [self activationLinesForUUID:uuid];
    XCTAssertEqualObjects(lines.lastObject, @"deactivate",
                          @"resigning key runs WINDOW_DID_DEACTIVATE_SUBCOMMAND_ID: %@", lines);

    NSUInteger before = lines.count;
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeKeyNotification object:window];
    [self spinUntil:^BOOL{ return [self activationLinesForUUID:uuid].count > before; } timeout:5.0];
    lines = [self activationLinesForUUID:uuid];
    XCTAssertEqualObjects(lines.lastObject, @"activate",
                          @"becoming key runs WINDOW_DID_ACTIVATE_SUBCOMMAND_ID: %@", lines);
    XCTAssertEqual(lines.count, before + 1, @"once: %@", lines);

    [self closeWindowWithUUID:uuid autosaveName:@"OMC.WindowActivation"];
    [[NSFileManager defaultManager] removeItemAtPath:[@"/tmp/OMC_test_window_activation_" stringByAppendingString:uuid] error:nil];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:FrameDefaultsKey(@"OMC.WindowActivation")];
}

#pragma mark - Actions of content loaded from outside the applet

static NSString * const kLoadedContentAutosaveName = @"OMC.WindowLoadedContent";
static NSString * const kLoadedContentPath = @"/tmp/OMC_test_loaded_content.json";

// The lines the fixture's action subcommands appended for the window
- (NSArray<NSString *> *)loadedContentLinesForUUID:(NSString *)uuid {
    NSString *path = [@"/tmp/OMC_test_loaded_content_" stringByAppendingString:uuid];
    NSString *contents = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [contents componentsSeparatedByString:@"\n"]) {
        if (line.length > 0)
            [lines addObject:line];
    }
    return lines;
}

// Opens the fixture's window whose LoadableView shows a file outside the bundle, which ActionUI
// classes as less trusted. Both the window's own Text and the loaded Text fire an action when they
// appear: "own" is written by the window's, `actionID`'s word by the loaded one, if it runs.
- (NSArray<NSString *> *)linesAfterOpeningCommand:(NSString *)command loadedActionID:(NSString *)actionID expecting:(NSUInteger)count {
    NSString *loaded = [NSString stringWithFormat:
        @"{\"type\":\"Text\",\"id\":50,\"properties\":{\"text\":\"Loaded from outside\",\"onAppearActionID\":\"%@\"}}", actionID];
    XCTAssertTrue([loaded writeToFile:kLoadedContentPath atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    NSString *uuid = nil;
    (void)[self openWindowWithCommand:command autosaveName:kLoadedContentAutosaveName uuid:&uuid];
    [self spinUntil:^BOOL{ return [self loadedContentLinesForUUID:uuid].count >= count; } timeout:5.0];
    // Time for a command that should not run to run after all
    [self spinUntil:^BOOL{ return NO; } timeout:1.0];
    NSArray<NSString *> *lines = [[self loadedContentLinesForUUID:uuid] sortedArrayUsingSelector:@selector(compare:)];
    [self closeWindowWithUUID:uuid autosaveName:kLoadedContentAutosaveName];
    [[NSFileManager defaultManager] removeItemAtPath:[@"/tmp/OMC_test_loaded_content_" stringByAppendingString:uuid] error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:kLoadedContentPath error:nil];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:FrameDefaultsKey(kLoadedContentAutosaveName)];
    return lines;
}

- (void)testLoadedOutsideContentRunsNoCommandByDefault {
    NSArray<NSString *> *lines = [self linesAfterOpeningCommand:@"Window Loaded Content" loadedActionID:@"loaded.content.action" expecting:1];
    XCTAssertEqualObjects(lines, (@[@"own"]), @"the window's own action runs, the loaded content's does not");

    // CoreFoundation drops a leading byte order mark, so this id would run loaded.content.action
    NSString *markedID = [NSString stringWithFormat:@"%Cloaded.content.action", (unichar)0xFEFF];
    lines = [self linesAfterOpeningCommand:@"Window Loaded Content" loadedActionID:markedID expecting:1];
    XCTAssertEqualObjects(lines, (@[@"own"]), @"a byte order mark before the id does not get it past the refusal");
}

- (void)testLoadedOutsideContentRunsTheCommandsTheWindowLists {
    NSArray<NSString *> *lines = [self linesAfterOpeningCommand:@"Window Loaded Content Allowed" loadedActionID:@"loaded.content.action" expecting:2];
    XCTAssertEqualObjects(lines, (@[@"loaded", @"own"]), @"a listed command runs");

    lines = [self linesAfterOpeningCommand:@"Window Loaded Content Allowed" loadedActionID:@"loaded.content.other" expecting:1];
    XCTAssertEqualObjects(lines, (@[@"own"]), @"a command that is not listed does not");
}

- (void)testLoadedOutsideContentRunsAnyCommandWhenTheWindowAllowsAll {
    NSArray<NSString *> *lines = [self linesAfterOpeningCommand:@"Window Loaded Content All Allowed" loadedActionID:@"loaded.content.other" expecting:2];
    XCTAssertEqualObjects(lines, (@[@"other", @"own"]), @"true allows every command");
}

#pragma mark - INVOKE on the application and the workspace

- (void)testInvokeReachesTheApplicationAndTheWorkspace {
    NSString *uuid = nil;
    (void)[self openWindowWithCommand:@"Named By Its Command" autosaveName:kFlexibleAutosaveName uuid:&uuid];
    sRecordedInvokes = [NSMutableArray array];

    (void)[self runCommand:@"window.invoke.application" context:uuid];
    [self spinUntil:^BOOL{ return sRecordedInvokes.count >= 1; } timeout:5.0];
    (void)[self runCommand:@"window.invoke.workspace" context:uuid];
    [self spinUntil:^BOOL{ return sRecordedInvokes.count >= 2; } timeout:5.0];

    NSArray *expected = @[@"NSApplication:from-application", @"NSWorkspace:from-workspace"];
    XCTAssertEqualObjects(sRecordedInvokes, expected,
                          @"omc_application is NSApp, omc_workspace the shared workspace, and the word after the selector arrives as a string");
    sRecordedInvokes = nil;
    [self closeWindowWithUUID:uuid autosaveName:kFlexibleAutosaveName];
}

@end

// The messages the INVOKE test sends: each records its receiver's class and its argument. A test
// method rather than a real one, so the test has no effect on the system.

static void RecordInvoke(id receiver, id argument) {
    NSString *className = [receiver isKindOfClass:[NSApplication class]] ? @"NSApplication"
                        : [receiver isKindOfClass:[NSWorkspace class]] ? @"NSWorkspace"
                        : NSStringFromClass([receiver class]);
    NSString *text = [argument isKindOfClass:[NSString class]] ? argument : [argument description];
    [sRecordedInvokes addObject:[NSString stringWithFormat:@"%@:%@", className, text]];
}

@implementation NSApplication (OMCActionUIWindowTests)
- (void)omcTestRecordInvoke:(id)argument { RecordInvoke(self, argument); }
@end

@implementation NSWorkspace (OMCActionUIWindowTests)
- (void)omcTestRecordInvoke:(id)argument { RecordInvoke(self, argument); }
@end

#endif // CURRENT_OMC_VERSION >= 50000
