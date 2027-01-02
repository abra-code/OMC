//**************************************************************************************
// Filename:	OnMyCommand.cpp
//
// Description:	Main OnMyCommand enigne methods
//
//**************************************************************************************


#include "OnMyCommand.h"
#include "CommandRuntimeData.h"
#include "OMCNavigationDialogs.h"
#include "OMCAlerts.h"
#include "CFObj.h"
#include <string>
#include <vector>
#include <iterator>

#include "DebugSettings.h"
//#include "NavDialogs.h"
#include "OMCFilePanels.h"
#include "OmcExecutor.h"

#include "OMCActionUIRemoteHost.h" // OMCGetActionUIRemoteEndpoint
//#include <sys/stat.h>
#include <unistd.h>
#include <regex.h>

// OMCCocoaHelper was only useful for CM plugins executed in-proc
// these days are long gone
//#include "OMCCocoaHelperExterns.h"
//#include "AAEDesc.h"
#include "OMCDialogControlHelpers.h"
//#include "OMCCarbonDialog.h"
#include "OMCHostInfo.h"
#include "OMCClipboard.h"
#include "OMCTestHost.h"
#include "OMCLog.h"
#include "DefaultExternBundle.h"
#include "OMCObjectList.h"
#include "OMCHostSelection.h"
#include "OMCMenuModel.h"
#include "ACFString.h"
#include "OmcTaskManager.h"
#include "OmcTaskNotification.h"
#include "ACFDict.h"
#include "ACFArr.h"
#include "OMCActionUIDialog.h"
#include "OMCActionUIWindow.h"
#include "OMCInputDialog.h"
#include "SelectionIterator.h"
#include "ACFPropertyList.h"
#include "StandardDirectories.h"
#include "OMCWindowHost.h"
#include "OMCStrings.h"
#include "OMCTerminalLauncher.h"
#include "OMCScriptsManager.h"
#include "OMCEnvironmentExportScript.h"
#include "OMCEngineBundle.h"
#include <dispatch/dispatch.h>

enum
{
	kClearTextDialogIndx		= 128,
	kPasswordTextDialogIndx		= 129,
	kPopupMenuDialogIndx		= 130,
	kComboBoxDialogIndx			= 131
};

// NIB_DIALOG is no longer supported (nib dialogs were removed in 6.0). Such a command gets an
// alert, headed with the command's name as other command alerts are, saying what to use instead;
// the caller then cancels the command.
static void
RefuseNibDialog(OnMyCommand *inPlugin, CFBundleRef inFrameworkBundle, const CommandDescription &inCommand,
				CommandRuntimeData *inRuntimeData, CFBundleRef inLocalizationBundle)
{
	CFObj<CFStringRef> commandName( inPlugin->CreateDynamicCommandName(inCommand, *inRuntimeData,
										inCommand.localizationTableName, inLocalizationBundle) );
	// a subcommand is named by its COMMAND_ID too; the main command's ID is the internal "top!" marker
	bool isSubcommand = (inCommand.commandID != nullptr) &&
						(::CFStringCompare(inCommand.commandID, kOMCTopCommandID, 0) != kCFCompareEqualTo);
	CFObj<CFStringRef> alertString;
	if(isSubcommand)
		alertString.Adopt( ::CFStringCreateWithFormat(kCFAllocatorDefault, nullptr,
			CFSTR("The command \"%@\" uses NIB_DIALOG, which is no longer supported. Use ACTIONUI_WINDOW instead."),
			(CFStringRef)inCommand.commandID) );
	else
		alertString.Adopt( CFSTR("This command uses NIB_DIALOG, which is no longer supported. Use ACTIONUI_WINDOW instead."), kCFObjRetain );
	LOG_CFSTR(alertString);
	DisplayAlert(inFrameworkBundle, commandName, alertString);
}

#pragma mark -
#pragma mark **** IMPLEMENTATION ****


SInt32 OnMyCommand::sMacOSVersion = 140600;
bool OnMyCommand::sChecksMacOSVersion = true;

OnMyCommand::OnMyCommand(CFPropertyListRef inPlistRef)
{
	mBundleRef.Adopt( OMCGetEngineBundle(), kCFObjRetain ); //Command.framework
	TRACE_CSTR( "OnMyCommand::OnMyCommand\n" );

	if(inPlistRef != NULL)
	{
		CFTypeID plistType = ::CFGetTypeID( inPlistRef );
		if(plistType == ACFType<CFURLRef>::GetTypeID())
		{
			mPlistURL.Adopt((CFURLRef)inPlistRef, kCFObjRetain);
			CFObj<CFStringRef> theExt( ::CFURLCopyPathExtension(mPlistURL) );
			if(theExt != NULL)
			{
				if( kCFCompareEqualTo == ::CFStringCompare( CFSTR("omc"), theExt, kCFCompareCaseInsensitive) )
				{//it is an extern .omc bundle
					mExternBundleOverrideURL.Adopt( mPlistURL, kCFObjRetain );//it is a bundle URL actually
					CFObj<CFBundleRef> externBundle( CreateBundleFromURL(mPlistURL), kCFObjDontRetain );
					if(externBundle != NULL)
						mPlistURL.Adopt( CopyCommandFileURLInBundle( externBundle, CFSTR("Command") ), kCFObjDontRetain );
				}
			}
		}
		else if(plistType == ACFType<CFDictionaryRef>::GetTypeID())
		{
			LoadCommandsFromPlistRef(inPlistRef);
		}
	}
}


OnMyCommand::~OnMyCommand()
{
	TRACE_CSTR( "OnMyCommand::~OnMyCommand this=%p\n", (void*)this );
	try
	{
		DeleteCommandList();
	}
	catch(...)
	{
		LOG_CSTR( "OnMyCommand::~OnMyCommand: unknown exception has been caught\n" );
	}
}

// The host application's folder for its per-user data, OMC_APP_DATA_PATH: the platform's
// application support folder (StandardDirectories.h: ~/Library/Application Support on macOS,
// $XDG_DATA_HOME or ~/.local/share on Linux) and the application's name in it. The name is
// CFBundleName as the Info.plist has it, not its localized value, so the folder does not move with
// the user's language; else the bundle's file name without its extension. A "/" in it would make a
// deeper path, so it becomes "-". The folder is not made here: an applet that keeps nothing gets no
// folder, and one that does makes it (mkdir -p) before its first write. Null when there is no
// application support folder or no name.
static CFStringRef
CreateAppDataPath()
{
	CFObj<CFURLRef> supportURL( OMCCopyApplicationSupportDirURL() );
	if(supportURL == nullptr)
		return nullptr;

	CFBundleRef mainBundle = CFBundleGetMainBundle();
	CFDictionaryRef info = (mainBundle != nullptr) ? CFBundleGetInfoDictionary(mainBundle) : nullptr;
	CFTypeRef nameValue = (info != nullptr) ? CFDictionaryGetValue(info, kCFBundleNameKey) : nullptr;
	CFObj<CFStringRef> name;
	if((nameValue != nullptr) && (CFGetTypeID(nameValue) == CFStringGetTypeID()) && (CFStringGetLength((CFStringRef)nameValue) > 0))
	{
		name.Adopt((CFStringRef)nameValue, kCFObjRetain);
	}
	else if(mainBundle != nullptr)
	{
		CFObj<CFURLRef> bundleURL( CFBundleCopyBundleURL(mainBundle) );
		CFObj<CFURLRef> withoutExtension( (bundleURL != nullptr) ? CFURLCreateCopyDeletingPathExtension(kCFAllocatorDefault, bundleURL) : nullptr );
		if(withoutExtension != nullptr)
			name.Adopt(CFURLCopyLastPathComponent(withoutExtension));
	}
	// "." or ".." would name the application support folder itself or the folder above it, which
	// a script resetting its data with rm -rf would then remove
	if((name == nullptr) || (CFStringGetLength(name) == 0) ||
	   (CFStringCompare(name, CFSTR("."), 0) == kCFCompareEqualTo) || (CFStringCompare(name, CFSTR(".."), 0) == kCFCompareEqualTo))
		return nullptr;

	CFObj<CFMutableStringRef> folderName( CFStringCreateMutableCopy(kCFAllocatorDefault, 0, name) );
	if(folderName == nullptr)
		return nullptr;
	CFStringFindAndReplace(folderName, CFSTR("/"), CFSTR("-"), CFRangeMake(0, CFStringGetLength(folderName)), 0);

	CFObj<CFURLRef> dataURL( CFURLCreateCopyAppendingPathComponent(kCFAllocatorDefault, supportURL, folderName, true /*isDirectory*/) );
	if(dataURL == nullptr)
		return nullptr;
	return CreatePathFromCFURL(dataURL, kEscapeNone);
}

OSStatus
OnMyCommand::Init()
{
	static dispatch_once_t sOnce;
	dispatch_once_f(&sOnce, nullptr, [](void *) {
		long sysVerMajor = 10;
		long sysVerMinor = 13;
		long sysVerBugFix = 0;

		// Not macOS (Linux): a command's macOS version requirements are ignored
		sChecksMacOSVersion = OMCGetMacOSVersion(&sysVerMajor, &sysVerMinor, &sysVerBugFix);
		
		//eg. 101405 max 999999
		if(sChecksMacOSVersion)
			sMacOSVersion = 10000 * (SInt32)sysVerMajor + 100 * (SInt32)sysVerMinor + (SInt32)sysVerBugFix;

		// OMC_APP_PROCESS_ID is published into our OWN environment as well, not only into the
		// per-command dictionary PopulateEnvironList builds. Two execution modes never see that
		// dictionary: kExecSilentSystem runs a bare system() and the kExecAppleScript modes hand
		// the text to OSA - neither takes an environ - so without this they would be the only modes
		// where an "always exported" variable is in fact missing. A child inherits our environment,
		// so one setenv covers both. The dictionary path stays as well: it is what the Terminal and
		// iTerm setup script and the WebKit window.omc_env serialize, and it is what lets a command
		// override the value for one child.
		//
		// Overwrite is ON, unlike setPythonPycachePrefixIfEmbedded's add-if-absent: an OMC applet
		// launched from another OMC applet inherits the parent's value, and honoring an inherited
		// one would leave every descendant reporting a process that is not its host - exactly the
		// confusion this variable exists to remove.
		//
		// getpid() cannot change for the life of the process, so doing this once is enough.
		char appProcessIDStr[16];
		snprintf(appProcessIDStr, sizeof(appProcessIDStr), "%d", (int)getpid());
		setenv("OMC_APP_PROCESS_ID", appProcessIDStr, 1 /*overwrite*/);

		// The bridge's endpoint is the opposite case: it must be CLEARED here, not published.
		// An OMC applet launched by another OMC applet inherits the parent's environment, so
		// without this a host that serves no bridge of its own - one whose command file has no
		// ACTIONUI_WINDOW, which never starts a server - would hand every one of its scripts the
		// PARENT's socket path. A script calling Window.from_environment() would then drive the
		// parent's windows, or get 1001 for a UUID that means nothing there.
		//
		// Clearing both names at Init() is safe for a host that does serve one: this runs long
		// before any window exists, and OMCActionUIRemoteHost sets them again when it binds.
		// Unset, not set to empty: an empty value would be wrong and an inherited value would be
		// worse.
		unsetenv("ACTIONUI_REMOTE_ENDPOINT");
		unsetenv("OMC_ACTIONUI_REMOTE_ENDPOINT");

		// Same reasoning for the URL trigger: it describes one command chain of the applet that
		// exported it. An applet started by a script of that chain must not report the parent's
		// URL for its own commands, none of which were started by one.
		unsetenv("OMC_TRIGGER_URL");
	});

//#if _DEBUG_
//	printf("OMC: Current system version = 0x%.8X, integer = %d\n", (unsigned int)mSysVersion, (int)mSysVersion);
//#endif

	CFObj<CFURLRef> myHostBundleURL = CFBundleCopyBundleURL(CFBundleGetMainBundle());
	mMyHostBundlePath.Adopt(CreatePathFromCFURL(myHostBundleURL, kEscapeNone), kCFObjDontRetain);
	mAppDataPath.Adopt(CreateAppDataPath(), kCFObjDontRetain);
	mMyHostAppName.Adopt(OMCCopyHostAppName(), kCFObjDontRetain);

	InitOmcBundlePaths();

#if  0 //_DEBUG_
	CFShow((CFStringRef)mMyHostBundlePath);
#endif

	return noErr;
}

void
OnMyCommand::InitOmcBundlePaths()
{
	// The helper tools' folder, "Support" in the framework's support files folder: on macOS the
	// framework's top folder, so "Command.framework/Support" (a link to the current version's, as
	// "Resources" is); on Linux wherever the bundle's layout puts it. Scripts get it as
	// OMC_OMC_SUPPORT_PATH and assume nothing about where it is.
	// No engine bundle (on Linux an applet without Frameworks/Command.framework,
	// Platform/Linux/OMCEngineBundle.cpp): no support or resources path, rather than a crash in CF
	if(mBundleRef == nullptr)
	{
		OMCLogMessage("the engine's bundle (Command.framework) was not found: no support tools or engine resources");
		return;
	}
	CFObj<CFURLRef> supportFilesURL( ::CFBundleCopySupportFilesDirectoryURL(mBundleRef) );
	CFObj<CFURLRef> absoluteSupportFilesURL;
	if(supportFilesURL != nullptr)
		absoluteSupportFilesURL.Adopt( ::CFURLCopyAbsoluteURL(supportFilesURL) );
	if(absoluteSupportFilesURL != nullptr)
	{
		CFObj<CFURLRef> supportPathURL( ::CFURLCreateCopyAppendingPathComponent(kCFAllocatorDefault, absoluteSupportFilesURL, CFSTR("Support"), true) );
		mOmcSupportPath.Adopt(CreatePathFromCFURL(supportPathURL, kEscapeNone), kCFObjDontRetain);
	}

	// An integration test's own support folder (OMCTestHost.h): alert and notify that record.
	CFStringRef testSupportPath = OMCTestHostGetSupportPath();
	if(testSupportPath != nullptr)
		mOmcSupportPath.Adopt(testSupportPath, kCFObjRetain);

	CFObj<CFURLRef> resPathURL = CFBundleCopyResourcesDirectoryURL(mBundleRef);
	mOmcResourcesPath.Adopt(CreatePathFromCFURL(resPathURL, kEscapeNone), kCFObjDontRetain);

}

// The Apple event face (the contextual menu plugin's OnMyCommandCMPlugin and OMC.h's Apple event
// functions) is EntryPoints/Apple/OnMyCommandAE.cpp; it calls ExamineHostSelection and ExecuteCommandRef

//new API for OMC.h
OSStatus
OnMyCommand::ExamineContext( CFTypeRef inContext, SInt32 inCommandRef, bool inEnforceActivationMatch )
{
	SInt32 cmdIndex = -1;
	if(inCommandRef >= kCMCommandStart)
		cmdIndex = mCurrCommandIndex = inCommandRef - kCMCommandStart;
	else
		mCurrCommandIndex = 0;

	return CommonContextCheck( inContext, nullptr, nullptr, nullptr, cmdIndex, inEnforceActivationMatch );
}

// The host's files come in as the CF context, the same path as a CF caller's; the selection, the
// selected text and the Finder open-folder check come from inSelection
OSStatus
OnMyCommand::ExamineHostSelection( const OMCHostSelection &inSelection, SInt32 inCommandRef, OMCMenuModel *outMenu )
{
	SInt32 cmdIndex = -1;
	if(inCommandRef >= kCMCommandStart)
		cmdIndex = mCurrCommandIndex = inCommandRef - kCMCommandStart;
	else
		mCurrCommandIndex = 0;

	return CommonContextCheck( inSelection.files, &inSelection, nullptr, outMenu, cmdIndex );
}

// inContext: a CFString (text), a CFURL or a CFArray of CFURLs or POSIX paths (files), or NULL.
// inHostSelection: a contextual menu host's selection (its files come in inContext), or NULL.

OSStatus
OnMyCommand::CommonContextCheck( CFTypeRef inContext, const OMCHostSelection *inHostSelection, const OMCContextData *inParentContextData, OMCMenuModel *outMenu, SInt32 inCmdIndex, bool inEnforceActivationMatch )
{
	TRACE_CSTR( "OnMyCommand::CommonContextCheck\n" );
	OSStatus err = noErr;

    // Create new command runtime data, temporarily stored in mInitialRuntimeData
    // mInitialRuntimeData should be emptied in ExecuteCommand() and
    // CommandRuntimeData should live on idependently of OnMyCommand object
    // Make sure we don't have any previous runtime data when we start a new command context check and execution
    // mInitialRuntimeData should be valid for ExecuteCommand() only if CommonContextCheck() returns noErr
    
    assert(mInitialRuntimeData == nullptr);
    mInitialRuntimeData.Adopt(new CommandRuntimeData());
    if(mTriggerURL != nullptr)
        mInitialRuntimeData->triggerURL.Adopt(mTriggerURL, kCFObjRetain);
    OMCContextData &contextData = mInitialRuntimeData->GetContextData();
    
	OMCResetHostedWindowCascading();
	
	//from now on we assume that PostMenuCleanup will be called so we own the data

    contextData.isTextInClipboard = OMCIsTextInClipboard();

	//remember if the context was null on CMPluginExamineContext
	//we cannot trust it when handling the selection later
	if(inHostSelection != nullptr)
        contextData.isNullContext = inHostSelection->isNull;
	else
        contextData.isNullContext = (inContext == NULL);

    CFObj<CFMutableArrayRef> contextFiles;
    
	if(inContext != nullptr)
	{
		CFTypeID contextType = ::CFGetTypeID( inContext );
		if( contextType == ACFType<CFStringRef>::GetTypeID() )//text
		{
            contextData.contextText.Adopt( (CFStringRef)inContext, kCFObjRetain);
			contextData.isTextContext = true;
		}
		else if( contextType == ACFType<CFArrayRef>::GetTypeID() ) //list of files
		{
			contextFiles.Adopt(
					::CFArrayCreateMutable(kCFAllocatorDefault, contextData.objectList.size(), &kCFTypeArrayCallBacks),
					kCFObjDontRetain );

			CFArrayRef fileArray = (CFArrayRef)inContext;
			CFIndex fileCount = ::CFArrayGetCount(fileArray);
			if( (fileCount > 0) && (contextFiles != nullptr) )
			{
				for(CFIndex i = 0; i < fileCount; i++)
				{
					CFTypeRef oneItemRef = ::CFArrayGetValueAtIndex(fileArray, i);
					if(oneItemRef != nullptr)
					{
						CFObj<CFURLRef> oneUrl;
						contextType = ::CFGetTypeID( oneItemRef );

						if( contextType == ACFType<CFStringRef>::GetTypeID() )//text
						{
							//somebody was lazy and gave us a path - we accept only POSIX paths
							oneUrl.Adopt( ::CFURLCreateWithFileSystemPath (
													kCFAllocatorDefault,
													(CFStringRef)oneItemRef,
													kCFURLPOSIXPathStyle,
													false), kCFObjDontRetain);
						}
						else if( contextType == ACFType<CFURLRef>::GetTypeID() )
						{
							oneUrl.Adopt( (CFURLRef)oneItemRef, kCFObjRetain );
						}
						
						if(oneUrl != nullptr)
							::CFArrayAppendValue( contextFiles, (CFURLRef)oneUrl );
					}
				}
			}
		}
		else if( contextType == ACFType<CFURLRef>::GetTypeID() )
		{//make a list even if single file. preferrable because Finder in 10.3 or higher does that
			contextFiles.Adopt(
								::CFArrayCreateMutable(kCFAllocatorDefault, 1, &kCFTypeArrayCallBacks),
								kCFObjDontRetain );
			::CFArrayAppendValue( contextFiles, (CFURLRef)inContext );
		}
		else
		{
			LOG_CSTR( "OMC->CommonContextCheck: unknown context type\n" );
		}
	}

	Boolean runningInEditorApp = false;
	Boolean frontProcessIsFinder = false;
    Boolean runningInShortcutsObserver = false;

	CFStringRef hostAppBundleID = CFBundleGetIdentifier(CFBundleGetMainBundle());
	if(hostAppBundleID != nullptr)
	{
		if(kCFCompareEqualTo == ::CFStringCompare(hostAppBundleID, CFSTR("com.abracode.ShortcutObserver"), 0))
		{
            mHostApp = kOMCHostApp_ShortcutsObserver;
            runningInShortcutsObserver = true;
		}
        else if(kCFCompareEqualTo == ::CFStringCompare(hostAppBundleID, CFSTR("com.abracode.Shortcuts"), 0))
        {
            mHostApp = kOMCHostApp_Shortcuts;
            runningInEditorApp = true;
        }
	}
	
    if(mHostApp == kOMCHostApp_ShortcutsObserver)
    {
        //remember front process pid at the moment of context check
        //in case it gets changed later, we need to keep it
        mFrontProcessPID = OMCGetFrontAppPID();
        
        CFObj<CFStringRef> frontProcessBundleID = OMCCopyFrontAppBundleIdentifier();
        if(frontProcessBundleID != nullptr)
        {
            if( kCFCompareEqualTo == ::CFStringCompare( frontProcessBundleID, CFSTR("com.apple.finder"), 0 ) )
                frontProcessIsFinder = true;
        }
    }
    	
	if(mCommandList == nullptr)
	{//not loaded yet?
		if( mPlistURL != nullptr )
			LoadCommandsFromPlistFile(mPlistURL);
		else
			ReadPreferences();
	}
    
	UInt32 theFlags = kListClear;
    size_t validObjectCount = 0;
	if( !contextData.isNullContext && !contextData.isTextContext ) //we have some context that is not text
	{
		TRACE_CSTR( "OnMyCommand->CMPluginExamineContext: not null context descriptor\n" );
		//pre-allocate space for all object properties
		long listItemsCount = 0;
		err = paramErr;
		if(contextFiles != nullptr)
		{
			listItemsCount = ::CFArrayGetCount(contextFiles);
			err = noErr;
		}
		
		if(err  == noErr )
		{
			TRACE_CSTR( "OnMyCommand->CMPluginExamineContext: count of items in context: %d\n", (int)listItemsCount );

			if(listItemsCount > 0)
			{
				contextData.objectList.resize(listItemsCount);
			}
		}
        
		if( contextFiles != nullptr )
            validObjectCount = OMCProcessObjectList( contextFiles, theFlags, CFURLCheckFileOrFolder, &contextData.objectList);
        
        contextData.objectList.resize(validObjectCount);
	}

    if(contextData.isNullContext && (inParentContextData != nullptr) && !inParentContextData->isNullContext)
    {
        contextData = *inParentContextData;
        contextData.isCopyFromParent = true;
        validObjectCount = contextData.objectList.size();
    }
    
    //update total count
    bool anythingSelected = (validObjectCount > 0);
    bool isOneObjectSelected = (validObjectCount == 1);
	bool isFolder = false;
    
	if(isOneObjectSelected)
	{
		isFolder = CheckAllObjects(contextData.objectList, CheckIfFolder, nullptr);
		if(isFolder)
		{
			Boolean isPackage = CheckAllObjects(contextData.objectList, CheckIfPackage, nullptr);
			if(isPackage)
				isFolder = false;
		}
	}

	if(	isOneObjectSelected && isFolder && (runningInShortcutsObserver && frontProcessIsFinder) )
	{//single folder selected in Finder - check what it is
        contextData.isOpenFolder = (inHostSelection != nullptr) && inHostSelection->isClickInOpenFinderWindow && inHostSelection->isClickInOpenFinderWindow();
		anythingSelected = ! contextData.isOpenFolder;
	}
	else if( !anythingSelected && !contextData.isTextContext )
	{//not a list of objects, maybe a selected text?
		if( (inHostSelection != nullptr) && !contextData.isNullContext && (inHostSelection->text != nullptr) )
		{//the text itself is taken when a command needs it, with the command's TEXT_REPLACE_OPTION
            contextData.isTextContext = true;
            contextData.hostSelectedText.Adopt(inHostSelection->text, kCFObjRetain);
		}
	}

	err = noErr;

	CFObj<CFStringRef> frontProcessName = OMCCopyFrontAppName();

	//menu population requested
	if(outMenu != nullptr)
	{
		(void)PopulateItemsMenu(*mInitialRuntimeData,
                                *outMenu,
								runningInEditorApp || runningInShortcutsObserver,
								frontProcessName);
	}
	
	// Activation matching gates contextual-menu and service invocations: a command whose
	// ACTIVATION_MODE does not match the context is rejected so it is not shown / handled.
	// For explicit applet execution (inEnforceActivationMatch == false) we skip this gate -
	// the command was invoked directly and must run even with empty/mismatched context.
	if(inCmdIndex >= 0 && inEnforceActivationMatch)
	{
		bool isEnabled = IsCommandEnabled(inCmdIndex,
                                          contextData,
                                          runningInEditorApp || runningInShortcutsObserver,
                                          frontProcessName);
		if( !isEnabled )
			err = errAEWrongDataType;
	}
	
    if(err != noErr)
    {
        mInitialRuntimeData = nullptr;
    }

	return err;
}

// Runs the command a command reference names (kCMCommandStart + index) with the context the last
// context check examined; the portable form of HandleSelection (EntryPoints/Apple/OnMyCommandAE.cpp)
OSStatus
OnMyCommand::ExecuteCommandRef( SInt32 inCommandRef )
{
    if(inCommandRef < kCMCommandStart)
    {
        LOG_CSTR( "ExecuteCommandRef: unknown menu item ID. Aliens?\n" );
        mInitialRuntimeData = nullptr; // discard the runtime data created in context check
        return paramErr;
    }

    return ExecuteCommand(inCommandRef - kCMCommandStart, nullptr /*parentCommandRuntimeData*/ );
}

// Runs the command whose context the last context check examined (its runtime data).
// NO RETURNS IN THE MIDDLE!

OSStatus
OnMyCommand::ExecuteCommand(SInt32 inCommandIndex, const CommandRuntimeData *parentCommandRuntimeData)
{
	TRACE_CSTR( "OnMyCommand::ExecuteCommand\n" );

    ARefCountedObj<CommandRuntimeData> commandRuntimeData = mInitialRuntimeData;
    assert(commandRuntimeData != nullptr);
    mInitialRuntimeData = nullptr;
    
	if((mCommandList == nullptr) || (mCommandCount == 0))
    {
        return noErr;
    }
    
    // retain self here to ensure the safety of all operations in scope
    ARefCountedObj<OnMyCommand> localRetain(this, kARefCountRetain);

	// The first command since the client's observer was added is the client's, and so is each
	// NEXT_COMMAND_ID command its task managers start: the client waits for all of them. Decided here,
	// before this command can start another: ExecuteCommandWithText opens the command's window, which
	// runs its init command (and, when it blocks, every command of the window), before it makes the
	// task manager.
	bool isClientCommand = !mClientCommandStarted || mNextCommandContinuesClient;
	mClientCommandStarted = true;
	mNextCommandContinuesClient = false;

	try
	{
		if( inCommandIndex < 0 || inCommandIndex >= mCommandCount )
			throw OSStatus(paramErr);

        mCurrCommandIndex = inCommandIndex;
		CommandDescription &currCommand = mCommandList[mCurrCommandIndex];
        
        // if we have a parent command runtime data
        // we need to resolve the parent context with our own data created in context check
         if(parentCommandRuntimeData != nullptr)
        {
            // a data with null context from our prior context check can be replaced with data from parent
            OMCContextData &contextData = commandRuntimeData->GetContextData();
            if(contextData.isNullContext || contextData.isCopyFromParent)
            {
                // preserve our own command UUID, not the one from parent command
                // but other than that transfer all other data from parent
                CFObj<CFStringRef> commandUUID(commandRuntimeData->GetCommandUUID(), kCFObjRetain);
                commandRuntimeData.Adopt(new CommandRuntimeData(*parentCommandRuntimeData));
                commandRuntimeData->GetContextData().isCopyFromParent = true;
                commandRuntimeData->SetCommandUUID(commandUUID);
            }
            else
            {
                // TODO: decide what are we going to do with both non-null conext and a parent runtime data
                assert(false);
            }

            // set parent command UUID so the child command can reference its parent
            commandRuntimeData->SetParentCommandUUID(parentCommandRuntimeData->GetCommandUUID());
            // note: parentDialogUUID is not set here - it is set in ExecuteCommandWithObjects
            // when a new dialog is about to be created, moving the existing dialogUUID into parentDialogUUID
        }
        
        // this is potentially new commandRuntimeData and contextData after copy from parent
        OMCContextData &contextData = commandRuntimeData->GetContextData();
        
        // If there was a parentCommandRuntimeData everything is copied from there, inheriting all,
        // including ContextData. However, if our current command has explicit settings for
        // multiple object processing we must preserve that in contextData 
        // This is inconvenient but we have to maintain duplicate settings for multiple object processing
        // in contextData for inheritance

        // copy processing mode explicitly set in current command to contextData (override inherited)
        if(currCommand.multipleObjectProcessing != kMulObjProcessUnspecified)
        {
            contextData.multipleObjectProcessing = currCommand.multipleObjectProcessing;
        }
        
        // copy prefix, suffix, separator explicitly set from current command to contextData (override inherited)
        if(contextData.multipleObjectProcessing == kMulObjProcessTogether)
        {
            if(currCommand.mulObjPrefix != nullptr)
                contextData.mulObjPrefix.Adopt(currCommand.mulObjPrefix, kCFObjRetain);
            if(currCommand.mulObjSuffix != nullptr)
                contextData.mulObjSuffix.Adopt(currCommand.mulObjSuffix, kCFObjRetain);
            if(currCommand.mulObjSeparator != nullptr)
                contextData.mulObjSeparator.Adopt(currCommand.mulObjSeparator, kCFObjRetain);
        }


		OMCModifierKeys keyboardModifiers = OMCGetKeyboardModifiers();
		//only if lone control key is pressed we consider it a debug request
		currCommand.debugging = ((keyboardModifiers &
								(kOMCModifierCapsLock | kOMCModifierShift | kOMCModifierOption | kOMCModifierCommand)) == 0)
								&& ((keyboardModifiers & kOMCModifierControl) != 0);
		
		//take original command by reference, not copy
		PrescanCommandDescription( currCommand );

		// A command started from a dialog (an ActionUI window's action, or a subcommand run by the
		// window) shows its input and file dialogs before it runs, and their settings may
		// name the dialog's values (a panel's DEFAULT_LOCATION as __ACTIONUI_VIEW_N_VALUE__). The
		// values are copied here, as the dialog has them now, so those dialogs do not see the values
		// copied for an earlier command. ExecuteCommandWithObjects copies them again for the command
		// itself, after these dialogs closed.
		const UInt32 kPreRunDialogs = kOmcCommandContainsInputText | kOmcCommandContainsSaveAsDialog |
										kOmcCommandContainsChooseFileDialog | kOmcCommandContainsChooseFolderDialog |
										kOmcCommandContainsChooseObjectDialog;
		if( (currCommand.prescannedCommandInfo & kPreRunDialogs) != 0 )
		{
			ARefCountedObj<OMCDialog> parentDialog = OMCDialog::FindDialogByUUID(commandRuntimeData->GetAssociatedDialogUUID());
			if(parentDialog != nullptr)
				parentDialog->CopyAllControlValues(currCommand.specialRequestedNibControls, parentDialog->GetSelectionIterator());
		}
		
		CFBundleRef localizationBundle = NULL;
		if(currCommand.localizationTableName != NULL)//client wants to be localized
		{
			localizationBundle = GetCurrentCommandExternBundle();
			if(localizationBundle == NULL)
				localizationBundle = CFBundleGetMainBundle();
		}

		//obtain text from selection before any dialogs are shown
		bool objListEmpty = (contextData.objectList.size() == 0);
		
		if( ((currCommand.prescannedCommandInfo & kOmcCommandContainsTextObject) != 0) && (contextData.contextText == NULL) )
		{
			CreateTextContext(currCommand, contextData);
		}

		CFObj<CFStringRef> dynamicCommandName( CreateDynamicCommandName(currCommand,
                                                                        *commandRuntimeData,
                                                                        currCommand.localizationTableName,
                                                                        localizationBundle) );

		if(CURRENT_OMC_VERSION < currCommand.requiredOMCVersion )
		{
			StSwitchToFront switcher;
			CFObj<CFStringRef> warningText( ::CFCopyLocalizedStringFromTableInBundle( CFSTR("TOO_LOW_OMC"),
															CFSTR("Private"), mBundleRef, "") );

			if( false == DisplayVersionWarning(mBundleRef, dynamicCommandName, warningText, currCommand.requiredOMCVersion, CURRENT_OMC_VERSION) )
			{
				throw OSStatus(userCanceledErr);
			}
		}
		
		if( sChecksMacOSVersion && (sMacOSVersion < currCommand.requiredMacOSMinVersion) )
		{
			StSwitchToFront switcher;
			CFObj<CFStringRef> warningText( ::CFCopyLocalizedStringFromTableInBundle( CFSTR("TOO_LOW_MAC_OS"),
															CFSTR("Private"), mBundleRef, "") );

			if( false == DisplayVersionWarning(mBundleRef, dynamicCommandName, warningText, currCommand.requiredMacOSMinVersion, sMacOSVersion) )
			{
				throw OSStatus(userCanceledErr);
			}
		}
		
		if( sChecksMacOSVersion && (sMacOSVersion > currCommand.requiredMacOSMaxVersion) )
		{
			StSwitchToFront switcher;
			CFObj<CFStringRef> warningText( ::CFCopyLocalizedStringFromTableInBundle( CFSTR("TOO_HIGH_MAC_OS"),
															CFSTR("Private"), mBundleRef, "") );

			if( false == DisplayVersionWarning(mBundleRef, dynamicCommandName, warningText, currCommand.requiredMacOSMaxVersion, sMacOSVersion) )
			{
				throw OSStatus(userCanceledErr);
			}
		}
		
		if( currCommand.warningStr != NULL )
		{
			TRACE_CSTR("OnMyCommand About to display warning\n" );
			StSwitchToFront switcher;
			if( DisplayWarning(currCommand, *commandRuntimeData) == false )
			{
				throw OSStatus(userCanceledErr);
			}
		}
		
		if(((currCommand.prescannedCommandInfo & kOmcCommandContainsInputText) != 0) && (commandRuntimeData->inputText == nullptr))
		{
			TRACE_CSTR( "OnMyCommand About to ask for input text\n" );
			StSwitchToFront switcher;

			//if( ShowInputDialog( currCommand, mInputText.GetReference() ) == false )
			if( RunInputDialog( this, *commandRuntimeData) == false )
			{
				throw OSStatus(userCanceledErr);
			}
		}
        
		if((currCommand.prescannedCommandInfo & kOmcCommandContainsSaveAsDialog) != 0)
		{
            PresentSaveAsDialog(this,
                                *commandRuntimeData,
                                dynamicCommandName,
                                localizationBundle);
		}
		
		if((currCommand.prescannedCommandInfo & kOmcCommandContainsChooseFileDialog) != 0)
		{
            PresentChooseFileDialog(this,
                                    *commandRuntimeData,
                                    dynamicCommandName,
                                    localizationBundle);
		}

		if((currCommand.prescannedCommandInfo & kOmcCommandContainsChooseFolderDialog) != 0)
		{
            PresentChooseFolderDialog(this,
                                    *commandRuntimeData,
                                    dynamicCommandName,
                                    localizationBundle);
		}

		if((currCommand.prescannedCommandInfo & kOmcCommandContainsChooseObjectDialog) != 0)
		{
            PresentChooseObjectDialog(this,
                                      *commandRuntimeData,
                                      dynamicCommandName,
                                      localizationBundle);
		}
        
		if( objListEmpty || contextData.isTextContext )//text context
		{
			TRACE_CSTR("OnMyCommand->ExecuteCommand: about to process command with text selection\n" );
			ExecuteCommandWithText(currCommand, contextData.contextText, commandRuntimeData, isClientCommand);
		}
		else //file context
		{
			TRACE_CSTR("OnMyCommand About to proces file list\n" );
			ExecuteCommandWithObjects(commandRuntimeData, isClientCommand);
		}
		
		//we used to do some post-processing here but now most commands are async so we need to call Finalize when task ends

		TRACE_CSTR("OnMyCommand->ExecuteCommand: finished successfully\n" );
	}
	catch(OSStatus &thrownError)
	{
		if(thrownError == userCanceledErr)
		{
			mError = userCanceledErr;
			TRACE_CSTR("OnMyCommand->ExecuteCommand: user cancelled\n" );
		}
	}
	catch(...)
	{
		LOG_CSTR( "OnMyCommand->ExecuteCommand: unknown error ocurred\n" );
		mError = -1;
	}

	// No task manager is doing the client's work: the client's command started none (canceled at its
	// warning, its input dialog or its blocking window, or failed), or all have ended already. A
	// NEXT_COMMAND_ID command that starts none leaves the count to the task manager that ran it.
	if(isClientCommand && (mClientTaskManagers == 0))
		NotifyClientEnded();

    return noErr;
}

void
OnMyCommand::ClientTaskManagerEnded()
{
	if(mClientTaskManagers <= 0)
		return; // AddObserver started over while this task manager ran
	mClientTaskManagers--;
	if(mClientTaskManagers == 0)
		NotifyClientEnded();
}

// "All tasks finished" to the client's observer, once per AddObserver
void
OnMyCommand::NotifyClientEnded()
{
	if( mClientEndSent || (mObserver == nullptr) )
		return;
	mClientEndSent = true;

	OmcTaskData notificationData;
	memset( &notificationData, 0, sizeof(notificationData) );
	notificationData.messageID = kOmcAllTasksFinished;
	notificationData.error = noErr;
	notificationData.dataType = kOMCDataTypeNone;

	ARefCountedObj<AObserverBase> observer(mObserver.Get(), kARefCountRetain); // the callback may remove it
	observer->ReceiveNotification(&notificationData);
}


void
OnMyCommand::PostMenuCleanup()
{
	TRACE_CSTR( "OnMyCommand::PostMenuCleanup\n" );
    // sometimes context check is not followed by ExecuteCommand() - discard runtime data
    mInitialRuntimeData = nullptr;
}


void
OnMyCommand::DeleteCommandList()
{
	if( mCommandList != NULL )
	{
		//each CommandDescription releases what it owns
		delete [] mCommandList;
		mCommandList = NULL;
	}
	mCommandCount = 0;
}

// Resolve the main command by its implicit "<NAME>.main" id (or the bare "main"
// fallback). The main command has no explicit COMMAND_ID and carries the internal
// sentinel commandID 'top!'; its conventional, user-facing id is "<NAME>.main",
// matching its <NAME>.main.<ext> handler script (see GetOneCommandParams script
// synthesis and CreateScriptPathAndShell). This lets command references — e.g.
// NEXT_COMMAND_ID — target the main command by that conventional id instead of the
// legacy 'top!'. Returns -1 if inID is not such an implicit main-command id.
SInt32
OnMyCommand::FindMainCommandByImplicitID( CFStringRef inID )
{
	if( (inID == NULL) || (mCommandList == NULL) )
		return -1;

	bool isBareMain = (kCFCompareEqualTo == ::CFStringCompare(inID, CFSTR("main"), 0));

	for(SInt32 i = 0; i < (SInt32)mCommandCount; i++)
	{
		// only the main command (implicit 'top!' id) has an implicit "<NAME>.main" id
		if( (mCommandList[i].commandID == NULL) || !::CFEqual(mCommandList[i].commandID, kOMCTopCommandID) )
			continue;

		if(isBareMain)
			return i;

		if(mCommandList[i].name != NULL)
		{
			CFObj<CFStringRef> combinedName( ::CFStringCreateByCombiningStrings(kCFAllocatorDefault, mCommandList[i].name, CFSTR("")) );
			if(combinedName != NULL)
			{
				CFObj<CFStringRef> implicitID( ::CFStringCreateWithFormat(kCFAllocatorDefault, NULL, CFSTR("%@.main"), (CFStringRef)combinedName) );
				if( (implicitID != NULL) && ::CFEqual((CFStringRef)implicitID, inID) )
					return i;
			}
		}
	}
	return -1;
}

//external API, needs to load commands if needed
SInt32
OnMyCommand::FindCommandIndex( CFStringRef inNameOrId )
{
	if(mCommandList == NULL)
	{//not loaded yet?
		if( mPlistURL != NULL )
			LoadCommandsFromPlistFile(mPlistURL);
		else
			ReadPreferences();
	}

	if( (mCommandList == NULL) || (mCommandCount == 0) )
		return -1;

	CFStringRef commandName = inNameOrId;
	CFStringRef commandId = inNameOrId;
	if(inNameOrId == NULL)
	{
		commandId = kOMCTopCommandID;//find first top command
	}

	SInt32 idCandidate = -1;
	SInt32 nameCandidate = -1;
	
	for(SInt32 i = 0; i < (SInt32)mCommandCount; i++)
	{
		if( (mCommandList[i].commandID != NULL) && ::CFEqual(mCommandList[i].commandID, commandId) )
		{
			idCandidate = i;
			break;
		}
		else if( (commandName != NULL) && (mCommandList[i].name != NULL) )
		{
			CFObj<CFStringRef> combinedName( ::CFStringCreateByCombiningStrings(kCFAllocatorDefault, mCommandList[i].name, CFSTR("")) );
			if( (combinedName != NULL) && ::CFEqual( (CFStringRef)combinedName, commandName) )
			{
				//found command by name, now get the top one (becuase this one might be a subcommand)
				nameCandidate = i;

				for(SInt32 j = i; j < (SInt32)mCommandCount; j++)
				{
					if( (mCommandList[j].name != NULL) &&
						(mCommandList[j].commandID != NULL) && ::CFEqual(mCommandList[j].commandID, kOMCTopCommandID) )
					{
						CFObj<CFStringRef> subCombinedName( ::CFStringCreateByCombiningStrings(kCFAllocatorDefault, mCommandList[j].name, CFSTR("")) );
						if( (subCombinedName != NULL) && ::CFEqual( (CFStringRef)subCombinedName, commandName) )
						{
							idCandidate = j;
							break;
						}
					}
				}
				break;
			}
		}
	}

	if(idCandidate >= 0)
		return idCandidate;

	// fall back to the main command's implicit "<NAME>.main" / "main" id
	if(inNameOrId != NULL)
	{
		SInt32 mainIndex = FindMainCommandByImplicitID(inNameOrId);
		if(mainIndex >= 0)
			return mainIndex;
	}

	return nameCandidate;
}

#pragma mark -

static CFStringRef
CreateTerminalCommandWithEnvironmentSetup(CFStringRef inCommand,
                                          CommandDescription &currCommand,
                                          CommandRuntimeData &commandRuntimeData,
                                          CFDictionaryRef environList,
                                          bool isSh)
{
	// The command is typed into an interactive shell, which takes control characters as editing
	// keys, so a file name or text with them could run a command of its own: remove them
	CFObj<CFStringRef> typedCommand( CreateCopyWithoutTerminalControlCharacters(inCommand) );
	if(typedCommand == nullptr)
		return nullptr;
	if(::CFStringCompare(typedCommand, inCommand, 0) != kCFCompareEqualTo)
		OMCLogMessage("OMC: control characters were removed from a command sent to the terminal (tabs became spaces)");

	CFStringRef commandUUID = commandRuntimeData.GetCommandUUID();
	bool written = WriteEnvironmentSetupScriptToTmp(environList, commandUUID, isSh);
	CFObj<CFStringRef> envSetupCommand( written ? CreateEnvironmentSetupCommandForShell(commandUUID, isSh) : nullptr );
	if(envSetupCommand == nullptr)
	{
		// No private per-user temporary folder to put the script in (OMCEngineTempDir.h): the
		// command runs in the terminal without OMC's environment variables
		OMCLogMessage("OMC: the terminal environment setup script could not be written; the command runs without it");
		return typedCommand.Detach();
	}
	CFObj<CFMutableStringRef> commandWithEnvSetup = CFStringCreateMutableCopy(kCFAllocatorDefault, 0, envSetupCommand);
	CFStringAppend(commandWithEnvSetup, typedCommand);
	return commandWithEnvSetup.Detach();
}


OSStatus
OnMyCommand::ExecuteCommandWithObjects(CommandRuntimeData *initialCommandRuntimeData, bool inIsClientCommand)
{
    assert(initialCommandRuntimeData != nullptr);
    OMCContextData &initialContextData = initialCommandRuntimeData->GetContextData();
    
	if( (mCommandList == nullptr) || (mCommandCount == 0) || (initialContextData.objectList.size() == 0) )
		return noErr;

	if( mCurrCommandIndex >= mCommandCount)
		return paramErr;

	CommandDescription &currCommand = mCommandList[mCurrCommandIndex];
	CFBundleRef externBundle = GetCurrentCommandExternBundle();
	CFBundleRef localizationBundle = nullptr;
	if(currCommand.localizationTableName != nullptr)//client wants to be localized
	{
		localizationBundle = externBundle;
		if(localizationBundle == nullptr)
			localizationBundle = CFBundleGetMainBundle();
	}

	TRACE_CSTR("OnMyCommand. ExecuteCommandWithObjects\n" );
	
	CFObj<CFStringRef> dynamicCommandName( CreateDynamicCommandName(currCommand,
                                                                    *initialCommandRuntimeData,
                                                                    currCommand.localizationTableName,
                                                                    localizationBundle) );

    CFIndex objectCount = initialContextData.objectList.size();
    bool processMultipleObjectsTogether = (initialContextData.multipleObjectProcessing == kMulObjProcessTogether);
    
    if (processMultipleObjectsTogether)
    {
        objectCount = 1;
    }
    
	CFIndex maxTaskCount = currCommand.maxTaskCount;
	if( maxTaskCount <= 0 )//max task count not specified explicitly, use reasonable default value
	{
		if(objectCount > 1)
		{
			long cpuCount = GetAvailableCPUCount();
			if(cpuCount > 0)
				maxTaskCount = (2 * cpuCount);
		}
		else
        {
            maxTaskCount = 1;//don't care becuase we will have only one task
        }
	}

	// Own the task manager's creation reference in a smart pointer for the duration of the
	// setup below. If anything between here and Start() throws (most commonly the user
	// cancelling a nib/ActionUI dialog, see the throws further down), the smart pointer
	// releases the reference during stack unwinding, so the task manager (and any tasks
	// already added to it) are destroyed instead of leaked.
	// The reference is handed off to the asynchronous task lifecycle via Detach() right
	// before Start() - see the comment there.
	ARefCountedObj<OmcHostTaskManager> taskManager( new OmcHostTaskManager( this, currCommand, dynamicCommandName, mBundleRef, maxTaskCount ) );
	// The client's work counts until its task managers end (ExecuteCommand, ClientTaskManagerEnded)
	taskManager->SetDoesClientWork(inIsClientCommand);

    ARefCountedObj<OMCDialog> initalActiveDialog;
    // is this a subcommand triggered from already active dialog?
    initalActiveDialog = OMCDialog::FindDialogByUUID(initialCommandRuntimeData->GetAssociatedDialogUUID());
    if(initalActiveDialog != nullptr)
    {
        SelectionIterator* selIterator = initalActiveDialog->GetSelectionIterator();
        initalActiveDialog->CopyAllControlValues(currCommand.specialRequestedNibControls, selIterator);
    }

	if( currCommand.refresh != nullptr )
	{//refreshing needed - compose array of paths before performing any action
		for(CFIndex i = 0; i < initialContextData.objectList.size(); i++)
		{
			TRACE_CSTR("OnMyCommand. create refresh path\n" );
            initialContextData.currObjectIndex = i;
			CFObj<CFMutableStringRef> onePath( CreateCombinedStringWithObjects(currCommand.refresh,
                                                                               *initialCommandRuntimeData,
                                                                               nullptr,
                                                                               nullptr) );
            initialContextData.objectList[i].refreshPath.Adopt(CreatePathByExpandingTilde(onePath));
		}
	}

	UInt8 executionMode = currCommand.executionMode;
	if(currCommand.debugging)
	{ //when in debuggging mode, change silent executions to executions with output windows
		if(executionMode == kExecSilentPOpen)
			executionMode = kExecPOpenWithOutputWindow;
		else if(executionMode == kExecPopenScriptFile)
			executionMode = kExecPopenScriptFileWithOutputWindow;
		else if(executionMode == kExecAppleScript)
			executionMode = kExecAppleScriptWithOutputWindow;
	}

	for(CFIndex i = 0; i < objectCount; i++)
	{
        ARefCountedObj<CommandRuntimeData> commandRuntimeData;
		if(processMultipleObjectsTogether)
        {
            initialContextData.currObjectIndex = -1; // invalid index means process them all together
            assert(objectCount == 1);
            commandRuntimeData.Adopt(initialCommandRuntimeData, kARefCountRetain);
        }
		else
        {
            // Create a new CommandRuntimeData with a single file context data
            initialContextData.currObjectIndex = i;
            commandRuntimeData.Adopt(new CommandRuntimeData(*initialCommandRuntimeData, i));
        }
        
        if(commandRuntimeData == nullptr)
        {
            throw OSStatus(memFullErr);
        }
                
        if( currCommand.nibDialog != nullptr )
        {
			StSwitchToFront switcher; // as for the other command alerts
			RefuseNibDialog(this, mBundleRef, currCommand, commandRuntimeData, localizationBundle);
			throw OSStatus(userCanceledErr);
        }

        ARefCountedObj<OMCDialog> activeDialog;
        if( currCommand.actionUIWindow != nullptr )
        {
			// This command creates a new dialog: move the current dialogUUID into parentDialogUUID
			// so that subcommands of the new dialog can reference the parent dialog
			commandRuntimeData->SetParentDialogUUID(commandRuntimeData->GetAssociatedDialogUUID());

			// bring executing application to front. important when running within ShortcutsObserver
			// don't restore because for non-modal dialogs this would bring executing app behind along with the dialog
			StSwitchToFront switcher(false);

			activeDialog = RunActionUIDialog(this, commandRuntimeData);
			if(activeDialog != nullptr)
			{
				SelectionIterator* selIterator = activeDialog->GetSelectionIterator();
				activeDialog->CopyAllControlValues(currCommand.specialRequestedNibControls, selIterator);
			}
			else
			{
				throw OSStatus(userCanceledErr);
			}
        }

		UInt8 escapingMode = currCommand.escapeSpecialCharsMode;
		if((executionMode == kExecPopenScriptFile) ||
			(executionMode == kExecPopenScriptFileWithOutputWindow))
        {
            escapingMode = kEscapeNone; //the command is actually a path and will not be interpeted by any shell
        }
        
		CFObj<CFMutableStringRef> theCommand( CreateCommandStringWithObjects(currCommand.command, *commandRuntimeData, escapingMode) );
		CFObj<CFMutableStringRef> inputPipe( CreateCommandStringWithObjects(currCommand.inputPipe, *commandRuntimeData, kEscapeNone) );
		CFObj<CFMutableDictionaryRef> environList( CreateEnvironmentVariablesDict(NULL, *commandRuntimeData) );

		ARefCountedObj<OmcExecutor> theExec;
        
		CFObj<CFStringRef> objName(CreateObjName(commandRuntimeData->GetAssociatedObject(), NULL));
			
		switch(executionMode)
		{
			case kExecTerminal:
			{
				bool isSh = OMCIsShDefaultInTerminal();
				CFObj<CFStringRef> commandWithEnvSetup = CreateTerminalCommandWithEnvironmentSetup(theCommand,
                                                                                                   currCommand,
                                                                                                   *commandRuntimeData,
                                                                                                   environList,
                                                                                                   isSh);
				OMCExecuteInTerminal( commandWithEnvSetup, currCommand.openNewTerminalSession, currCommand.bringTerminalToFront);
			}
			break;
			
			case kExecITerm:
			{
				bool isSh = OMCIsShDefaultInITerm();
				CFObj<CFStringRef> commandWithEnvSetup = CreateTerminalCommandWithEnvironmentSetup(theCommand,
                                                                                                   currCommand,
                                                                                                   *commandRuntimeData,
                                                                                                   environList,
                                                                                                   isSh);
				OMCExecuteInITerm( commandWithEnvSetup, currCommand.iTermShellPath, currCommand.openNewTerminalSession, currCommand.bringTerminalToFront);
			}
			break;

			default:
			case kExecSilentPOpen:
				theExec.Adopt( new POpenExecutor(currCommand, environList) );
			break;
			
			case kExecSilentSystem:
				theExec.Adopt( new SystemExecutor() );
			break;
			
			case kExecPOpenWithOutputWindow:
				theExec.Adopt( new POpenWithOutputExecutor(currCommand, dynamicCommandName, externBundle, environList) );
			break;
			
			case kExecAppleScript:
				theExec.Adopt( new AppleScriptExecutor(currCommand, nullptr /*inDynamicName*/, externBundle, false /*useOutputWindow*/) );
			break;
			
			case kExecAppleScriptWithOutputWindow:
				theExec.Adopt( new AppleScriptExecutor(currCommand, dynamicCommandName, externBundle, true /*useOutputWindow*/) );
			break;

			case kExecPopenScriptFile:
				theExec.Adopt( new POpenScriptFileExecutor(currCommand, externBundle, environList) );
			break;
			
			case kExecPopenScriptFileWithOutputWindow:
				theExec.Adopt( new POpenScriptFileWithOutputExecutor(currCommand, dynamicCommandName, externBundle, environList) );
			break;
		}
		
		if(theExec != nullptr)
        {
            taskManager->AddTask( theExec, commandRuntimeData, theCommand, inputPipe, objName );//retains theExec and runtime data
        }
        
        if(activeDialog != nullptr)
        {
            taskManager->AddObserver( activeDialog->GetObserver() );
        }
    }

	if(mObserver != nullptr)
    {
        taskManager->AddObserver( mObserver );
    }

	// Hand the creation reference off to the asynchronous task lifecycle (Finalize() now
	// owns and releases it). Detach() must happen BEFORE Start() because Start() can run
	// the tasks and reach Finalize() - which deletes the object - synchronously (when a
	// task finishes inline or when there are no tasks). Detaching first prevents the smart
	// pointer from releasing an already-deleted object.
	if(inIsClientCommand)
		mClientTaskManagers++; // its Finalize counts it down (ClientTaskManagerEnded)
	taskManager.Detach()->Start();

	return noErr;
}


OSStatus
OnMyCommand::ExecuteCommandWithText(CommandDescription &currCommand, CFStringRef inStrRef, CommandRuntimeData *commandRuntimeData, bool inIsClientCommand)
{
    assert(commandRuntimeData != nullptr);

	UInt8 escapingMode = currCommand.escapeSpecialCharsMode;
	UInt8 executionMode = currCommand.executionMode;

	if(currCommand.debugging)
	{ //when in debuggging mode, change silent executions to executions with output windows
		if(executionMode == kExecSilentPOpen)
			executionMode = kExecPOpenWithOutputWindow;
		else if(executionMode == kExecPopenScriptFile)
			executionMode = kExecPopenScriptFileWithOutputWindow;
		else if(executionMode == kExecAppleScript)
			executionMode = kExecAppleScriptWithOutputWindow;
	}

	if((executionMode == kExecPopenScriptFile) ||
		(executionMode == kExecPopenScriptFileWithOutputWindow))
		escapingMode = kEscapeNone; //the command is actually a path and will not be interpeted by any shell

	CFBundleRef externBundle = GetCurrentCommandExternBundle();
	CFBundleRef localizationBundle = nullptr;
	if(currCommand.localizationTableName != nullptr)//client wants to be localized
	{
		localizationBundle = externBundle;
		if(localizationBundle == nullptr)
			localizationBundle = CFBundleGetMainBundle();
	}
    
    if(currCommand.nibDialog != nullptr)
    {
        StSwitchToFront switcher; // as for the other command alerts
        RefuseNibDialog(this, mBundleRef, currCommand, commandRuntimeData, localizationBundle);
        throw OSStatus(userCanceledErr);
    }

    ARefCountedObj<OMCDialog> activeDialog;
    if(currCommand.actionUIWindow != nullptr)
    {
        // This command creates a new dialog: move the current dialogUUID into parentDialogUUID
        // so that subcommands of the new dialog can reference the parent dialog
        commandRuntimeData->SetParentDialogUUID(commandRuntimeData->GetAssociatedDialogUUID());

        //bring executing application to front. important when running within ShortcutsObserver
        //don't restore because for non-modal dialogs this would bring executing app behind along with the dialog
        StSwitchToFront switcher(false);

        activeDialog = RunActionUIDialog(this, commandRuntimeData);
        if(activeDialog == nullptr)
        {
            throw OSStatus(userCanceledErr);
        }
    }
    else
    { // is this a subcommand triggered from active dialog?
        activeDialog = OMCDialog::FindDialogByUUID(commandRuntimeData->GetAssociatedDialogUUID());
    }

    if(activeDialog != nullptr)
    {
        SelectionIterator* selIterator = activeDialog->GetSelectionIterator();
        activeDialog->CopyAllControlValues(currCommand.specialRequestedNibControls, selIterator);
    }

	CFObj<CFMutableStringRef> theCommand( CreateCommandStringWithText(currCommand.command, inStrRef, *commandRuntimeData, escapingMode) );
	CFObj<CFMutableStringRef> inputPipe( CreateCommandStringWithText(currCommand.inputPipe, inStrRef, *commandRuntimeData, kEscapeNone) );
	CFObj<CFMutableDictionaryRef> environList( CreateEnvironmentVariablesDict(inStrRef, *commandRuntimeData) );

	CFObj<CFStringRef> dynamicCommandName( CreateDynamicCommandName(currCommand,
                                                                    *commandRuntimeData,
                                                                    currCommand.localizationTableName,
                                                                    localizationBundle) );
	CFObj<CFStringRef> objName; //what should the object name be for text?

	CFIndex maxTaskCount = 1;//text command processes one task anyway
	// Own the creation reference in a smart pointer so an exception before Start() (e.g.
	// std::bad_alloc while creating an executor) destroys the task manager instead of
	// leaking it. The reference is handed off to the async lifecycle via Detach() before
	// Start() - see the comment there.
	ARefCountedObj<OmcHostTaskManager> taskManager( new OmcHostTaskManager( this, currCommand, dynamicCommandName, mBundleRef, maxTaskCount ) );
	// The client's work counts until its task managers end (ExecuteCommand, ClientTaskManagerEnded)
	taskManager->SetDoesClientWork(inIsClientCommand);

	ARefCountedObj<OmcExecutor> theExec;

	switch(executionMode)
	{
		case kExecTerminal:
		{
			bool isSh = OMCIsShDefaultInTerminal();
			CFObj<CFStringRef> commandWithEnvSetup = CreateTerminalCommandWithEnvironmentSetup(theCommand,
                                                                                               currCommand,
                                                                                               *commandRuntimeData,
                                                                                               environList,
                                                                                               isSh);
			OMCExecuteInTerminal( commandWithEnvSetup, currCommand.openNewTerminalSession, currCommand.bringTerminalToFront );
		}
		break;
		
		case kExecITerm:
		{
			bool isSh = OMCIsShDefaultInITerm();
			CFObj<CFStringRef> commandWithEnvSetup = CreateTerminalCommandWithEnvironmentSetup(theCommand,
                                                                                               currCommand,
                                                                                               *commandRuntimeData,
                                                                                               environList,
                                                                                               isSh);
			OMCExecuteInITerm( commandWithEnvSetup, currCommand.iTermShellPath, currCommand.openNewTerminalSession, currCommand.bringTerminalToFront );
		}
		break;

		default:
		case kExecSilentPOpen:
			theExec.Adopt( new POpenExecutor(currCommand, environList) );
		break;
		
		case kExecSilentSystem:
			theExec.Adopt( new SystemExecutor() );
		break;
		
		case kExecPOpenWithOutputWindow:
			theExec.Adopt( new POpenWithOutputExecutor(currCommand, dynamicCommandName, externBundle, environList) );
		break;

		case kExecAppleScript:
			theExec.Adopt( new AppleScriptExecutor(currCommand, nullptr /*inDynamicName*/, externBundle, false /*useOutputWindow*/) );
		break;
		
		case kExecAppleScriptWithOutputWindow:
			theExec.Adopt( new AppleScriptExecutor(currCommand, dynamicCommandName, externBundle, true /*useOutputWindow*/) );
		break;

		case kExecPopenScriptFile:
			theExec.Adopt( new POpenScriptFileExecutor(currCommand, externBundle, environList) );
		break;
		
		case kExecPopenScriptFileWithOutputWindow:
			theExec.Adopt( new POpenScriptFileWithOutputExecutor(currCommand, dynamicCommandName, externBundle, environList) );
		break;
	}
	
	if(theExec != nullptr)
		taskManager->AddTask( theExec, commandRuntimeData, theCommand, inputPipe, objName );//retains theExec

	if(activeDialog != nullptr)
		taskManager->AddObserver( activeDialog->GetObserver() );

	if(mObserver != nullptr)
		taskManager->AddObserver( mObserver );

	// Hand the creation reference off to the asynchronous task lifecycle (Finalize() now
	// owns and releases it). Detach() must happen BEFORE Start() because Start() can reach
	// Finalize() - which deletes the object - synchronously.
	if(inIsClientCommand)
		mClientTaskManagers++; // its Finalize counts it down (ClientTaskManagerEnded)
	taskManager.Detach()->Start();

	return noErr;
}


#pragma mark -

//true - OK to proceed
//false - do not execute

//there are 2 levels for execute & cancel buttons strings:
//1. defined in command itself
//2. if still null, get localized default

Boolean
OnMyCommand::DisplayWarning(CommandDescription &currCommand, CommandRuntimeData &commandRuntimeData)
{
	if(currCommand.warningStr == NULL)
		return true;

	CFIndex	theLen = ::CFStringGetLength(currCommand.warningStr);
	if(theLen == 0)
		return true;
	
	CFBundleRef localizationBundle = NULL;
	CFObj<CFStringRef> warningStr( currCommand.warningStr, kCFObjRetain);
	if(currCommand.localizationTableName != NULL)//client wants to be localized
	{
		localizationBundle = GetCurrentCommandExternBundle();
		if(localizationBundle == NULL)
			localizationBundle = CFBundleGetMainBundle();
		warningStr.Adopt(::CFCopyLocalizedStringFromTableInBundle( currCommand.warningStr, currCommand.localizationTableName, localizationBundle, ""));
	}

	CFIndex execLen = 0;
	CFIndex cancelLen = 0;
	if(currCommand.warningExecuteStr != NULL)
	{
		execLen = ::CFStringGetLength(currCommand.warningExecuteStr);
		if(execLen == 0)
		{
			currCommand.warningExecuteStr.Release();
		}
	}

	if(currCommand.warningCancelStr != NULL)
	{
		cancelLen = ::CFStringGetLength(currCommand.warningCancelStr);
		if(cancelLen == 0)
		{
			currCommand.warningCancelStr.Release();
		}
	}
	
	CFObj<CFStringRef> warningExecuteStr( currCommand.warningExecuteStr, kCFObjRetain );
	if(currCommand.warningExecuteStr == NULL)
		warningExecuteStr.Adopt( ::CFCopyLocalizedStringFromTableInBundle( CFSTR("Execute"), CFSTR("Private"), mBundleRef, "") );
	else if(currCommand.localizationTableName != NULL)//client wants to be localized
		warningExecuteStr.Adopt( ::CFCopyLocalizedStringFromTableInBundle( currCommand.warningExecuteStr, currCommand.localizationTableName, localizationBundle, "") );

	CFObj<CFStringRef> warningCancelStr( currCommand.warningCancelStr, kCFObjRetain );
	if(currCommand.warningCancelStr == NULL)
		warningCancelStr.Adopt( ::CFCopyLocalizedStringFromTableInBundle( CFSTR("Cancel"), CFSTR("Private"), mBundleRef, "") );
	else if(currCommand.localizationTableName != NULL)//client wants to be localized
		warningCancelStr.Adopt( ::CFCopyLocalizedStringFromTableInBundle( warningCancelStr, currCommand.localizationTableName, localizationBundle, "") );
	
	CFObj<CFStringRef> dynamicCommandName( CreateDynamicCommandName(currCommand,
                                                                    commandRuntimeData,
                                                                    currCommand.localizationTableName,
                                                                    localizationBundle) );
	if(dynamicCommandName == NULL)
		dynamicCommandName.Adopt(CFSTR("Warning"), kCFObjRetain);

	// the Execute button runs the command; anything else, including an alert that could not be shown, does not
	return (OMCShowAlert(kOMCAlertLevelCaution, dynamicCommandName, warningStr, warningExecuteStr, warningCancelStr, NULL) == kOMCAlertDefaultResponse);
}

Boolean
DisplayVersionWarning(CFBundleRef inBundleRef, CFStringRef dynamicCommandName, CFStringRef inString, SInt32 requiredVersion, SInt32 currVersion)
{
	CFObj<CFStringRef> tryButtName( ::CFCopyLocalizedStringFromTableInBundle( CFSTR("Try Anyway"), CFSTR("Private"), inBundleRef, "") );

	CFObj<CFStringRef> cancelButtName( ::CFCopyLocalizedStringFromTableInBundle( CFSTR("Cancel"), CFSTR("Private"), inBundleRef, "") );

	CFObj<CFStringRef> requiredVersionStr( CreateVersionString(requiredVersion) );
	CFObj<CFStringRef> currVersionStr( CreateVersionString(currVersion) );

	// inString is used as the format here, so it MUST contain exactly two %@ specifiers
	// (required version, then current version). It always comes from this framework's own
	// Private.strings (TOO_LOW_OMC / TOO_LOW_MAC_OS / TOO_HIGH_MAC_OS) - never from user or
	// applet-author input - so this is a fixed internal contract, not external attack surface.
	// Any localization of those keys must preserve both %@ placeholders in that order.
	CFObj<CFStringRef> warningText( ::CFStringCreateWithFormat(kCFAllocatorDefault, NULL, inString, (CFStringRef)requiredVersionStr, (CFStringRef)currVersionStr) );
	if(warningText == NULL)
		return false;

	if(dynamicCommandName == NULL)
		dynamicCommandName = CFSTR("Version Warning");
	
	// Try Anyway runs the command; anything else, including an alert that could not be shown, does not
	return (OMCShowAlert(kOMCAlertLevelCaution, dynamicCommandName, warningText, tryButtName, cancelButtName, NULL) == kOMCAlertDefaultResponse);
}

Boolean
DisplayAlert(CFBundleRef inBundleRef, CFStringRef dynamicCommandName, CFStringRef inAlertString)
{
	CFObj<CFStringRef> alertString( ::CFCopyLocalizedStringFromTableInBundle( inAlertString, CFSTR("Private"), inBundleRef, "") );
	CFObj<CFStringRef> defaultButtName( ::CFCopyLocalizedStringFromTableInBundle( CFSTR("OK"), CFSTR("Private"), inBundleRef, "") );

	if(dynamicCommandName == NULL)
		dynamicCommandName = CFSTR("Error");

	return (OMCShowAlert(kOMCAlertLevelStop, dynamicCommandName, alertString, defaultButtName, NULL, NULL) == kOMCAlertDefaultResponse);
}


UInt32 outFlags = kOmcCommandNoSpecialObjects;

OSStatus
OnMyCommand::GetCommandInfo(SInt32 inCommandRef, OMCInfoType infoType, void *outInfo)
{
//FindCommandIndex loads all commands

	SInt32 cmdIndex = -1;
	if(inCommandRef >= kCMCommandStart)
		cmdIndex = inCommandRef - kCMCommandStart;
	else
		return paramErr;

	if( (mCommandList == NULL) || (mCommandCount == 0) || (cmdIndex >= mCommandCount) )
		return -1;

	OSStatus err = noErr;
	CommandDescription &currCommand = mCommandList[cmdIndex];
	switch(infoType)
	{
		case kOmcInfo_CommandObjects:
		{
			PrescanCommandDescription( currCommand );
			UInt32 *outInfoData = (UInt32 *)outInfo;
			*outInfoData = currCommand.prescannedCommandInfo;
		}
		break;
		
		case kOmcInfo_ActivationType:
		{
			UInt32 *outInfoData = (UInt32 *)outInfo;
			*outInfoData = (UInt32)currCommand.activationMode;
		}	
		break;
			
		case kOmcInfo_ExecutionOptions:
		{
			UInt32 *outInfoData = (UInt32 *)outInfo;
			*outInfoData = (UInt32)currCommand.executionOptions;
		}
		break;

		case kOmcInfo_OpenObjectDialogParams:
		{
			CFDictionaryRef *outInfoData = (CFDictionaryRef *)outInfo;
			*outInfoData = currCommand.openObjectParams; // may be NULL if not specified
		}
		break;

		case kOmcInfo_URLInvocation:
		{
			UInt32 *outInfoData = (UInt32 *)outInfo;
			*outInfoData = GetURLInvocationStatus(currCommand);
		}
		break;

		default:
			err = paramErr;
		break;
	}
	return err;
}

// Ids the application lifecycle runs (OMCAppLifecycle.cpp). A link must never run them:
// app.will.terminate, for one, tears the applet's state down while the applet keeps running.
// In a function: on Linux CFSTR cannot initialize anything outside a function.
static auto &
AppLifecycleCommandIDs()
{
	static const CFStringRef sIDs[] =
	{
		CFSTR("app.will.launch"),
		CFSTR("app.did.launch"),
		CFSTR("app.did.activate"),
		CFSTR("app.did.deactivate"),
		CFSTR("app.will.terminate")
	};
	return sIDs;
}

// Keys of ACTIONUI_WINDOW naming the commands a window runs for its own events (OMCActionUIWindow.cpp).
// NIB_DIALOG had the same keys; a command that still has one is refused, but its handlers are
// still recognized, so IsDialogSubcommandID keeps refusing them as before.
static auto &
DialogSubcommandKeys()
{
	static const CFStringRef sKeys[] =
	{
		CFSTR("INIT_SUBCOMMAND_ID"),
		CFSTR("END_OK_SUBCOMMAND_ID"),
		CFSTR("END_CANCEL_SUBCOMMAND_ID"),
		CFSTR("WINDOW_DID_ACTIVATE_SUBCOMMAND_ID"),
		CFSTR("WINDOW_DID_DEACTIVATE_SUBCOMMAND_ID")
	};
	return sKeys;
}

// Whether any command's dialog names inCommandID as one of its event handlers, or it is one of
// the predefined dialog ids. Such a command reads its window's control values and has no meaning
// without the window. Matched by id across all command groups: stricter than the per-group
// dispatch, which is the safe direction for a refusal.
bool
OnMyCommand::IsDialogSubcommandID(CFStringRef inCommandID) const
{
	if(inCommandID == nullptr)
		return false;

	if(OMCDialog::IsPredefinedDialogCommandID(inCommandID))
		return true;

	if(mCommandList == nullptr)
		return false;

	const size_t keyCount = std::size(DialogSubcommandKeys());
	for(UInt32 i = 0; i < mCommandCount; i++)
	{
		const CFDictionaryRef dialogDicts[] = { mCommandList[i].nibDialog, mCommandList[i].actionUIWindow };
		for(CFDictionaryRef oneDialogDict : dialogDicts)
		{
			if(oneDialogDict == nullptr)
				continue;

			for(size_t k = 0; k < keyCount; k++)
			{
				CFStringRef oneID = ACFType<CFStringRef>::DynamicCast( ::CFDictionaryGetValue(oneDialogDict, DialogSubcommandKeys()[k]) );
				if( (oneID != nullptr) && ::CFEqual(oneID, inCommandID) )
					return true;
			}
		}
	}
	return false;
}

// The answer for kOmcInfo_URLInvocation: may the applet's "exe" URL run this command?
// The refusals that no key can lift are checked first, so an author who sets URL_INVOCABLE
// on a lifecycle or dialog handler is told the real reason.
UInt32
OnMyCommand::GetURLInvocationStatus(const CommandDescription &inCommand) const
{
	// The lifecycle dispatch finds its command by id or by NAME (FindCommandIndex), so a command
	// NAMEd "app.will.terminate" is a lifecycle command too, whatever its id is.
	CFObj<CFStringRef> combinedName;
	if(inCommand.name != nullptr)
		combinedName.Adopt( ::CFStringCreateByCombiningStrings(kCFAllocatorDefault, inCommand.name, CFSTR("")) );

	const size_t lifecycleCount = std::size(AppLifecycleCommandIDs());
	for(size_t i = 0; i < lifecycleCount; i++)
	{
		if( (inCommand.commandID != nullptr) && ::CFEqual(inCommand.commandID, AppLifecycleCommandIDs()[i]) )
			return kOmcURLInvocation_RefusedLifecycleCommand;

		if( (combinedName != nullptr) && ::CFEqual((CFStringRef)combinedName, AppLifecycleCommandIDs()[i]) )
			return kOmcURLInvocation_RefusedLifecycleCommand;
	}

	if( (inCommand.commandID != nullptr) && IsDialogSubcommandID(inCommand.commandID) )
		return kOmcURLInvocation_RefusedDialogSubcommand;

	// The main command's id is normalized to 'top!', but a dialog can name it as a handler by
	// its implicit ids "main" and "<NAME>.main" (FindMainCommandByImplicitID) as well.
	if( (inCommand.commandID != nullptr) && ::CFEqual(inCommand.commandID, kOMCTopCommandID) )
	{
		if( IsDialogSubcommandID(CFSTR("main")) )
			return kOmcURLInvocation_RefusedDialogSubcommand;

		if(combinedName != nullptr)
		{
			CFObj<CFStringRef> implicitMainID( ::CFStringCreateWithFormat(kCFAllocatorDefault, nullptr, CFSTR("%@.main"), (CFStringRef)combinedName) );
			if( (implicitMainID != nullptr) && IsDialogSubcommandID(implicitMainID) )
				return kOmcURLInvocation_RefusedDialogSubcommand;
		}
	}

	if(inCommand.disabled || !inCommand.urlInvocable)
		return kOmcURLInvocation_RefusedNotOptedIn;

	return kOmcURLInvocation_Allowed;
}

#pragma mark -

//returns true if last command is active.
//makes sense if you have just one command and you want to check if it should be activated
//if we run in Shortcuts, runningInSpecialApp = true, inFrontAppName = NULL
//if we run in ShortcutsObserver, runningInSpecialApp = true, inFrontAppName != NULL

Boolean
OnMyCommand::PopulateItemsMenu( CommandRuntimeData &commandRuntimeData,
                                 OMCMenuModel &ioMenu,
                                 Boolean runningInSpecialApp,
                                 CFStringRef inFrontAppName)
{
	TRACE_CSTR("OnMyCommand. PopulateItemsMenu\n" );

	if( mCommandList == nullptr )
		return false;

//	OSStatus err = noErr;
	bool doActivate = false;
	CFStringRef submenuName = nullptr;
	
	CFStringRef rootMenuName = CFSTR("/");
	CFStringRef currAppName = mMyHostAppName;
	bool skipFinderWindowCheck = false;
	if(runningInSpecialApp)
	{
		currAppName = inFrontAppName;//currAppName != NULL: ShortcutObserver case, use front app
		if(currAppName == nullptr)//Shortcuts case - always show
			skipFinderWindowCheck = true;
	}
	
    OMCContextData &contextData = commandRuntimeData.GetContextData();
    
	for(UInt32 i = 0; i < mCommandCount; i++)
	{
		CommandDescription &currCommand = mCommandList[i];
		
		if( currCommand.isSubcommand ) //it is a subcommand, do not add to menu, main command is always 'top!'
			continue;

		doActivate = IsCommandEnabled(currCommand,
                                      contextData,
                                      currAppName,
                                      skipFinderWindowCheck);

		if(doActivate)
		{	
			CFObj<CFMutableStringRef> subPath;
			if(currCommand.submenuName == nullptr)
			{
				submenuName = rootMenuName;
			}
			else
			{
				submenuName = currCommand.submenuName;
				CFIndex subLen = ::CFStringGetLength(submenuName);
				UniChar firstChar = 0;
				if(subLen > 0)
					firstChar = ::CFStringGetCharacterAtIndex(submenuName, 0);
				
				//check for ".." which means root level
				if( firstChar == (UniChar)'.' )
				{
					CFIndex theLen = ::CFStringGetLength(submenuName);
					if( (theLen == 2) && (::CFStringGetCharacterAtIndex(submenuName, 1) == (UniChar)'.') )
					{
						submenuName = rootMenuName;
						firstChar = (UniChar)'/';
					}
				}
				else if(firstChar != (UniChar)'/')
				{
					CFMutableStringRef newName = ::CFStringCreateMutable( kCFAllocatorDefault, 0);
					if(newName != nullptr)
					{
						subPath.Adopt(newName);
						
						::CFStringAppend( newName, CFSTR("/") );
						::CFStringAppend( newName, submenuName );
						
						submenuName = newName;
					}
				}
			}
			
			//DEBUG_CSTR( "OMC->PopulateItemsMenu. About to call itemTree.AddMenuItem() for:\n" );
			//DEBUG_CFSTR(submenuName);

			//check if we need context text then load
			if( currCommand.nameIsDynamic )
			{
				ScanDynamicName( currCommand );
				if( currCommand.nameContainsDynamicText )
					CreateTextContext(currCommand, contextData);//load context text now
			}
			
			CFBundleRef localizationBundle = nullptr;
			if(currCommand.localizationTableName != nullptr)//client wants to be localized
			{
				localizationBundle = GetCurrentCommandExternBundle();
				if(localizationBundle == nullptr)
					localizationBundle = CFBundleGetMainBundle();
			}

			CFObj<CFStringRef> dynamicCommandName( CreateDynamicCommandName(currCommand,
                                                                            commandRuntimeData,
                                                                            currCommand.localizationTableName,
                                                                            localizationBundle) );
			OMCMenuItemEntry entry;
			entry.submenuPath.Adopt(submenuName, kCFObjRetain);
			entry.name.Adopt(dynamicCommandName, kCFObjRetain);
			entry.commandRef = kCMCommandStart + i;
			ioMenu.items.push_back(entry);
		}
	}
	

	return doActivate;
}

bool
OnMyCommand::IsCommandEnabled(CommandDescription &currCommand,
                                OMCContextData &contextData,
                                CFStringRef currAppName,
                                bool skipFinderWindowCheck)
{
	bool doActivate = false;
	bool appActivate = true;

	if( currCommand.disabled )
		return false;//disabled item

	if( (currCommand.appNames != NULL) && (currAppName != NULL) )
	{//we have a list of included or excluded names to check against
		//init to false if we want to activate only in listed apps (assuming we will not find a match)
		//or intit to true if this is the exlude list (again assuming we will not find a match)
		appActivate = !(currCommand.actOnlyInListedApps);
		
		ACFArr appNames(currCommand.appNames);
		CFIndex itemCount = appNames.GetCount();
		CFStringRef oneAppName;

		for(CFIndex j = 0; j < itemCount; j++)
		{
			if( appNames.GetValueAtIndex( j, oneAppName) )
			{
				if( kCFCompareEqualTo == ::CFStringCompare(currAppName, oneAppName, 0) )
				{//we have a match
					//the match means "activate" if this is the "include" list or it means deactivate if it is an "exclude" list
					appActivate = currCommand.actOnlyInListedApps;
					break;
				}
			}
		}
	}

	if( !appActivate )
		return false;//not showing in this app

//    OMCContextData &contextData = commandRuntimeData->GetContextData();
    
	//check the rest only if our host qualifies
	switch(currCommand.activationMode)
	{
		case kActiveAlways:
			doActivate = true;
		break;
		
		case kActiveFile:
		{
			doActivate = CheckAllObjects(contextData.objectList, CheckIfFile, NULL);
			
			if(doActivate)
			{
				Boolean needsFileTypeCheck = (currCommand.activationTypeCount != 0);
				Boolean needsExtensionCheck = (currCommand.activationExtensions != NULL);
				if(needsExtensionCheck)
				{
					needsExtensionCheck = (::CFArrayGetCount(currCommand.activationExtensions) > 0);
				}

				if(needsFileTypeCheck && needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckFileTypeOrExtension, &(currCommand));
				}
				else if(needsFileTypeCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckFileType, &(currCommand));
				}
				else if(needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckExtension, &(currCommand));
				}
			}
		}
		break;
		
		case kActiveFolder:
		{
			doActivate = CheckAllObjects(contextData.objectList, CheckIfFolder, NULL);
		
			if(doActivate)
			{
				Boolean needsExtensionCheck = (currCommand.activationExtensions != NULL);
				if(needsExtensionCheck)
				{
					needsExtensionCheck = (::CFArrayGetCount(currCommand.activationExtensions) > 0);
				}
				if(needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckExtension, &(currCommand));
				}
			}
		}
		break;

		case kActiveFolderExcludeFinderWindow:
		{
			if(skipFinderWindowCheck)
				doActivate = true;
			else
				doActivate = !contextData.isOpenFolder;
			
			if(doActivate)
				doActivate = CheckAllObjects(contextData.objectList, CheckIfFolder, NULL);
		
			if(doActivate)
			{
				Boolean needsExtensionCheck = (currCommand.activationExtensions != NULL);
				if(needsExtensionCheck)
				{
					needsExtensionCheck = (::CFArrayGetCount(currCommand.activationExtensions) > 0);
				}
				if(needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckExtension, &(currCommand));
				}
			}
		}
		break;
		
		case kActiveFileOrFolder:
		{
			doActivate = CheckAllObjects(contextData.objectList, CheckIfFileOrFolder, NULL);
			if(doActivate)
			{
				Boolean needsFileTypeCheck = (currCommand.activationTypeCount != 0);
				Boolean needsExtensionCheck = (currCommand.activationExtensions != NULL);
				if(needsExtensionCheck)
				{
					needsExtensionCheck = (::CFArrayGetCount(currCommand.activationExtensions) > 0);
				}

				if(needsFileTypeCheck && needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckFileTypeOrExtension, &(currCommand));
				}
				else if(needsFileTypeCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckFileType, &(currCommand));
				}
				else if(needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckExtension, &(currCommand));
				}
			}
		}
		break;
		
		
		case kActiveFileOrFolderExcludeFinderWindow:
		{
			if(skipFinderWindowCheck)
				doActivate = true;
			else
				doActivate = !contextData.isOpenFolder;
			
			if(doActivate)
				doActivate = CheckAllObjects(contextData.objectList, CheckIfFileOrFolder, NULL);

			if(doActivate)
			{
				Boolean needsFileTypeCheck = (currCommand.activationTypeCount != 0);
				Boolean needsExtensionCheck = (currCommand.activationExtensions != NULL);
				if(needsExtensionCheck)
				{
					needsExtensionCheck = (::CFArrayGetCount(currCommand.activationExtensions) > 0);
				}

				if(needsFileTypeCheck && needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckFileTypeOrExtension, &(currCommand));
				}
				else if(needsFileTypeCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckFileType, &(currCommand));
				}
				else if(needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckExtension, &(currCommand));
				}
			}
		}
		break;

		case kActiveFinderWindow:
		{
			if(skipFinderWindowCheck)
				doActivate = true;
			else
				doActivate = contextData.isOpenFolder;

			if(doActivate)
			{
				Boolean needsExtensionCheck = (currCommand.activationExtensions != NULL);
				if(needsExtensionCheck)
				{
					needsExtensionCheck = (::CFArrayGetCount(currCommand.activationExtensions) > 0);
				}
				if(needsExtensionCheck)
				{
					doActivate = CheckAllObjects(contextData.objectList, CheckExtension, &(currCommand));
				}
			}
		}
		break;
		
		case kActiveSelectedText:
			doActivate = contextData.isTextContext;
		break;

		case kActiveClipboardText:
			doActivate = contextData.isTextInClipboard;
		break;
		
		case kActiveSelectedOrClipboardText:
			doActivate = (contextData.isTextContext || contextData.isTextInClipboard);
		break;
	}
		
	if(doActivate && (currCommand.contextMatchString != NULL) )
	{
		if(contextData.objectList.size() > 0)
		{//path or name matching requested
			switch(currCommand.matchFileOptions)
			{
				case kMatchFileName:
					doActivate = CheckAllObjects(contextData.objectList, CheckFileNameMatch, &(currCommand));
				break;
				
				case kMatchFilePath:
					doActivate = CheckAllObjects(contextData.objectList, CheckFilePathMatch, &(currCommand));
				break;
			}
		}
		else if( (contextData.isTextContext || contextData.isTextInClipboard) )
		{//text matching requested
			CreateTextContext(currCommand, contextData);//load context text now
			doActivate = DoStringsMatch(currCommand.contextMatchString, contextData.contextText, currCommand.matchMethod, (CFStringCompareFlags)currCommand.matchCompareOptions );
		}
	}
	return doActivate;
}

bool
OnMyCommand::IsCommandEnabled(SInt32 inCmdIndex,
                                OMCContextData &contextData,
                                bool runningInSpecialApp,
                                CFStringRef inFrontAppName)
{
	if( (mCommandList == NULL) || (inCmdIndex < 0) || (inCmdIndex >= mCommandCount) )
		return false;

	CFStringRef currAppName = mMyHostAppName;
	bool skipFinderWindowCheck = false;
	if( runningInSpecialApp )
	{
		currAppName = inFrontAppName;//currAppName != NULL: ShortcutObserver case, use front app
		if(currAppName == NULL)//Shortcuts case - always show
			skipFinderWindowCheck = true;
	}

	CommandDescription &currCommand = mCommandList[inCmdIndex];
	return IsCommandEnabled(currCommand,
                            contextData,
                            currAppName,
                            skipFinderWindowCheck);
}

inline Boolean
DoStringsMatch(CFStringRef inMatchString, CFStringRef inSearchedString, UInt8 matchMethod, CFStringCompareFlags compareOptions )
{
	if( (inMatchString == NULL) || (inSearchedString == NULL) )
		return false;

	switch(matchMethod)
	{
		case kMatchExact:
		{
			CFComparisonResult result = ::CFStringCompare(inSearchedString, inMatchString, compareOptions);
			return (result == kCFCompareEqualTo);
		}
		break;
		
		case kMatchContains:
		{
			CFRange foundRange = ::CFStringFind(inSearchedString, inMatchString, compareOptions);
			return (foundRange.location != kCFNotFound) && (foundRange.length > 0);
		}
		break;
		
		case kMatchRegularExpression:
		{
			regex_t regular_expression;
			std::string matchString = ACFStringToUTF8(inMatchString);
			if(matchString.size() == 0)
				return false;

			int regFlags = REG_EXTENDED | REG_NOSUB;
			if( (compareOptions & kCFCompareCaseInsensitive) != 0)
				regFlags |= REG_ICASE;

			if( ::regcomp(&regular_expression, matchString.c_str(), regFlags) == 0)
			{
				int result = -1;
				std::string searchedString = ACFStringToUTF8(inSearchedString);
				if(searchedString.size() > 0)
					result = ::regexec( &regular_expression, searchedString.c_str(), 0, NULL, 0);

				::regfree(&regular_expression);
				return (result == 0);
			}
			else
			{
				LOG_CSTR( "OMC->DoStringsMatch: regular expression compilation failed. Syntax error?\n" );
			}
		}
		break;
	}
	return false;
}

#pragma mark -

CFURLRef
CopyOMCPrefsURL()
{
	CFObj<CFURLRef> prefsFolderURL( OMCCopyPreferencesDirURL() );
	if(prefsFolderURL == NULL)
		return NULL;
	
	return ::CFURLCreateCopyAppendingPathComponent(kCFAllocatorDefault, prefsFolderURL, CFSTR("com.abracode.OnMyCommandCMPrefs.plist"), false /*isDirectory*/);
}

void
OnMyCommand::ReadPreferences()
{
	TRACE_CSTR("OnMyCommand. ReadPreferences\n" );

	//load prefs directly by reading from URL, bypassing the CFPreferences
	//Looks like agressive caching of CFPreferences (or a bug there) prevents us from seeing new changes saved in OMCEdit
	CFObj<CFURLRef> prefsURL( CopyOMCPrefsURL() );
	LoadCommandsFromPlistFile( prefsURL );
}

void
OnMyCommand::LoadCommandsFromPlistFile(CFURLRef inPlistFileURL)
{
	if( mCommandList != NULL )
	{
		DeleteCommandList();
	}

	mCommandCount = 0;
	
	if(inPlistFileURL == NULL)
		return;

	CFObj<CFPropertyListRef> thePlist( CreatePropertyList(inPlistFileURL, kCFPropertyListImmutable) );
	LoadCommandsFromPlistRef(thePlist);
}


// Command.plist SCHEMA SOURCE OF TRUTH — the ROOT dict (Root.json): VERSION and
// COMMAND_LIST. Note the engine loads NOTHING unless VERSION == 2 (absent VERSION
// defaults to 2, which is fine) and COMMAND_LIST is present — both are hard errors
// in the verifier. CreateAugmentedCommandArray() below also defines the synthetic-
// command synthesis the verifier mirrors (Scripts/* auto-promoted to commands).
// If you change the root keys, the VERSION rule, or the synthesis filter, update the
// verifier (Root.json + bundle_resolver.py) and rebuild the skill, else it drifts:
//   verifier: Distribution/AppletBuilder.app/Contents/Library/command_verifier/schemas/Root.json
//             (synthesis: .../command_verifier/verifier/bundle_resolver.py)
//   rebuild:  python3 Skill/build_skill.py
void
OnMyCommand::LoadCommandsFromPlistRef(CFPropertyListRef inPlistRef)
{
	if( mCommandList != NULL )
	{
		DeleteCommandList();
	}

	mCommandCount = 0;

	CFDictionaryRef plistDict = ACFType<CFDictionaryRef>::DynamicCast(inPlistRef);
	if(plistDict == NULL)
		return;

	ACFDict properties(plistDict);

	CFIndex verNum = 2;
	properties.GetValue(CFSTR("VERSION"), verNum);
	if(verNum != 2)
		return;

	CFArrayRef commandArrayRef;
	if( !properties.GetValue(CFSTR("COMMAND_LIST"), commandArrayRef) )
		return;

	CFObj<CFMutableArrayRef> augmented( CreateAugmentedCommandArray(commandArrayRef) );
	ParseCommandList( augmented != nullptr ? (CFArrayRef)augmented.Get() : commandArrayRef );
}


Boolean
OnMyCommand::IsSubcommand(CFArrayRef inName, CFIndex inCommandIndex)
{
	if((inName == NULL) || (mCommandList == NULL))
		return false;

	for(CFIndex i = inCommandIndex-1; i >= 0; i--)
	{
		if( (mCommandList[i].name != NULL) && ::CFEqual(inName, mCommandList[i].name) /*&&
			((mCommandList[i].commandID == 'top!') || (mCommandList[i].isSubcommand))*/ )
		{//if I find a command with the same name before me, I am the subcommand
			return true;
		}
	}

	for(CFIndex i = inCommandIndex+1; i < (CFIndex)mCommandCount; i++)
	{
		if( (mCommandList[i].name != NULL) && ::CFEqual(inName, mCommandList[i].name) &&
			((mCommandList[i].commandID != NULL) && ::CFEqual(mCommandList[i].commandID, kOMCTopCommandID) ) )
		{//we look forward to top command with the same name, otherwise we cannot declare this command a subcommand
			return true;
		}
	}
	
	return false;
}

void
OnMyCommand::ParseCommandList(CFArrayRef commandArrayRef)
{
	if(commandArrayRef == NULL)
		return;

	ACFArr commands(commandArrayRef);
	CFIndex theCount = commands.GetCount();
	if(theCount == 0)
		return;

	mCommandList = new CommandDescription[theCount];
    assert(theCount <= UINT_MAX);
	mCommandCount = (UInt32)theCount;
	
	CFDictionaryRef theDict;
	
	for( CFIndex i = 0; i < theCount; i++ )
	{
		if( commands.GetValueAtIndex( i, theDict ) )
		{
			GetOneCommandParams( mCommandList[i], theDict, mExternBundleOverrideURL );
		}
		else
		{
			LOG_CSTR( "OnMyCommand. ParseCommandList: wrong array item: null or not dict\n" );
		}
	}

	//mark subcommands
	for( CFIndex i = 0; i < theCount; i++ )
	{
		if( (mCommandList[i].commandID != NULL) && ! ::CFEqual(mCommandList[i].commandID, kOMCTopCommandID) )
			mCommandList[i].isSubcommand = IsSubcommand(mCommandList[i].name, i);
	}

}


// Return a mutable copy of existingCommands with {"COMMAND_ID": "<name>"} entries
// appended for every script file in the bundle's Scripts directory that has no
// matching COMMAND_ID in existingCommands. Returning nullptr means no entries were
// added and the caller should use the original array as-is.
//
// Injecting at the plist level lets ParseCommandList handle the new entries through
// the normal GetOneCommandParams path — ensuring customEnvironVariables, executionMode,
// subcommand detection, etc. are all set consistently with declared commands.
CFMutableArrayRef
OnMyCommand::CreateAugmentedCommandArray(CFArrayRef existingCommands)
{
	// Determine host bundle: prefer mExternBundleOverrideURL (.omc bundle), else main bundle.
	CFObj<CFBundleRef> ownedBundle;
	CFBundleRef hostBundle = nullptr;
	if(mExternBundleOverrideURL != nullptr)
	{
		ownedBundle.Adopt( CreateBundleFromURL(mExternBundleOverrideURL), kCFObjDontRetain );
		hostBundle = ownedBundle;
	}
	if(hostBundle == nullptr)
		hostBundle = ::CFBundleGetMainBundle();
	if(hostBundle == nullptr)
		return nullptr;

	// Delegate discovery to OMCScriptsManager so the scan result is cached and
	// consistent with the subsequent script-path lookups at execution time.
	// Keys are lowercase name-without-extension; values are absolute POSIX paths.
	CFDictionaryRef scriptsDict =
		OMCScriptsManager::GetScriptsManager()->GetAllScriptPaths(hostBundle);
	if(scriptsDict == nullptr)
		return nullptr;

	CFIndex dictCount = ::CFDictionaryGetCount(scriptsDict);
	if(dictCount == 0)
		return nullptr;

	std::vector<CFTypeRef> dictKeys(dictCount), dictValues(dictCount);
	::CFDictionaryGetKeysAndValues(scriptsDict, dictKeys.data(), dictValues.data());

	// Build set of lowercase COMMAND_IDs already declared in the plist array.
	CFObj<CFMutableSetRef> declaredIDs(
		::CFSetCreateMutable(kCFAllocatorDefault, 0, &kCFTypeSetCallBacks));
	ACFArr existing(existingCommands);
	CFIndex existingCount = existing.GetCount();
	for(CFIndex i = 0; i < existingCount; i++)
	{
        CFDictionaryRef cmdDict = nullptr;
		if(!existing.GetValueAtIndex(i, cmdDict))
			continue;
		CFTypeRef rawID = ::CFDictionaryGetValue(cmdDict, CFSTR("COMMAND_ID"));
		if(rawID == nullptr || ::CFGetTypeID(rawID) != ::CFStringGetTypeID())
			continue;
		CFStringRef cmdID = (CFStringRef)rawID;
		CFObj<CFMutableStringRef> lower( ::CFStringCreateMutableCopy(kCFAllocatorDefault, 0, cmdID) );
		::CFStringLowercase(lower, nullptr);
		::CFSetAddValue(declaredIDs, lower);
	}

    // Use the first command group's name as a fallback
    CFTypeRef firstCommandName = nullptr;
    CFDictionaryRef cmdDict = nullptr;
    if((existingCount > 0) && existing.GetValueAtIndex(0, cmdDict))
    {
        firstCommandName = ::CFDictionaryGetValue(cmdDict, CFSTR("NAME"));
    }

	// Collect plist dicts for undeclared scripts.
	CFObj<CFMutableArrayRef> synthDicts(
		::CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks));

	for(CFIndex i = 0; i < dictCount; i++)
	{
		CFStringRef lowercaseKey = (CFStringRef)dictKeys[i];

		// Skip library/helper modules (names beginning with "lib_" or "lib.")
		if(::CFStringFind(lowercaseKey, CFSTR("lib_"), kCFCompareAnchored).location != kCFNotFound)
			continue;
		if(::CFStringFind(lowercaseKey, CFSTR("lib."), kCFCompareAnchored).location != kCFNotFound)
			continue;

		// Skip reserved internal command IDs
		if(::CFStringCompare(lowercaseKey, kOMCTopCommandID, kCFCompareCaseInsensitive) == kCFCompareEqualTo)
			continue;
		if(::CFStringCompare(lowercaseKey, CFSTR("main"), kCFCompareCaseInsensitive) == kCFCompareEqualTo)
			continue;

		// Skip <CommandName>.main scripts
		if(::CFStringFind(lowercaseKey, CFSTR(".main"), kCFCompareAnchored | kCFCompareBackwards).location != kCFNotFound)
			continue;

		// Skip if already declared
		if(::CFSetContainsValue(declaredIDs, lowercaseKey))
			continue;

		// Recover the original filesystem-case name from the path value so the
		// COMMAND_ID is usable as a case-sensitive lookup key in FindCommandIndex.
		CFStringRef scriptPath = (CFStringRef)dictValues[i];
		CFObj<CFURLRef> scriptURL( ::CFURLCreateWithFileSystemPath(
			kCFAllocatorDefault, scriptPath, kCFURLPOSIXPathStyle, false) );
		if(scriptURL == nullptr)
			continue;
		CFObj<CFURLRef> noExtURL(
			::CFURLCreateCopyDeletingPathExtension(kCFAllocatorDefault, scriptURL));
		if(noExtURL == nullptr)
			continue;
		CFObj<CFStringRef> originalName( ::CFURLCopyLastPathComponent(noExtURL) );
		if(originalName == nullptr)
			continue;

		// Find the NAME of the group this script belongs to by matching the prefix
		// of the command ID (segment before the first '.' or '_') against the NAME
		// keys already declared in existingCommands.
		CFTypeRef groupName = nullptr;
		{
			CFStringRef scriptID = originalName; // e.g. "AppletBuilder.general.loaded"
			CFIndex idLen = ::CFStringGetLength(scriptID);
			CFIndex prefixLen = idLen;
			for(CFIndex k = 0; k < idLen; k++)
			{
				UniChar c = ::CFStringGetCharacterAtIndex(scriptID, k);
				if(c == '.' || c == '_')
                {
                    prefixLen = k;
                    break;
                }
			}
			if(prefixLen > 0 && prefixLen < idLen)
			{
				CFObj<CFStringRef> prefix( ::CFStringCreateWithSubstring(
					kCFAllocatorDefault, scriptID, CFRangeMake(0, prefixLen)) );
				for(CFIndex k = 0; k < existingCount && groupName == nullptr; k++)
				{
					CFDictionaryRef d;
					if(!existing.GetValueAtIndex(k, d))
                        continue;
					CFTypeRef nameVal = ::CFDictionaryGetValue(d, CFSTR("NAME"));
					if(nameVal == nullptr || ::CFGetTypeID(nameVal) != ::CFStringGetTypeID())
                        continue;
					CFStringRef nameStr = (CFStringRef)nameVal;
					if(::CFStringCompare(nameStr, prefix, kCFCompareCaseInsensitive) == kCFCompareEqualTo)
						groupName = nameStr; // borrowed ref; dict keeps it alive
				}
			}
		}

		// Minimal plist dict — no COMMAND array means GetOneCommandParams will
		// default executionMode to kExecPopenScriptFile automatically.
		CFObj<CFMutableDictionaryRef> synthDict( ::CFDictionaryCreateMutable(
			kCFAllocatorDefault, 0,
			&kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) );
		::CFDictionarySetValue(synthDict, CFSTR("COMMAND_ID"), originalName.Get());
        
        if(groupName == nullptr)
            groupName = firstCommandName;
		
        if(groupName != nullptr)
			::CFDictionarySetValue(synthDict, CFSTR("NAME"), groupName);
		
        ::CFArrayAppendValue(synthDicts, synthDict);

//		LOG_CSTR("OMC->CreateAugmentedCommandArray: queuing synthetic plist entry for undeclared script\n");
	}

	if(::CFArrayGetCount(synthDicts) == 0)
		return nullptr;

	CFObj<CFMutableArrayRef> augmented(
		::CFArrayCreateMutableCopy(kCFAllocatorDefault, 0, existingCommands));
	CFIndex synthCount = ::CFArrayGetCount(synthDicts);
	for(CFIndex i = 0; i < synthCount; i++)
		::CFArrayAppendValue(augmented, ::CFArrayGetValueAtIndex(synthDicts, i));

	return augmented.Detach();
}


// The text between the paths of several files: the command's own SEPARATOR, else the one inherited from the parent
// context, else a new line. An empty SEPARATOR is a choice too: nothing between the paths.
static CFStringRef
GetMulObjSeparator(const CommandDescription &inCommand, const OMCContextData &inContextData)
{
	if(inCommand.mulObjSeparator != nullptr)
		return inCommand.mulObjSeparator.Get();

	if(inContextData.mulObjSeparator != nullptr)
		return inContextData.mulObjSeparator.Get();

	return CFSTR("\n");
}

CFMutableStringRef
OnMyCommand::CreateCommandStringWithObjects(CFArrayRef inFragments,
                                              CommandRuntimeData &commandRuntimeData,
                                              UInt16 escSpecialCharsMode)
{
    OMCContextData &contextData = commandRuntimeData.GetContextData();
	if( (inFragments == nullptr) || (mCommandList == nullptr) || (mCommandCount == 0) || (contextData.objectList.size() == 0) || (mCurrCommandIndex >= mCommandCount) )
		return nullptr;

	CFObj<CFMutableStringRef> theCommand( CFStringCreateMutable(kCFAllocatorDefault, 0) );
	if(theCommand == nullptr)
		return nullptr;

	CommandDescription &currCommand = GetCurrentCommand();

	ARefCountedObj<OMCDialog> activeDialog;
    activeDialog = OMCDialog::FindDialogByUUID(commandRuntimeData.GetAssociatedDialogUUID());

//	TRACE_CSTR("OnMyCommand. CreateCommandStringWithObjects\n" );

	if(currCommand.sortMethod == kSortMethodByName)
	{
		SortObjectListByName(contextData, (CFOptionFlags)currCommand.sortOptions, (bool)currCommand.sortAscending);
	}

	if( ((currCommand.prescannedCommandInfo & kOmcCommandContainsTextObject) != 0) && (contextData.clipboardText == nullptr) )
	{
        contextData.clipboardText.Adopt( OMCCopyClipboardText(currCommand.textReplaceOptions), kCFObjDontRetain );
	}

	ACFArr fragments(inFragments);
	CFIndex theCount = fragments.GetCount();
	
	// command's explicit values take priority; fall back to potential parent context values if not set
	CFStringRef mulObjPrefix = currCommand.mulObjPrefix != nullptr ? currCommand.mulObjPrefix.Get() : contextData.mulObjPrefix.Get();
	CFStringRef mulObjSuffix = currCommand.mulObjSuffix != nullptr ? currCommand.mulObjSuffix.Get() : contextData.mulObjSuffix.Get();
	CFStringRef mulObjSeparator = GetMulObjSeparator(currCommand, contextData);
	
	for(CFIndex i = 0; i < theCount; i++ )
	{
		CFStringRef fragmentRef = nullptr;
		if(fragments.GetValueAtIndex(i, fragmentRef))
		{
			AppendTextToCommand(theCommand, fragmentRef,
                                contextData.objectList.data(), contextData.objectList.size(), contextData.currObjectIndex,
                                contextData.clipboardText, currCommand,
                                commandRuntimeData, activeDialog,
								mulObjSeparator, mulObjPrefix, mulObjSuffix,
								escSpecialCharsMode );
		}
	}
	
	return theCommand.Detach();
}

//normally command is not localized but this API is used to create dynamic comamnd name, which might be localized
CFMutableStringRef
OnMyCommand::CreateCommandStringWithText(CFArrayRef inFragments,
                                           CFStringRef inObjTextRef,
                                           CommandRuntimeData &commandRuntimeData,
                                           UInt16 escSpecialCharsMode,
											CFStringRef inLocTableName /*= NULL*/,
                                           CFBundleRef inLocBundleRef /*= NULL*/)
{
	if( (inFragments == nullptr) || (mCommandList == nullptr) || (mCommandCount == 0) || (mCurrCommandIndex >= mCommandCount) )
		return NULL;

	CFObj<CFMutableStringRef> theCommand( ::CFStringCreateMutable( kCFAllocatorDefault, 0 ) );
	if(theCommand == nullptr)
		return nullptr;

	CommandDescription &currCommand = GetCurrentCommand();
	OMCContextData &contextData = commandRuntimeData.GetContextData();
	ARefCountedObj<OMCDialog> activeDialog = OMCDialog::FindDialogByUUID(commandRuntimeData.GetAssociatedDialogUUID());

	ACFArr fragments(inFragments);
	CFIndex theCount = fragments.GetCount();

	// command's explicit values take priority; fall back to potential parent context values if not set.
	// Needed without context objects too: a CHOOSE_*_DIALOG with ALLOW_MULTIPLE_ITEMS combines its paths with them.
	CFStringRef mulObjPrefix = currCommand.mulObjPrefix != nullptr ? currCommand.mulObjPrefix.Get() : contextData.mulObjPrefix.Get();
	CFStringRef mulObjSuffix = currCommand.mulObjSuffix != nullptr ? currCommand.mulObjSuffix.Get() : contextData.mulObjSuffix.Get();
	CFStringRef mulObjSeparator = GetMulObjSeparator(currCommand, contextData);

	for(CFIndex i = 0; i < theCount; i++ )
	{
		CFStringRef fragmentRef = nullptr;
		if( fragments.GetValueAtIndex(i, fragmentRef) )
		{
			AppendTextToCommand(theCommand, fragmentRef,
								nullptr, 0, -1,
								inObjTextRef, currCommand,
                                commandRuntimeData, activeDialog,
								mulObjSeparator, mulObjPrefix, mulObjSuffix,
								escSpecialCharsMode,
								inLocTableName, inLocBundleRef );
		}
	}
	
	return theCommand.Detach();
}

CFMutableDictionaryRef
OnMyCommand::CreateEnvironmentVariablesDict(CFStringRef inObjTextRef, CommandRuntimeData &commandRuntimeData)
{
	CommandDescription &currCommand = GetCurrentCommand();

	if( currCommand.customEnvironVariables == nullptr )
		return nullptr;

	//mutable copy
	CFObj<CFMutableDictionaryRef> outEnviron( ::CFDictionaryCreateMutableCopy( kCFAllocatorDefault,
													::CFDictionaryGetCount(currCommand.customEnvironVariables),
													currCommand.customEnvironVariables) );

    OMCContextData &contextData = commandRuntimeData.GetContextData();

	// command's explicit values take priority; fall back to potential parent context values if not set.
	// Needed without context objects too: a CHOOSE_*_DIALOG with ALLOW_MULTIPLE_ITEMS combines its paths with them.
	CFStringRef mulObjPrefix = currCommand.mulObjPrefix != nullptr ? currCommand.mulObjPrefix.Get() : contextData.mulObjPrefix.Get();
	CFStringRef mulObjSuffix = currCommand.mulObjSuffix != nullptr ? currCommand.mulObjSuffix.Get() : contextData.mulObjSuffix.Get();
	CFStringRef mulObjSeparator = GetMulObjSeparator(currCommand, contextData);

    if(contextData.objectList.size() > 0)
	{
		if(currCommand.sortMethod == kSortMethodByName)
		{
			SortObjectListByName(contextData, (CFOptionFlags)currCommand.sortOptions, (bool)currCommand.sortAscending);
		}

		if( ((currCommand.prescannedCommandInfo & kOmcCommandContainsTextObject) != 0) && (contextData.clipboardText == NULL) )
		{
            contextData.clipboardText.Adopt( OMCCopyClipboardText(currCommand.textReplaceOptions), kCFObjDontRetain );
		}

		PopulateEnvironList( outEnviron, commandRuntimeData,
                            contextData.objectList.data(), contextData.objectList.size(), contextData.currObjectIndex,
                            contextData.clipboardText, currCommand,
							mulObjSeparator, mulObjPrefix, mulObjSuffix);
	
	}
	else //if(inObjTextRef != NULL)
	{
		PopulateEnvironList( outEnviron, commandRuntimeData,
					nullptr, 0, -1,
					inObjTextRef, currCommand,
					mulObjSeparator, mulObjPrefix, mulObjSuffix);
	}

	// The generic spelling of the window UUID, alongside OMC's own OMC_-prefixed one. The remote
	// bridge's protocol names ACTIONUI_WINDOW_UUID (see ActionUIRemote/PROTOCOL.md section 9), and
	// a client is not an OMC client - actionui_remote.Window.from_environment() is the same call
	// whether the host is an OMC applet or any other ActionUI application.
	//
	// The UUID cannot ride the process environment the way the endpoint does, being per dialog
	// rather than per process, so the dictionary is the only route it has.
	//
	// Copied rather than recomputed so the two spellings cannot disagree. PopulateEnvironList
	// REMOVES the key when there is no associated dialog, so absence here is the correct signal.
	CFStringRef windowUUID = (CFStringRef)::CFDictionaryGetValue(outEnviron, CFSTR("OMC_ACTIONUI_WINDOW_UUID"));
	if((windowUUID != nullptr) && (ACFType<CFStringRef>::DynamicCast(windowUUID) != nullptr))
	{
		::CFDictionarySetValue(outEnviron, CFSTR("ACTIONUI_WINDOW_UUID"), windowUUID);
	}

	// And the endpoint's unprefixed spelling, for the same reason. The process environment covers
	// it for anything we spawn, but two modes spawn nothing: kExecTerminal and kExecITerm
	// serialize this dictionary into an export script (OMCEnvironmentExportScript.cpp) that
	// Terminal or iTerm runs, and Terminal is not our descendant - it inherits nothing from us.
	CFStringRef endpoint = (CFStringRef)::CFDictionaryGetValue(outEnviron, CFSTR("OMC_ACTIONUI_REMOTE_ENDPOINT"));
	if((endpoint != nullptr) && (ACFType<CFStringRef>::DynamicCast(endpoint) != nullptr))
	{
		::CFDictionarySetValue(outEnviron, CFSTR("ACTIONUI_REMOTE_ENDPOINT"), endpoint);
	}

	return outEnviron.Detach();
}

CFMutableStringRef
OnMyCommand::CreateCombinedStringWithObjects(CFArrayRef inArray,
                                               CommandRuntimeData &commandRuntimeData,
                                               CFStringRef inLocTableName,
                                               CFBundleRef inLocBundleRef)
{
//	TRACE_CSTR("OnMyCommand. beginning of CreateCombinedStringWithObject\n" );

//this may be called without object too
//	if( mContextData.objectList == NULL )
//		return NULL;

	if(inArray == nullptr)
		return nullptr;

	ACFArr objects(inArray);
	CFIndex theCount = objects.GetCount();
	if(theCount == 0)
		return nullptr;

	CommandDescription &currCommand = GetCurrentCommand();
    OMCContextData &contextData = commandRuntimeData.GetContextData();

	ARefCountedObj<OMCDialog> activeDialog = OMCDialog::FindDialogByUUID(commandRuntimeData.GetAssociatedDialogUUID());
    
	CFObj<CFMutableStringRef> thePath( CFStringCreateMutable(kCFAllocatorDefault, 0) );
	if(thePath == nullptr)
		return nullptr;

	for(CFIndex i = 0; i < theCount; i++ )
	{
		CFStringRef fragmentRef = nullptr;
		if( objects.GetValueAtIndex(i, fragmentRef) )
		{
			AppendTextToCommand(thePath, fragmentRef,
                                contextData.objectList.data(), contextData.objectList.size(), contextData.currObjectIndex,
								nullptr, currCommand,
                                commandRuntimeData, activeDialog,
								nullptr, nullptr, nullptr,
								kEscapeNone,
								inLocTableName, inLocBundleRef );
		}
	}
	
	return thePath.Detach();
}



void
OnMyCommand::AppendTextToCommand(CFMutableStringRef inCommandRef, CFStringRef inStrRef,
					OneObjProperties *inObjList, CFIndex inObjCount, CFIndex inCurrIndex,
					CFStringRef inObjTextRef, CommandDescription &currCommand,
                    CommandRuntimeData &commandRuntimeData, OMCDialog *activeDialog,
					CFStringRef inMultiSeparator, CFStringRef inMultiPrefix, CFStringRef inMultiSuffix,
					UInt16 escSpecialCharsMode, CFStringRef inLocTableName /*=nullptr*/, CFBundleRef inLocBundleRef/*=nullptr*/)
{
    OMCContextData &contextData = commandRuntimeData.GetContextData();
    
	CFStringRef newStrRef = NULL;
	CFObj<CFStringRef> newDel;
	bool releaseNewString = true;

	SpecialWordID specialWordID = GetSpecialWordID(inStrRef);

	switch(specialWordID)
	{
		case NO_SPECIAL_WORD:
		{
			newStrRef = inStrRef;//we do not own inStrRef so our deleter does not adopt it
			releaseNewString = false;
			if( (inStrRef != NULL) && (inLocTableName != NULL) && (inLocBundleRef != NULL) )//client wants us to localize text
			{
				newStrRef = ::CFCopyLocalizedStringFromTableInBundle( inStrRef, inLocTableName, inLocBundleRef, "");
				releaseNewString = true;
			}
		}
		break;
				
		case OBJ_TEXT:
			if(inObjTextRef != NULL)
				newStrRef = CreateEscapedStringCopy(inObjTextRef, escSpecialCharsMode);//we do not own inObjTextRef so we should never delete it
		break;
		
		case OBJ_PATH:
			newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
											CreateObjPath, NULL,
											inMultiSeparator, inMultiPrefix, inMultiSuffix,
											escSpecialCharsMode );
		break;
		
		case OBJ_PATH_NO_EXTENSION:
			newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
											CreateObjPathNoExtension, NULL,
											inMultiSeparator, inMultiPrefix, inMultiSuffix,
											escSpecialCharsMode );
		break;
		
		case OBJ_PARENT_PATH:
			newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
											CreateParentPath, NULL,
											inMultiSeparator, inMultiPrefix, inMultiSuffix,
											escSpecialCharsMode );
		break;
		
		case OBJ_NAME:
			newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
											CreateObjName, NULL,
											inMultiSeparator, inMultiPrefix, inMultiSuffix,
											escSpecialCharsMode );
		break;

		case OBJ_NAME_NO_EXTENSION:
			newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
											CreateObjNameNoExtension, NULL,
											inMultiSeparator, inMultiPrefix, inMultiSuffix,
											escSpecialCharsMode );
		break;
		
		case OBJ_EXTENSION_ONLY:
			newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
											CreateObjExtensionOnly, NULL,
											inMultiSeparator, inMultiPrefix, inMultiSuffix,
											escSpecialCharsMode );
		break;
		
		case OBJ_DISPLAY_NAME:
			newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
											CreateObjDisplayName, nullptr,
											inMultiSeparator, inMultiPrefix, inMultiSuffix,
											escSpecialCharsMode );
		break;
		
		case OBJ_COMMON_PARENT_PATH:
			if(commandRuntimeData.cachedCommonParentPath == nullptr)
            {
                commandRuntimeData.cachedCommonParentPath.Adopt( CreateCommonParentPath(inObjList, inObjCount), kCFObjDontRetain );
            }
	
			newStrRef = CreateEscapedStringCopy(commandRuntimeData.cachedCommonParentPath, escSpecialCharsMode);
		break;
		
		case OBJ_PATH_RELATIVE_TO_COMMON_PARENT:
			if(commandRuntimeData.cachedCommonParentPath == nullptr)
            {
                commandRuntimeData.cachedCommonParentPath.Adopt( CreateCommonParentPath(inObjList, inObjCount), kCFObjDontRetain );
            }
		
		
			newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
											CreateObjPathRelativeToBase, (void *)(CFStringRef)commandRuntimeData.cachedCommonParentPath,
											inMultiSeparator, inMultiPrefix, inMultiSuffix,
											escSpecialCharsMode );
		break;
		
		case DLG_INPUT_TEXT:
			newStrRef = CreateEscapedStringCopy(commandRuntimeData.inputText, escSpecialCharsMode);
		break;

		case DLG_SAVE_AS_PATH:
			newStrRef = CreatePathFromCFURL(contextData.saveAsPath, escSpecialCharsMode);
		break;
		
		case DLG_SAVE_AS_PARENT_PATH:
			newStrRef = CreateParentPathFromCFURL(contextData.saveAsPath, escSpecialCharsMode);
		break;
		
		case DLG_SAVE_AS_NAME:
			newStrRef = CreateNameFromCFURL(contextData.saveAsPath, escSpecialCharsMode);
		break;
		
		case DLG_SAVE_AS_NAME_NO_EXTENSION:
			newStrRef = CreateNameNoExtensionFromCFURL(contextData.saveAsPath, escSpecialCharsMode);
		break;
		
		case DLG_SAVE_AS_EXTENSION_ONLY:
			newStrRef = CreateExtensionOnlyFromCFURL(contextData.saveAsPath, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FILE_PATH:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreatePathFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FILE_PARENT_PATH:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreateParentPathFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FILE_NAME:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreateNameFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FILE_NAME_NO_EXTENSION:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreateNameNoExtensionFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FILE_EXTENSION_ONLY:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreateExtensionOnlyFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FOLDER_PATH:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreatePathFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FOLDER_PARENT_PATH:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreateParentPathFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FOLDER_NAME:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreateNameFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FOLDER_NAME_NO_EXTENSION:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreateNameNoExtensionFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_FOLDER_EXTENSION_ONLY:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreateExtensionOnlyFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;

		case DLG_CHOOSE_OBJECT_PATH:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreatePathFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_OBJECT_PARENT_PATH:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreateParentPathFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_OBJECT_NAME:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreateNameFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;
		
		case DLG_CHOOSE_OBJECT_NAME_NO_EXTENSION:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreateNameNoExtensionFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;

		case DLG_CHOOSE_OBJECT_EXTENSION_ONLY:
			newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreateExtensionOnlyFromCFURL,
			                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, escSpecialCharsMode);
		break;

		case DLG_PASSWORD:
			newStrRef = CreateEscapedStringCopy(commandRuntimeData.inputText, escSpecialCharsMode);
		break;
		
		// this is deprecated. The engine framework's paths as below are preferred since version 2.0
		case MY_BUNDLE_PATH:
		{
			if(mBundleRef != nullptr)
			{
				CFObj<CFURLRef> abracodeFrameworkPath( ::CFBundleCopyBundleURL(mBundleRef) );
				newStrRef = CreatePathFromCFURL(abracodeFrameworkPath, escSpecialCharsMode);
			}
			else
			{
				LOG_CSTR( "OMC: MY_BUNDLE_PATH. bundle ref is NULL\n" );
			}
		}
		break;

		case OMC_RESOURCES_PATH:
			newStrRef = CreateEscapedStringCopy(mOmcResourcesPath, escSpecialCharsMode);
		break;
		
		case OMC_SUPPORT_PATH:
			newStrRef = CreateEscapedStringCopy(mOmcSupportPath, escSpecialCharsMode);
		break;
	
		case APP_BUNDLE_PATH:
		case MY_HOST_BUNDLE_PATH:
			newStrRef = CreateEscapedStringCopy(mMyHostBundlePath, escSpecialCharsMode);
		break;
		
		case MY_EXTERNAL_BUNDLE_PATH:
		{
			if(currCommand.externalBundlePath != nullptr)
			{
				newStrRef = CreateEscapedStringCopy(currCommand.externalBundlePath, escSpecialCharsMode);
			}
			else
			{
				CFObj<CFStringRef> externBundleStr( CreateDefaultExternBundleString(currCommand.name) );
				newStrRef = CreateEscapedStringCopy(externBundleStr, escSpecialCharsMode);
			}
		}
		break;

//no need to escape process id
		case APP_PROCESS_ID:
			newStrRef = CFStringCreateWithFormat( kCFAllocatorDefault, nullptr, CFSTR("%d"), getpid() );
		break;

		case APP_DATA_PATH:
			if(mAppDataPath != nullptr)
				newStrRef = CreateEscapedStringCopy(mAppDataPath, escSpecialCharsMode);
		break;

		case FRONT_PROCESS_ID:
		{
			pid_t frontPID = 0;
			if((mHostApp == kOMCHostApp_ShortcutsObserver) && (mFrontProcessPID != 0))
				frontPID = mFrontProcessPID;
			else
				frontPID = OMCGetFrontAppPID();

			newStrRef = CFStringCreateWithFormat( kCFAllocatorDefault, nullptr, CFSTR("%d"), frontPID );
		}
		break;
		
		case FRONT_APPLICATION_NAME:
		{
			CFObj<CFStringRef> frontAppStr;
			if((mHostApp == kOMCHostApp_ShortcutsObserver) && (mFrontProcessPID != 0))
				frontAppStr.Adopt(OMCCopyAppNameForPID(mFrontProcessPID) );

			if(frontAppStr == nullptr)
				frontAppStr.Adopt(OMCCopyFrontAppName());
			
			if(frontAppStr != nullptr)
				newStrRef = CreateEscapedStringCopy(frontAppStr, escSpecialCharsMode);
		}
		break;

		case ACTIONUI_VIEW_VALUE:
        case ACTIONUI_TABLE_VALUE:
        case ACTIONUI_TABLE_ALL_ROWS:
        {
            if(activeDialog != nullptr)
            {
                newStrRef = activeDialog->CreateControlValue(specialWordID, inStrRef, escSpecialCharsMode, false);
            }
		}
		break;
		
//no need to escape guid
		case NIB_DLG_GUID:
		case ACTIONUI_WINDOW_UUID:
		{
            if(activeDialog != nullptr)
            {
                newStrRef = activeDialog->GetDialogUUID();
                releaseNewString = false;
            }
		}
		break;
		
		case CURRENT_COMMAND_GUID:
		{
            newStrRef = commandRuntimeData.GetCommandUUID();
            releaseNewString = false;
		}
		break;

		case PARENT_COMMAND_GUID:
		{
            newStrRef = commandRuntimeData.GetParentCommandUUID();
            releaseNewString = false;
		}
		break;

		case PARENT_DIALOG_GUID:
		{
            newStrRef = commandRuntimeData.GetParentDialogUUID();
            releaseNewString = false;
		}
		break;

		case ACTIONUI_TRIGGER_VIEW_ID:
		case ACTIONUI_TRIGGER_VIEW_PART_ID:
		case ACTIONUI_TRIGGER_CONTEXT:
			// Trigger-context tokens are resolved when the triggering event is dispatched, not as
			// inline command-text substitutions, so nothing is appended here. Listed explicitly to
			// keep the SpecialWordID switch exhaustive (-Wswitch).
			break;

		case TRIGGER_URL:
			// Deliberately not substituted: the URL is written by whoever sent the link, and
			// pasting it into command text would hand that sender a place in the shell command.
			// It is available as the OMC_TRIGGER_URL environment variable only.
			break;

		case ACTIONUI_REMOTE_ENDPOINT:
		{
			// Unlike the trigger tokens this one IS resolvable here: it is a property of the
			// process, not of an event. NULL until an ActionUI window has started the bridge,
			// which substitutes as empty - the same as any other unset special word.
			const char *endpoint = OMCGetActionUIRemoteEndpoint();
			if(endpoint != NULL)
				newStrRef = ::CFStringCreateWithFileSystemRepresentation(kCFAllocatorDefault, endpoint);
		}
		break;
	}

	if(newStrRef != NULL)
	{
		if(releaseNewString)
			newDel.Adopt(newStrRef);
		::CFStringAppend( inCommandRef, newStrRef );
	}
}


void
OnMyCommand::PopulateEnvironList(CFMutableDictionaryRef ioEnvironList, CommandRuntimeData &commandRuntimeData,
					OneObjProperties *inObjList, CFIndex inObjCount, CFIndex inCurrIndex,
					CFStringRef inObjTextRef, CommandDescription &currCommand,
					CFStringRef inMultiSeparator, CFStringRef inMultiPrefix, CFStringRef inMultiSuffix)
{
    OMCContextData &contextData = commandRuntimeData.GetContextData();
    
	CFIndex itemCount = ::CFDictionaryGetCount(ioEnvironList);
	std::vector<void *> keyList(itemCount); // OK to create empty container if itemCount == 0
	if(itemCount > 0)
	{
		CFDictionaryGetKeysAndValues(ioEnvironList, (const void **)keyList.data(), NULL);
	}
	
	ARefCountedObj<OMCDialog> activeDialog;
    activeDialog = OMCDialog::FindDialogByUUID(commandRuntimeData.GetAssociatedDialogUUID());

	for(CFIndex i = 0; i < itemCount; i++)
	{
		CFStringRef newStrRef = NULL;
		CFObj<CFStringRef> newDel;
		bool releaseNewString = true;
        bool keepExistingKeyValue = false;

		CFStringRef theKey = ACFType<CFStringRef>::DynamicCast( keyList[(size_t)i] );
		SpecialWordID specialWordID = GetSpecialEnvironWordID(theKey);

		switch(specialWordID)
		{
			case NO_SPECIAL_WORD:
				newStrRef = NULL; // we do not have special dynamic value
                keepExistingKeyValue = true; // it is a custom env var, keep it as-is
			break;
					
			case OBJ_TEXT: //always exported
				newStrRef = inObjTextRef;
				releaseNewString = false;//we do not own inObjTextRef so we should never delete it
			break;
			
			case OBJ_PATH: //always exported
				newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
												CreateObjPath, NULL,
												inMultiSeparator, inMultiPrefix, inMultiSuffix,
												kEscapeNone );
			break;
			
			case OBJ_PATH_NO_EXTENSION:
				newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
												CreateObjPathNoExtension, NULL,
												inMultiSeparator, inMultiPrefix, inMultiSuffix,
												kEscapeNone );
			break;
			
			case OBJ_PARENT_PATH:
				newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
												CreateParentPath, NULL,
												inMultiSeparator, inMultiPrefix, inMultiSuffix,
												kEscapeNone );
			break;
			
			case OBJ_NAME:
				newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
												CreateObjName, NULL,
												inMultiSeparator, inMultiPrefix, inMultiSuffix,
												kEscapeNone );
			break;

			case OBJ_NAME_NO_EXTENSION:
				newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
												CreateObjNameNoExtension, NULL,
												inMultiSeparator, inMultiPrefix, inMultiSuffix,
												kEscapeNone );
			break;
			
			case OBJ_EXTENSION_ONLY:
				newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
												CreateObjExtensionOnly, NULL,
												inMultiSeparator, inMultiPrefix, inMultiSuffix,
												kEscapeNone );
			break;
			
			case OBJ_DISPLAY_NAME:
				newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
												CreateObjDisplayName, NULL,
												inMultiSeparator, inMultiPrefix, inMultiSuffix,
												kEscapeNone );
			break;
			
			case OBJ_COMMON_PARENT_PATH:
				if(commandRuntimeData.cachedCommonParentPath == nullptr)
                {
                    commandRuntimeData.cachedCommonParentPath.Adopt( CreateCommonParentPath(inObjList, inObjCount), kCFObjDontRetain );
                }
		
				newStrRef = commandRuntimeData.cachedCommonParentPath;
				releaseNewString = false;
			break;
			
			case OBJ_PATH_RELATIVE_TO_COMMON_PARENT:
				if(commandRuntimeData.cachedCommonParentPath == nullptr)
                {
                    commandRuntimeData.cachedCommonParentPath.Adopt( CreateCommonParentPath(inObjList, inObjCount), kCFObjDontRetain );
                }
                
				newStrRef = CreateStringFromListOrSingleObject( inObjList, inObjCount, inCurrIndex,
												CreateObjPathRelativeToBase, (void *)(CFStringRef)commandRuntimeData.cachedCommonParentPath,
												inMultiSeparator, inMultiPrefix, inMultiSuffix,
												kEscapeNone );
			break;
			
			case DLG_INPUT_TEXT:
				newStrRef = commandRuntimeData.inputText.Get();
				releaseNewString = false;
			break;

			case DLG_SAVE_AS_PATH:
				newStrRef = CreatePathFromCFURL(contextData.saveAsPath, kEscapeNone);
			break;
			
			case DLG_SAVE_AS_PARENT_PATH:
				newStrRef = CreateParentPathFromCFURL(contextData.saveAsPath, kEscapeNone);
			break;
			
			case DLG_SAVE_AS_NAME:
				newStrRef = CreateNameFromCFURL(contextData.saveAsPath, kEscapeNone);
			break;
			
			case DLG_SAVE_AS_NAME_NO_EXTENSION:
				newStrRef = CreateNameNoExtensionFromCFURL(contextData.saveAsPath, kEscapeNone);
			break;
			
			case DLG_SAVE_AS_EXTENSION_ONLY:
				newStrRef = CreateExtensionOnlyFromCFURL(contextData.saveAsPath, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FILE_PATH:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreatePathFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FILE_PARENT_PATH:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreateParentPathFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FILE_NAME:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreateNameFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FILE_NAME_NO_EXTENSION:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreateNameNoExtensionFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FILE_EXTENSION_ONLY:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFilePaths, CreateExtensionOnlyFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FOLDER_PATH:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreatePathFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FOLDER_PARENT_PATH:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreateParentPathFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FOLDER_NAME:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreateNameFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FOLDER_NAME_NO_EXTENSION:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreateNameNoExtensionFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_FOLDER_EXTENSION_ONLY:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseFolderPaths, CreateExtensionOnlyFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;

			case DLG_CHOOSE_OBJECT_PATH:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreatePathFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_OBJECT_PARENT_PATH:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreateParentPathFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_OBJECT_NAME:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreateNameFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;
			
			case DLG_CHOOSE_OBJECT_NAME_NO_EXTENSION:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreateNameNoExtensionFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;

			case DLG_CHOOSE_OBJECT_EXTENSION_ONLY:
				newStrRef = CreateStringFromCFURLArray(contextData.chooseObjectPaths, CreateExtensionOnlyFromCFURL,
				                                      inMultiSeparator, inMultiPrefix, inMultiSuffix, kEscapeNone);
			break;

			case DLG_PASSWORD:
				newStrRef = commandRuntimeData.inputText.Get();
				releaseNewString = false;
			break;
			
			// this is deprecated. The engine framework's paths as below are preferred since version 2.0
			case MY_BUNDLE_PATH:
			{
				if(mBundleRef != NULL)
				{
					CFObj<CFURLRef> myBundlePathURL( ::CFBundleCopyBundleURL(mBundleRef) );
					if(myBundlePathURL != NULL)
						newStrRef = CreatePathFromCFURL(myBundlePathURL, kEscapeNone);
				}
				else
				{
					LOG_CSTR( "OMC: MY_BUNDLE_PATH. bundle ref is NULL\n" );
				}
			}
			break;
			
			case OMC_RESOURCES_PATH: //always exported
			{
				newStrRef = mOmcResourcesPath;
				releaseNewString = false;
			}
			break;
			
			case OMC_SUPPORT_PATH: //always exported
			{
				newStrRef = mOmcSupportPath;
				releaseNewString = false;
			}
			break;

			case APP_BUNDLE_PATH: //always exported
			case MY_HOST_BUNDLE_PATH: //deprecated as of OMC 4.0
				newStrRef = mMyHostBundlePath;
				releaseNewString = false;
			break;
			
			case MY_EXTERNAL_BUNDLE_PATH:
			{
				if(currCommand.externalBundlePath != nullptr)
				{
					newStrRef = currCommand.externalBundlePath;
					releaseNewString = false;
				}
				else
				{
					newStrRef = CreateDefaultExternBundleString(currCommand.name);
				}
			}
			break;

			case APP_PROCESS_ID: //always exported
				newStrRef = CFStringCreateWithFormat( kCFAllocatorDefault, nullptr, CFSTR("%d"), getpid() );
			break;

			case APP_DATA_PATH: //always exported
				newStrRef = mAppDataPath;
				releaseNewString = false;
			break;

			case FRONT_PROCESS_ID:
			{
				pid_t frontPID = 0;
				if((mHostApp == kOMCHostApp_ShortcutsObserver) && (mFrontProcessPID != 0))
					frontPID = mFrontProcessPID;
				else
					frontPID = OMCGetFrontAppPID();
				
				newStrRef = CFStringCreateWithFormat( kCFAllocatorDefault, nullptr, CFSTR("%d"), frontPID );
			}
			break;
			
			case FRONT_APPLICATION_NAME:
			{
				CFObj<CFStringRef> frontAppStr;
				if((mHostApp == kOMCHostApp_ShortcutsObserver) && (mFrontProcessPID != 0))
					frontAppStr.Adopt(OMCCopyAppNameForPID(mFrontProcessPID) );
				
				if(frontAppStr == nullptr)
					frontAppStr.Adopt(OMCCopyFrontAppName());
				
				newStrRef = frontAppStr.Detach();
			}
			break;

			//regular control values are always exported with AddEnvironmentVariablesForAllControls below

			//special on-demand value, which is costly to obtain
			case ACTIONUI_TABLE_ALL_ROWS:
			{
				if(activeDialog != nullptr)
					newStrRef = activeDialog->CreateControlValue(specialWordID, theKey, kEscapeNone, true);
			}
			break;

			// ActionUI control-trigger context — only set when the subcommand was dispatched
			// from an ActionUI action handler (e.g. a row-click in a table).
			// Always exported via alwaysExport=true; absent when not triggered from a control.
			case ACTIONUI_TRIGGER_VIEW_ID:
			{
				if(commandRuntimeData.controlContextViewID >= 0)
					newStrRef = ::CFStringCreateWithFormat(kCFAllocatorDefault, nullptr, CFSTR("%ld"),
					                                       (long)commandRuntimeData.controlContextViewID);
			}
			break;

			case ACTIONUI_TRIGGER_VIEW_PART_ID:
			{
				if(commandRuntimeData.controlContextViewPartID >= 0)
					newStrRef = ::CFStringCreateWithFormat(kCFAllocatorDefault, nullptr, CFSTR("%ld"),
					                                       (long)commandRuntimeData.controlContextViewPartID);
			}
			break;

			case ACTIONUI_TRIGGER_CONTEXT:
			{
				if(commandRuntimeData.controlContextJSON != nullptr)
				{
					newStrRef = commandRuntimeData.controlContextJSON;
					releaseNewString = false;
				}
			}
			break;

			case NIB_DLG_GUID: //always exported
			case ACTIONUI_WINDOW_UUID:
			{
                newStrRef = commandRuntimeData.GetAssociatedDialogUUID();
                releaseNewString = false;
			}
			break;

			case ACTIONUI_REMOTE_ENDPOINT: //always exported, but only while a bridge is running
			{
                const char *endpoint = OMCGetActionUIRemoteEndpoint();
                if(endpoint != NULL)
                    newStrRef = ::CFStringCreateWithFileSystemRepresentation(kCFAllocatorDefault, endpoint);
			}
			break;
			
			case CURRENT_COMMAND_GUID: //always exported. the side effect is that we now always check for next command in /tmp/OMC/current-command.id file
			{
                newStrRef = commandRuntimeData.GetCommandUUID();
                releaseNewString = false;
			}
			break;

			case PARENT_COMMAND_GUID: //always exported
			{
                newStrRef = commandRuntimeData.GetParentCommandUUID();
                releaseNewString = false;
			}
			break;

			case PARENT_DIALOG_GUID: //always exported
			{
                newStrRef = commandRuntimeData.GetParentDialogUUID();
                releaseNewString = false;
			}
			break;

			case TRIGGER_URL: //always exported, but only for a command chain started by a URL
			{
				if(commandRuntimeData.triggerURL != nullptr)
				{
					newStrRef = commandRuntimeData.triggerURL;
					releaseNewString = false;
				}
			}
			break;

			// WARNING for whoever adds the next alwaysExport=true row to SpecialWordAndIDList (CommandDescription.cpp):
			// this default is what makes -Wswitch silent HERE, so the compiler will NOT tell you
			// that you forgot a case, and the failure is silent AND destructive rather than merely
			// an empty value: newStrRef stays NULL with keepExistingKeyValue false, so the loop
			// below REMOVES the key from the dictionary and the variable does not exist at all for
			// the command. The sibling switch in AppendTextToCommand has no default and DOES catch
			// a missing case as a build warning - do not "fix" that one by adding a default to it.
			//
			// Only two IDs legitimately land here, both of them dynamic control words that
			// AddEnvironmentVariablesForAllControls supplies below instead of this switch:
			// ACTIONUI_VIEW_VALUE, ACTIONUI_TABLE_VALUE (the nib dialogs' words went in 6.0).
			// Spelling those out as explicit cases would restore -Wswitch here with no
			// behavior change at all.
			//
			// COUNT THEM, do not guess: the set is (enumerators in SpecialWordID) minus (cases
			// in THIS switch), and the two switches over this enum do not handle the same set.
			default:
			break;
		}

		if(newStrRef != NULL)
		{
			if(releaseNewString)
				newDel.Adopt(newStrRef, kCFObjDontRetain);
			::CFDictionarySetValue(ioEnvironList, theKey, newStrRef);
		}
        else if(!keepExistingKeyValue)
        {
            CFDictionaryRemoveValue(ioEnvironList, theKey);
        }
	}
	
	if(activeDialog != nullptr)
		activeDialog->AddEnvironmentVariablesForAllControls(ioEnvironList);
}


CFStringRef
OnMyCommand::CreateDynamicCommandName(const CommandDescription &currCommand,
                                        CommandRuntimeData &commandRuntimeData,
                                        CFStringRef inLocTableName,
                                        CFBundleRef inLocBundleRef)
{
    OMCContextData &contextData = commandRuntimeData.GetContextData();
    
	CFObj<CFStringRef> commandName;
	if( (contextData.objectList.size() > 1) && (currCommand.namePlural != NULL) )
	{
		if(inLocTableName != NULL)
			commandName.Adopt( ::CFCopyLocalizedStringFromTableInBundle( currCommand.namePlural, inLocTableName, inLocBundleRef, "") );
		else
			commandName.Adopt( currCommand.namePlural, kCFObjRetain );
	}
	else if( currCommand.nameIsDynamic && currCommand.nameContainsDynamicText && (contextData.contextText != NULL) )
	{
		//clip the text here to reasonable size,
		const CFIndex kMaxCharCount = 60;
		CFIndex totalLen = ::CFStringGetLength( contextData.contextText );
		CFIndex theLen = totalLen;
		CFObj<CFMutableStringRef> newString;
		bool textIsClipped = false;
		if(theLen > kMaxCharCount)
		{
			CFObj<CFStringRef> shortString( ::CFStringCreateWithSubstring(kCFAllocatorDefault, contextData.contextText, CFRangeMake(0, kMaxCharCount)) );
			newString.Adopt( ::CFStringCreateMutableCopy(kCFAllocatorDefault, kMaxCharCount + 4, shortString) );
			textIsClipped = true;
		}
		else
		{
			newString.Adopt( ::CFStringCreateMutableCopy(kCFAllocatorDefault, kMaxCharCount + 4, contextData.contextText) );
		}

		::CFStringTrimWhitespace( newString );
		totalLen = ::CFStringGetLength( newString );
		theLen = totalLen;

		CFObj<CFStringRef> subString;
		//first find the line break within first 60 chars
		CFObj<CFMutableCharacterSetRef> linebreakSet( ::CFCharacterSetCreateMutable(kCFAllocatorDefault) );
		::CFCharacterSetAddCharactersInRange( linebreakSet, CFRangeMake(0x0A, 1) );//LF
		::CFCharacterSetAddCharactersInRange( linebreakSet, CFRangeMake(0x0D, 1) );//CR
		CFRange linebreakRange = CFRangeMake(0, 0);
		Boolean isLinebreakFound = ::CFStringFindCharacterFromSet(newString, linebreakSet, CFRangeMake(0, theLen), 0, &linebreakRange);
		if( isLinebreakFound && (linebreakRange.location > 0) ) //allow at least 1 character before line break
		{
			theLen = linebreakRange.location;
			subString.Adopt( ::CFStringCreateWithSubstring(kCFAllocatorDefault, newString, CFRangeMake(0, theLen)) );
		}
		else if( textIsClipped )
		{//find last whitechar in the clipped string
			CFRange subRange = CFRangeMake(0, theLen);
			CFCharacterSetRef theWhiteCharsSet = ::CFCharacterSetGetPredefined( kCFCharacterSetWhitespaceAndNewline );
			Boolean whitespaceFound = ::CFStringFindCharacterFromSet(newString, theWhiteCharsSet, subRange, kCFCompareBackwards, &subRange);
			if( whitespaceFound && (subRange.location > 0) )
				theLen = subRange.location;
		
			subString.Adopt( ::CFStringCreateWithSubstring(kCFAllocatorDefault, newString, CFRangeMake(0, theLen)) );
		}
		else
		{
			subString.Adopt( newString, kCFObjRetain );
		}
		
		if(theLen < totalLen)
		{
			CFObj<CFMutableStringRef> shortenedString( ::CFStringCreateMutableCopy(kCFAllocatorDefault, kMaxCharCount + 4, subString) );
			::CFStringAppend(shortenedString, CFSTR("...") );
			commandName.Adopt( CreateCommandStringWithText(currCommand.name,
                                                      shortenedString,
                                                      commandRuntimeData,
                                                      kEscapeNone,
                                                      inLocTableName,
                                                      inLocBundleRef) );
		}
		else
		{//short enough and no newlines to use the whole string
			commandName.Adopt( CreateCommandStringWithText(currCommand.name,
                                                      newString,
                                                      commandRuntimeData,
                                                      kEscapeNone,
                                                      inLocTableName,
                                                      inLocBundleRef) );
		}
	}
	else
	{
		commandName.Adopt( CreateCombinedStringWithObjects(currCommand.name,
                                                      commandRuntimeData,
                                                      inLocTableName,
                                                      inLocBundleRef) );
	}

	return commandName.Detach();
}


//subcommand should have the same name as main command and unique command ID
//0 is not a valid subcommand number

SInt32
OnMyCommand::FindSubcommandIndex(CFArrayRef inName, CFStringRef inCommandID)
{
	if( (mCommandList == NULL) || (inCommandID == NULL) )
		return -1;
	
	for(UInt32 i = 0; i < mCommandCount; i++)
	{
		if( (mCommandList[i].commandID != NULL) && ::CFEqual(mCommandList[i].commandID, inCommandID) )
		{
			if(inName == NULL) //name not provided - use the first one found
				return i;
			
			if(mCommandList[i].name != NULL)
			{
				if( ::CFEqual(mCommandList[i].name, inName) )
				{
					return i;
				}
			}
		}
	}
	return -1;//not found
}

//this allows finding by id or by name. It is used by find by next command where ID may point to a command with different name

SInt32
OnMyCommand::FindCommandIndex(CFArrayRef inName, CFStringRef inCommandID)
{
	if( mCommandList == NULL )
		return -1;
	
	SInt32 foundByID = -1;
	SInt32 foundByName = -1;
	
	for(UInt32 i = 0; i < mCommandCount; i++)
	{
		if((inCommandID != NULL) && (mCommandList[i].commandID != NULL) && ::CFEqual(mCommandList[i].commandID, inCommandID))
		{
			if(inName == NULL) // name not provided - use the first one found by id
				return i;
			else if( (mCommandList[i].name != NULL) && ::CFEqual(mCommandList[i].name, inName) )
				return i; //name and id matched - best case scenario
			
			foundByID = i;
		}
		else if((inName != NULL) && (mCommandList[i].name != NULL)  && ::CFEqual(mCommandList[i].name, inName))
        {
            if(foundByName < 0) // take the first one found by name, not the last one
                foundByName = i;
        }
	}
	
	// id is more important than name
	if(foundByID > -1)
		return foundByID;

    if(inCommandID == NULL)
        return foundByName; // last resort if command id not provided

	// resolve the main command by its implicit "<NAME>.main" / "main" id
	// (e.g. NEXT_COMMAND_ID pointing at the main command by its conventional id)
	{
		SInt32 mainIndex = FindMainCommandByImplicitID(inCommandID);
		if(mainIndex >= 0)
			return mainIndex;
	}

    return -1;
}


//inCommandName is needed to find the subcommand with the same name

OSStatus
OnMyCommand::ExecuteSubcommand(CFArrayRef inCommandName, CFStringRef inCommandID, CommandRuntimeData *parentCommandRuntimeData, CFTypeRef inContext)
{
    CFStringRef dialogUUID = nullptr;
    if(parentCommandRuntimeData != nullptr)
    {
        dialogUUID = parentCommandRuntimeData->GetAssociatedDialogUUID();
    }

    SInt32 commandIndex;
	if((dialogUUID != NULL) && OMCDialog::IsPredefinedDialogCommandID(inCommandID))
		commandIndex = FindSubcommandIndex(inCommandName, inCommandID); //only strict subcommand for predefined dialog commands
	else																//(command name must match)
		commandIndex = FindCommandIndex(inCommandName, inCommandID);//relaxed rules when no dialog or custom command id
																	//(for example when used for next command)
	return ExecuteSubcommand(commandIndex, parentCommandRuntimeData, inContext);
}

// No such subcommand: Carbon's eventNotHandledErr, the value callers have always received
static const OSStatus kSubcommandNotHandledErr = -9874;

OSStatus
OnMyCommand::ExecuteSubcommand(SInt32 commandIndex, CommandRuntimeData *parentCommandRuntimeData, CFTypeRef inContext)
{
    if(commandIndex < 0)
    {
        return kSubcommandNotHandledErr;
    }
    
    if((mCommandList == nullptr) || (mCommandCount == 0))
    {
        return kSubcommandNotHandledErr;
    }
    
    SInt32 parentCommandIndex = mCurrCommandIndex;
    OSStatus err = noErr;
    
	try
	{
		//we don't want errors from previous subcommands to persist
		//we start clean
		mError = noErr;
        
        OMCContextData *parentContextData = nullptr;
        if(parentCommandRuntimeData != nullptr)
        {
            parentContextData = &(parentCommandRuntimeData->GetContextData());
        }
        
        err = CommonContextCheck( inContext, nullptr, parentContextData, nullptr, commandIndex );
		if(err == noErr)
        {
            err = ExecuteCommand(commandIndex, parentCommandRuntimeData);
        }
	}
	catch(...)
	{
		err = -1;
	}

	if(err != noErr)
    {
        mError = err;
    }
    
	mCurrCommandIndex = parentCommandIndex;
	
	return err;
}


CFBundleRef
OnMyCommand::GetCurrentCommandExternBundle()
{
	CommandDescription &currCommand = GetCurrentCommand();

	if( currCommand.externBundleResolved )
		return currCommand.externBundle;//NULL or not NULL - we have been here before so don't repeat the costly steps
	
	currCommand.externBundleResolved = true;

	if( currCommand.externalBundlePath != nullptr )
	{
		CFObj<CFURLRef> bundleURL( ::CFURLCreateWithFileSystemPath(kCFAllocatorDefault, currCommand.externalBundlePath, kCFURLPOSIXPathStyle, true) );
		if(bundleURL != nullptr)
		{
			currCommand.externBundle.Adopt( CreateBundleFromURL(bundleURL) );
			if(currCommand.externBundle != nullptr)
				return currCommand.externBundle;
		}
	}

	//not explicitly set but might exist - so check it now, unless this is an applet, whose own
	//commands never come from the implicit Application Support bundle (OMCHostUsesDefaultExternBundles)
	static const bool sUsesDefaultExternBundles = OMCHostUsesDefaultExternBundles(::CFBundleGetMainBundle());
	if( !sUsesDefaultExternBundles )
		return currCommand.externBundle; //NULL
	currCommand.externBundle.Adopt( CreateDefaultExternBundleRef(currCommand.name) );
	
	return currCommand.externBundle;
}
