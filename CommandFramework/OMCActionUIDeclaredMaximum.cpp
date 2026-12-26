//
//  OMCActionUIDeclaredMaximum.cpp
//  Abracode
//
//  See OMCActionUIDeclaredMaximum.h.
//

#include "OMCActionUIDeclaredMaximum.h"
#include "ACFPropertyList.h"
#include "CFObj.h"

// The value of inKey in inObject for the platforms given, or NULL (also when inObject is no dictionary)
static CFTypeRef
PlatformValue(CFTypeRef inObject, CFStringRef inKey, const std::vector<CFStringRef> &inPlatforms) noexcept
{
	if( (inObject == nullptr) || (::CFGetTypeID(inObject) != ::CFDictionaryGetTypeID()) )
		return nullptr;
	CFDictionaryRef object = (CFDictionaryRef)inObject;
	for(CFStringRef platform : inPlatforms)
	{
		CFObj<CFStringRef> key( ::CFStringCreateWithFormat(kCFAllocatorDefault, nullptr, CFSTR("%@:%@"), inKey, platform) );
		CFTypeRef value = (key != nullptr) ? ::CFDictionaryGetValue(object, key.Get()) : nullptr;
		if(value != nullptr)
			return value;
	}
	return ::CFDictionaryGetValue(object, inKey);
}

static bool
IsNumber(CFTypeRef inValue) noexcept
{
	return (inValue != nullptr) && (::CFGetTypeID(inValue) == ::CFNumberGetTypeID()); // a CFBoolean is not one
}

static bool
IsInfinity(CFTypeRef inValue) noexcept
{
	if( (inValue == nullptr) || (::CFGetTypeID(inValue) != ::CFStringGetTypeID()) )
		return false;
	CFStringRef text = (CFStringRef)inValue;
	return (::CFStringCompare(text, CFSTR("infinity"), kCFCompareCaseInsensitive) == kCFCompareEqualTo) ||
			(::CFStringCompare(text, CFSTR("inf"), kCFCompareCaseInsensitive) == kCFCompareEqualTo);
}

// Whether ActionUI applies the frame (its ModifierParsing.frame)
static bool
IsValidFrame(CFTypeRef inFrame, const std::vector<CFStringRef> &inPlatforms) noexcept
{
	const CFStringRef exactKeys[] = { CFSTR("width"), CFSTR("height") };
	const CFStringRef flexibleKeys[] = { CFSTR("minWidth"), CFSTR("idealWidth"), CFSTR("maxWidth"),
										CFSTR("minHeight"), CFSTR("idealHeight"), CFSTR("maxHeight") };
	bool hasExactSize = false;
	bool hasFlexibleSize = false;
	for(CFStringRef key : exactKeys)
	{
		CFTypeRef value = PlatformValue(inFrame, key, inPlatforms);
		if(value == nullptr)
			continue;
		if(!IsNumber(value) && !IsInfinity(value))
			return false;
		hasExactSize = true;
	}
	for(CFStringRef key : flexibleKeys)
	{
		CFTypeRef value = PlatformValue(inFrame, key, inPlatforms);
		if(value == nullptr)
			continue;
		if(!IsNumber(value) && !IsInfinity(value))
			return false;
		hasFlexibleSize = true;
	}
	return !(hasExactSize && hasFlexibleSize);
}

OMCDeclaredMaximum
OMCGetActionUIDeclaredMaximum(CFURLRef inDocumentURL, const std::vector<CFStringRef> &inPlatforms) noexcept
{
	OMCDeclaredMaximum outMaximum;
	if(inDocumentURL == nullptr)
		return outMaximum;
	CFObj<CFPropertyListRef> root( CreatePropertyList(inDocumentURL, kCFPropertyListImmutable) );
	CFTypeRef properties = PlatformValue(root.Get(), CFSTR("properties"), inPlatforms);
	CFTypeRef frame = PlatformValue(properties, CFSTR("frame"), inPlatforms);
	if(!IsValidFrame(frame, inPlatforms))
		return outMaximum;
	outMaximum.width = IsNumber(PlatformValue(frame, CFSTR("maxWidth"), inPlatforms)) ||
						IsNumber(PlatformValue(frame, CFSTR("width"), inPlatforms));
	outMaximum.height = IsNumber(PlatformValue(frame, CFSTR("maxHeight"), inPlatforms)) ||
						IsNumber(PlatformValue(frame, CFSTR("height"), inPlatforms));
	return outMaximum;
}
