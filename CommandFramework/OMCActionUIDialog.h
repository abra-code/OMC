//
//  OMCActionUIDialog.h
//  Abracode
//
//  Created by Tomasz Kukielka on 2/17/26.
//  Copyright 2026 Abracode. All rights reserved.
//

class OnMyCommand;
#include "OMCDialog.h"

class CommandRuntimeData;

class OMCActionUIDialog: public OMCDialog
{
public:
						OMCActionUIDialog()
						{
						}

	virtual				~OMCActionUIDialog() { }

	virtual void		CopyAllControlValues(CFSetRef requestedNibControls, SelectionIterator *inSelIterator) noexcept override;
	virtual CFStringRef	CreateControlValue(SInt32 inSpecialWordID, CFStringRef inControlString, UInt16 escSpecialCharsMode, bool isEnvStyle) noexcept override;
	virtual void		AddEnvironmentVariablesForAllControls(CFMutableDictionaryRef ioEnvironList) noexcept override;

	// VALUES_NOT_EXPORTED: the ids (numbers, or strings of digits) of the views whose values the commands
	// do not get as environment variables. Their __ACTIONUI_VIEW_N_VALUE__ words still work.
	void				SetValuesNotExported(CFArrayRef inViewIDs) noexcept;

private:
	CFObj<CFMutableSetRef> mViewIDsNotExported; // the ids as strings, as in mControlValues
};


// RunActionUIDialog, which opens the window around this dialog, is in OMCActionUIWindow.h
