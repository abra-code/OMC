//
//  OMCActionUIDialog.mm
//  Abracode
//
//  Created by Tomasz Kukielka on 2/17/26.
//  Copyright 2026 Abracode. All rights reserved.
//

#import "OMCActionUIDialog.h"
#include "OnMyCommand.h"
#include "CommandRuntimeData.h"
#include "OMCDialogControlHelpers.h"
#include "ACFType.h"
#include "OMCStrings.h"
#include "OMCActionUIControls.h"

#pragma mark -

#if CURRENT_OMC_VERSION >= 50000

void
OMCActionUIDialog::CopyAllControlValues(CFSetRef requestedNibControls, SelectionIterator *inSelIterator) noexcept
{
    // Let the base class collect standard control values via allControlValues:andProperties:withIterator:
    OMCDialog::CopyAllControlValues(requestedNibControls, inSelIterator);

    // No accessor: the window's controller is gone, and with it the engine's reads of the window,
    // as for a nib window (its ActionUI model may outlive it for the bridge, see
    // OMCActionUIModelLifetime.h). Keep the values collected while it lived (a blocking window's
    // command reads them after it closed).
    if((requestedNibControls == nullptr) || (mControlAccessor == nullptr))
        return;

    CFIndex specialWordCount = ::CFSetGetCount(requestedNibControls);
    if(specialWordCount <= 0)
        return;

    std::vector<CFStringRef> specialWordList(specialWordCount);
    CFSetGetValues(requestedNibControls, (const void **)specialWordList.data());

    for(CFIndex i = 0; i < specialWordCount; i++)
    {
        CFStringRef specialWord = specialWordList[i];
        bool isEnvironVariable = false;
        SpecialWordID specialWordID = GetSpecialWordID(specialWord);
        if(specialWordID == NO_SPECIAL_WORD)
        {
            specialWordID = GetSpecialEnvironWordID(specialWord);
            isEnvironVariable = true;
        }

        if(specialWordID != ACTIONUI_TABLE_ALL_ROWS)
            continue;

        // Parse "OMC_ACTIONUI_TABLE_N_COLUMN_M_ALL_ROWS": controlID="N", columnIndexStr="M"
        CFObj<CFStringRef> columnIndexStr(CFSTR("0"), kCFObjRetain);
        CFObj<CFStringRef> controlID( CreateActionUITableIDAndColumnFromString(specialWord, columnIndexStr, true, isEnvironVariable), kCFObjDontRetain );
        if(controlID == nullptr)
            continue;

        // Every row of the table, one per line: the whole row (column 0) or one column (1..N)
        CFIndex columnIndex = ::CFStringGetIntValue(columnIndexStr);
        CFObj<CFStringRef> allRowsCFStr( OMCActionUICopyAllRowsValue(GetDialogUUID(), controlID, columnIndex) );
        if(allRowsCFStr == nullptr)
            allRowsCFStr.Adopt(CFSTR(""), kCFObjRetain);
        CFObj<CFStringRef> allRowsControlID( CreateControlIDByAddingModifiers(controlID, kControlModifier_AllRows) );

        StoreControlValue(allRowsControlID, allRowsCFStr, columnIndexStr);
    }
}

CFStringRef
OMCActionUIDialog::CreateControlValue(SInt32 inSpecialWordID, CFStringRef inControlString, UInt16 escSpecialCharsMode, bool isEnvStyle) noexcept
{
	if((mControlValues == nullptr) || (CFDictionaryGetCount(mControlValues) == 0))
		return nullptr;

	CFObj<CFStringRef> controlID;
	CFObj<CFStringRef> partIDStr(CFSTR("0"), kCFObjRetain);

	if(inSpecialWordID == ACTIONUI_VIEW_VALUE)
	{
		controlID.Adopt( CreateActionUIViewIDFromString(inControlString, isEnvStyle), kCFObjDontRetain );
	}
	else if( (inSpecialWordID == ACTIONUI_TABLE_VALUE) || (inSpecialWordID == ACTIONUI_TABLE_ALL_ROWS) )
	{
		controlID.Adopt( CreateActionUITableIDAndColumnFromString(inControlString, partIDStr, inSpecialWordID == ACTIONUI_TABLE_ALL_ROWS, isEnvStyle), kCFObjDontRetain );

		if(inSpecialWordID == ACTIONUI_TABLE_ALL_ROWS)
		{
			CFObj<CFStringRef> newControlID( CreateControlIDByAddingModifiers(controlID, kControlModifier_AllRows) );
			controlID.Swap(newControlID);
		}
	}
	else
	{
		return nullptr;
	}

	if(controlID == nullptr)
		return nullptr;

	const void *theItem = ::CFDictionaryGetValue(mControlValues, (CFStringRef)controlID);
	CFDictionaryRef columnIds = ACFType<CFDictionaryRef>::DynamicCast(theItem);
	if(columnIds == nullptr)
		return nullptr;

	theItem = ::CFDictionaryGetValue(columnIds, (const void *)(CFStringRef)partIDStr);
	if(theItem == nullptr)
		return nullptr;

	CFObj<CFTypeRef> oneValue((CFTypeRef)theItem, kCFObjRetain);
	CFDictionaryRef customProperties = nullptr;
	if(mControlCustomProperties != nullptr)
		customProperties = ACFType<CFDictionaryRef>::DynamicCast(CFDictionaryGetValue(mControlCustomProperties, (CFStringRef)controlID));

	return CreateControlValueString(oneValue, customProperties, escSpecialCharsMode, isEnvStyle);
}

void
OMCActionUIDialog::SetValuesNotExported(CFArrayRef inViewIDs) noexcept
{
	mViewIDsNotExported.Adopt( CFSetCreateMutable(kCFAllocatorDefault, 0, &kCFTypeSetCallBacks) );
	if((mViewIDsNotExported == nullptr) || (inViewIDs == nullptr))
		return;

	CFIndex count = CFArrayGetCount(inViewIDs);
	for(CFIndex i = 0; i < count; i++)
	{
		CFTypeRef oneID = CFArrayGetValueAtIndex(inViewIDs, i);
		SInt64 number = 0;
		CFNumberRef numberRef = ACFType<CFNumberRef>::DynamicCast(oneID);
		CFStringRef stringRef = ACFType<CFStringRef>::DynamicCast(oneID);
		if(numberRef != nullptr)
		{
			// False for a fraction such as 2.5, which is not an id: do not take it as 2
			if( !CFNumberGetValue(numberRef, kCFNumberSInt64Type, &number) )
				continue;
		}
		else if(stringRef != nullptr)
			number = CFStringGetIntValue(stringRef);

		if(number <= 0)
			continue; // not the id of a view

		CFObj<CFStringRef> viewID( CFStringCreateWithFormat(kCFAllocatorDefault, nullptr, CFSTR("%lld"), (long long)number) );
		CFSetAddValue(mViewIDsNotExported, (CFStringRef)viewID);
	}
}

void
OMCActionUIDialog::AddEnvironmentVariablesForAllControls(CFMutableDictionaryRef ioEnvironList) noexcept
{
	if(mControlValues == nullptr)
		return;

	CFIndex controlCount = CFDictionaryGetCount(mControlValues);
	if(controlCount == 0)
		return;

	std::vector<CFTypeRef> keyList(controlCount);
	std::vector<CFTypeRef> valueList(controlCount);

	CFDictionaryGetKeysAndValues(mControlValues, (const void **)keyList.data(), (const void **)valueList.data());
	for(CFIndex i = 0; i < controlCount; i++)
	{
		CFStringRef controlID = ACFType<CFStringRef>::DynamicCast(keyList[i]);
		CFDictionaryRef partsDict = ACFType<CFDictionaryRef>::DynamicCast(valueList[i]);
		if((controlID == nullptr) || (partsDict == nullptr))
			continue;

		if((mViewIDsNotExported != nullptr) && CFSetContainsValue(mViewIDsNotExported, controlID))
			continue;

		CFIndex partsCount = CFDictionaryGetCount(partsDict);
		if(partsCount == 1)
		{
			// Single-value control: export as OMC_ACTIONUI_VIEW_N_VALUE
			CFTypeRef controlValue = CFDictionaryGetValue(partsDict, (void *)CFSTR("0"));
			if(controlValue != nullptr)
			{
				CFObj<CFStringRef> controlValueString = CreateControlValueString(controlValue, nullptr, kEscapeNone, true);
				if(controlValueString != nullptr)
				{
					CFObj<CFStringRef> controlEnvName(CFStringCreateWithFormat(kCFAllocatorDefault, nullptr, CFSTR("OMC_ACTIONUI_VIEW_%@_VALUE"), controlID));
					CFDictionarySetValue(ioEnvironList, controlEnvName, controlValueString);
				}
			}
		}
		else if(partsCount > 1)
		{
			// Multi-column table control: export each column as OMC_ACTIONUI_TABLE_N_COLUMN_M_VALUE
			std::vector<CFTypeRef> partIDs(partsCount);
			std::vector<CFTypeRef> partValues(partsCount);
			CFDictionaryGetKeysAndValues(partsDict, (const void **)partIDs.data(), (const void **)partValues.data());

			for(CFIndex k = 0; k < partsCount; k++)
			{
				CFTypeRef partID = partIDs[k];
				CFTypeRef partValue = partValues[k];
				if(partValue != nullptr)
				{
					CFObj<CFStringRef> partValueString = CreateControlValueString(partValue, nullptr, kEscapeNone, true);
					if(partValueString != nullptr)
					{
						CFObj<CFStringRef> controlAndPartEnvName(CFStringCreateWithFormat(kCFAllocatorDefault, nullptr, CFSTR("OMC_ACTIONUI_TABLE_%@_COLUMN_%@_VALUE"), controlID, (CFStringRef)partID));
						CFDictionarySetValue(ioEnvironList, controlAndPartEnvName, partValueString);
					}
				}
			}
		}
	}
}

#endif // CURRENT_OMC_VERSION >= 50000
