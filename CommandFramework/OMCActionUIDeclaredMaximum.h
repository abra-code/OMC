//
//  OMCActionUIDeclaredMaximum.h
//  Abracode
//
//  Which sides of a window have a maximum its ActionUI JSON declares, in the root view's frame. The
//  window hosts (Platform/OMCWindowHost.h) hold the window to a declared maximum only. The maximum
//  ActionUI measures is finite for any content of a natural size too, but that changes with the
//  content (a LoadableView loaded after the window opened, an inserted element), and holding the
//  first measurement would lock such a window too small. Portable (CF).
//

#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <vector>

struct OMCDeclaredMaximum
{
	bool	width {false};
	bool	height {false};
};

// Reads the JSON file at inDocumentURL. inPlatforms: the platform suffixes that apply ("key:<suffix>"),
// the most specific first; the plain key comes last, as in ActionUI's PlatformFilter. A side has a
// maximum when the frame gives a number for it (maxWidth or width, maxHeight or height). Neither has
// one when the file cannot be read, or when ActionUI ignores the frame: an exact size mixed with a
// minimum, ideal or maximum, or a size that is neither a number nor "infinity".
OMCDeclaredMaximum OMCGetActionUIDeclaredMaximum(CFURLRef inDocumentURL, const std::vector<CFStringRef> &inPlatforms) noexcept;
