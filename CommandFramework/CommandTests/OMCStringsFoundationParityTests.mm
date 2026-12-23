//
//  OMCStringsFoundationParityTests.mm
//  CommandTests
//
//  OMCStrings.cpp reimplements, in plain CF and POSIX so it builds on Linux, four functions that
//  used to call NSString: tilde expansion, path extension, lowercasing and percent escaping.
//  Common/ACFPath.cpp holds the path rules, and also stringByDeletingPathExtension, which
//  ACFPropertyList uses to find an applet's command file.
//  Scripts see their results (paths, the escaping modes of special words), so they must keep
//  returning exactly what Foundation returns on macOS. Foundation is the oracle here: every test
//  compares the C++ function with the NSString call it replaced, over exhaustive inputs.
//
//  The functions are not exported from Command.framework, so the sources compile directly into
//  this test bundle, as OMCEngineTempDir.h does for its tests.
//
#import <XCTest/XCTest.h>
#import <Foundation/Foundation.h>
#include <string>
#include <vector>

#include "../OMCStrings.cpp"
#include "ACFType.cpp"
#include "ACFPath.h"//compiled by OMCTestsACFPath.cpp

@interface OMCStringsFoundationParityTests : XCTestCase
@end

@implementation OMCStringsFoundationParityTests
{
    long _checks;
    long _mismatches;
    NSMutableArray<NSString *> *_firstMismatches;
}

- (void)setUp
{
    [super setUp];
    _checks = 0;
    _mismatches = 0;
    _firstMismatches = [NSMutableArray array];
}

static NSString *DescribeString(CFStringRef s)
{
    if(s == NULL)
        return @"(NULL)";
    NSString *ns = (__bridge NSString *)s;
    NSMutableString *out = [NSMutableString stringWithString:@"["];
    for(NSUInteger i = 0; i < ns.length; i++)
    {
        unichar c = [ns characterAtIndex:i];
        if((c >= 0x20) && (c < 0x7F))
            [out appendFormat:@"%C", c];
        else
            [out appendFormat:@"\\u%04X", c];
    }
    [out appendString:@"]"];
    return out;
}

// Takes ownership of both results.
- (void)compare:(NSString *)what input:(CFStringRef)input foundation:(CFStringRef)expected ported:(CFStringRef)actual
{
    CFObj<CFStringRef> expectedOwner(expected);
    CFObj<CFStringRef> actualOwner(actual);
    _checks++;
    bool same = ((expected == NULL) && (actual == NULL)) ||
                ((expected != NULL) && (actual != NULL) && (CFStringCompare(expected, actual, 0) == kCFCompareEqualTo));
    if(!same)
    {
        _mismatches++;
        if(_firstMismatches.count < 20)
            [_firstMismatches addObject:[NSString stringWithFormat:@"%@ %@: Foundation %@, OMCStrings %@",
                                         what, DescribeString(input), DescribeString(expected), DescribeString(actual)]];
    }
}

- (void)checkPaths:(CFStringRef)s
{
    NSString *ns = (__bridge NSString *)s;
    [self compare:@"tilde" input:s foundation:(CFStringRef)CFBridgingRetain(ns.stringByExpandingTildeInPath)
           ported:CreatePathByExpandingTilde(s)];
    [self compare:@"extension" input:s foundation:(CFStringRef)CFBridgingRetain(ns.pathExtension)
           ported:CopyFilenameExtension(s)];
    // ACFPropertyList's CopyCommandFileURLInBundle relies on this one
    [self compare:@"deleting extension" input:s foundation:(CFStringRef)CFBridgingRetain(ns.stringByDeletingPathExtension)
           ported:ACFPathCreateDeletingExtension(s)];
}

- (void)checkCaseAndEscapes:(CFStringRef)s
{
    NSString *ns = (__bridge NSString *)s;
    [self compare:@"lowercase" input:s foundation:(CFStringRef)CFBridgingRetain(ns.lowercaseString)
           ported:CreateLowercaseString(s)];
    NSString *query = [ns stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    [self compare:@"percent" input:s foundation:(CFStringRef)CFBridgingRetain(query)
           ported:CreateStringByAddingPercentEscapes(s, false)];
    NSString *all = [ns stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]];
    [self compare:@"percentAll" input:s foundation:(CFStringRef)CFBridgingRetain(all)
           ported:CreateStringByAddingPercentEscapes(s, true)];
}

- (void)assertNoMismatches
{
    XCTAssertGreaterThan(_checks, 0);
    XCTAssertEqual(_mismatches, 0L, @"%ld of %ld results differ from Foundation; first ones:\n%@",
                   _mismatches, _checks, [_firstMismatches componentsJoinedByString:@"\n"]);
}

static std::vector<UniChar> Characters(NSString *s)
{
    std::vector<UniChar> v(s.length);
    if(s.length > 0)
        [s getCharacters:v.data() range:NSMakeRange(0, s.length)];
    return v;
}

static CFStringRef CreateFromCharacters(const std::vector<UniChar> &chars)
{
    return CFStringCreateWithCharacters(kCFAllocatorDefault, chars.data(), (CFIndex)chars.size());
}

// Every string of up to inMaxLength characters from inAlphabet, after inPrefix.
- (void)checkPathsWithPrefix:(const std::vector<UniChar> &)inPrefix alphabet:(const std::vector<UniChar> &)inAlphabet
                   maxLength:(size_t)inMaxLength current:(std::vector<UniChar> &)ioCurrent
{
    std::vector<UniChar> whole = inPrefix;
    whole.insert(whole.end(), ioCurrent.begin(), ioCurrent.end());
    CFObj<CFStringRef> s( CreateFromCharacters(whole) );
    [self checkPaths:s];
    if(ioCurrent.size() == inMaxLength)
        return;
    for(UniChar c : inAlphabet)
    {
        ioCurrent.push_back(c);
        [self checkPathsWithPrefix:inPrefix alphabet:inAlphabet maxLength:inMaxLength current:ioCurrent];
        ioCurrent.pop_back();
    }
}

// Every Unicode scalar, alone and between two ASCII letters.
- (void)testCaseAndEscapesMatchFoundationForEveryScalar
{
    for(UTF32Char c = 0; c < 0x110000; c++)
    {
        if((c >= 0xD800) && (c <= 0xDFFF))
            continue;
        UniChar pair[2];
        CFIndex count = CFStringGetSurrogatePairForLongCharacter(c, pair) ? 2 : 1;
        if(count == 1)
            pair[0] = (UniChar)c;
        std::vector<UniChar> chars = {'A'};
        chars.insert(chars.end(), pair, pair + count);
        chars.push_back('b');
        CFObj<CFStringRef> mixed( CreateFromCharacters(chars) );
        [self checkCaseAndEscapes:mixed];
        CFObj<CFStringRef> alone( CFStringCreateWithCharacters(kCFAllocatorDefault, pair, count) );
        [self checkCaseAndEscapes:alone];
    }
    [self assertNoMismatches];
}

// Context-dependent case mapping, lone surrogates (percent escaping gives NULL), empty and NULL input.
- (void)testSpecialStringsMatchFoundation
{
    NSArray<NSString *> *specials = @[ @"", @"\u03A3", @"\u039F\u03A3", @"\u039F\u03A3 \u039F", @"\u0130", @"I\u0307",
                                       @"\u1E9E", @"\u00DF", @"\uFB03", @"I\u0130\u0131", @"\U0001F600x", @"e\u0301t\u00E9",
                                       @"a=b&c=d e#f%g", @"https://example.com/a b?q=1&r=[2]",
                                       @"Za\u017C\u00F3\u0142\u0107 g\u0119\u015Bl\u0105 ja\u017A\u0144" ];
    for(NSString *s in specials)
    {
        [self checkPaths:(__bridge CFStringRef)s];
        [self checkCaseAndEscapes:(__bridge CFStringRef)s];
    }

    const UniChar loneHigh[] = {'a', 0xD800, 'b'};
    const UniChar loneLow[] = {'a', 0xDC00};
    const UniChar reversedPair[] = {0xDC00, 0xD800};
    // a user name with no UTF-8 form means the current user; one cut to "" by a NUL is unknown
    const UniChar loneInUserName[] = {'~', 'r', 'o', 'o', 't', 0xD800, '/', 'b'};
    const UniChar nulUserName[] = {'~', 0, '/', 'a'};
    const UniChar *broken[] = {loneHigh, loneLow, reversedPair, loneInUserName, nulUserName};
    const CFIndex brokenLengths[] = {3, 2, 2, 8, 4};
    for(size_t i = 0; i < 5; i++)
    {
        CFObj<CFStringRef> s( CFStringCreateWithCharacters(kCFAllocatorDefault, broken[i], brokenLengths[i]) );
        [self checkPaths:s];
        [self checkCaseAndEscapes:s];
    }

    XCTAssertTrue(CreatePathByExpandingTilde(NULL) == NULL);
    XCTAssertTrue(CopyFilenameExtension(NULL) == NULL);
    XCTAssertTrue(CreateLowercaseString(NULL) == NULL);
    XCTAssertTrue(ACFPathCreateDeletingExtension(NULL) == NULL);
    XCTAssertTrue(CreateStringByAddingPercentEscapes(NULL, false) == NULL);
    [self assertNoMismatches];
}

// Every short string over the characters the path rules depend on, alone and after "~", "~user"
// (known and unknown) and slash prefixes.
- (void)testPathsMatchFoundationForAllShortStrings
{
    std::vector<UniChar> current;
    [self checkPathsWithPrefix:{} alphabet:Characters(@"a./ ~\t\u00E9:") maxLength:5 current:current];

    NSString *me = NSUserName();
    NSArray<NSString *> *prefixes = @[ @"~", @"~/", @"~root", @"~root/", @"~nosuchuser_omc", @"~nosuchuser_omc/", @"/", @"//",
                                       [@"~" stringByAppendingString:me] ];
    for(NSString *prefix in prefixes)
        [self checkPathsWithPrefix:Characters(prefix) alphabet:Characters(@"a./ ") maxLength:4 current:current];

    NSArray<NSString *> *real = @[ @"/Users/me/Documents/Report final.pdf", @"~/Library/Application Support/OnMyCommand/x.omc",
                                   @"/tmp/x.tar.gz/", @"\u65E5\u672C\u8A9E.txt", @"..", @"...x", @"....x", @"a...b",
                                   @"x.\u061C", @"x.a\u200Eb", @"x.\u200F", @"x.a\u202A", @"x.\u202E", @"x.\u2066", @"x.\u2069",
                                   @"x.\u2065", @"x.\u206A", @"x.\u2029", @"x\u202E.a" ];
    for(NSString *s in real)
        [self checkPaths:(__bridge CFStringRef)s];
    [self assertNoMismatches];
}

// Not a Foundation parity check either. The default escaping mode puts a value into shell text
// without quotes, so the shell must take it as one word holding exactly the value. A value that
// began with "#" was a comment: the rest of the line was dropped and, after a line break in the
// value, the next line ran as a command ("#", line break, "/tmp/payload"). "~root" became root's
// home folder. zsh, usually the shell in Terminal, also takes "=ls" as the path of ls and, on a
// typed line that begins with "^", repeats the previous command with a change ("^old^;id^" ran "id").
// Each value goes through a real /bin/sh and /bin/zsh here; zsh has no typed history when run this
// way, but with extended patterns on, an unescaped "^" is a file pattern, which shows the same gap.
- (void)testBackslashEscapedTextIsOneShellWord
{
    NSArray<NSString *> *values = @[
        @"#", @"#comment", @"# two words", @"a #b", @"a#b",
        @"#\n/usr/bin/id", @"first\n#second\n/usr/bin/id\n", @"line one\nline two", @"cr\rhere",
        @"~", @"~root", @"~/Documents", @"a~b", @"a ~",
        @"=", @"=ls", @"==", @"a=b", @"^", @"^b", @"a^b", @"x\n^old^;/usr/bin/id^",
        @"$(/usr/bin/id)", @"`/usr/bin/id`", @"${HOME}", @"$HOME", @"a;/usr/bin/id", @"a&/usr/bin/id", @"a|/usr/bin/id",
        @"a>b<c", @"it's \"quoted\"", @"*?[x]{a,b}", @"!$&'()", @"tab\there", @"back\\slash", @"trailing\\",
        @"-n", @"--", @"%s%d", @"plain", @"two  spaces", @" leading and trailing ",
    ];
    NSArray<NSArray<NSString *> *> *shells = @[ @[ @"/bin/sh", @"-c" ], @[ @"/bin/zsh", @"-f", @"-o", @"extendedglob", @"-c" ] ];
    for(NSString *value in values)
    {
        CFObj<CFStringRef> escaped( CreateEscapedStringCopy((__bridge CFStringRef)value, kEscapeWithBackslash) );
        XCTAssertTrue(escaped != NULL, @"%@", value);
        if(escaped == NULL)
            continue;

        // One "[word]" per word the shell makes of the escaped text
        NSString *script = [NSString stringWithFormat:@"/usr/bin/printf '[%%s]' %@", (__bridge NSString *)(CFStringRef)escaped];
        for(NSArray<NSString *> *shell in shells)
        {
            NSTask *task = [[NSTask alloc] init];
            task.executableURL = [NSURL fileURLWithPath:shell[0]];
            task.arguments = [[shell subarrayWithRange:NSMakeRange(1, shell.count - 1)] arrayByAddingObject:script];
            NSPipe *output = [NSPipe pipe];
            task.standardOutput = output;
            task.standardError = [NSPipe pipe];
            NSError *error = nil;
            XCTAssertTrue([task launchAndReturnError:&error], @"%@: %@", value, error);
            NSData *data = [output.fileHandleForReading readDataToEndOfFile];
            [task waitUntilExit];
            NSString *printed = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];

            // A backslash before a line feed joins the two lines, so the value loses its line feeds;
            // nothing after one may run
            NSString *expectedValue = [value stringByReplacingOccurrencesOfString:@"\n" withString:@""];
            NSString *expected = [NSString stringWithFormat:@"[%@]", expectedValue];
            XCTAssertEqualObjects(printed, expected, @"%@ value: %@ escaped: %@", shell[0], value, (__bridge NSString *)(CFStringRef)escaped);
            XCTAssertEqual(task.terminationStatus, 0, @"%@ %@", shell[0], value);
        }
    }

    // Files chosen in a dialog are escaped once: escaped twice, the shell got "/tmp/a\#b"
    NSArray<NSURL *> *chosen = @[ [NSURL fileURLWithPath:@"/tmp/a#b" isDirectory:NO], [NSURL fileURLWithPath:@"/tmp/c d" isDirectory:NO] ];
    CFObj<CFStringRef> paths( CreateStringFromCFURLArray((__bridge CFArrayRef)chosen, CreatePathFromCFURL, CFSTR(" "), NULL, NULL, kEscapeWithBackslash) );
    XCTAssertEqualObjects((__bridge NSString *)(CFStringRef)paths, @"/tmp/a\\#b /tmp/c\\ d");
}

// Not a Foundation parity check, but OMCStrings.cpp compiles into this bundle. Text for Terminal
// and iTerm is typed into a shell, where control characters are editing keys: a file name
// "a<Ctrl-U>id<Ctrl-O>" erased the command and ran "id".
- (void)testTerminalTextLosesEditingKeysOnly
{
    XCTAssertTrue(CreateCopyWithoutTerminalControlCharacters(NULL) == NULL);

    // Each code unit from 0 to 0xFFFF alone: removed if it is an editing key, a space if it is a
    // tab, kept as it is otherwise
    for(UInt32 code = 0; code <= 0xFFFF; code++)
    {
        UniChar oneChar = (UniChar)code;
        CFObj<CFStringRef> str( ::CFStringCreateWithCharacters(kCFAllocatorDefault, &oneChar, 1) );
        CFObj<CFStringRef> result( CreateCopyWithoutTerminalControlCharacters(str) );
        bool isEditingKey = ((code < 0x20) && (code != '\t') && (code != '\n') && (code != '\r')) || ((code >= 0x7F) && (code <= 0x9F));
        CFIndex expectedLength = isEditingKey ? 0 : 1;
        UniChar expectedChar = (code == '\t') ? ' ' : oneChar;
        bool ok = (::CFStringGetLength(result) == expectedLength)
                  && ((expectedLength == 0) || (::CFStringGetCharacterAtIndex(result, 0) == expectedChar));
        if(!ok)
        {
            XCTFail(@"U+%04X: got length %ld, expected %ld", (unsigned)code, (long)::CFStringGetLength(result), (long)expectedLength);
            break;
        }
    }

    // The two names that ran commands in Terminal (runtime test, 2026-11-26), as the default
    // escaping hands them over, and ordinary text, which must come through unchanged
    // Built from code points with %C, so the source holds no control or non-ASCII characters
    NSString *japanese = [NSString stringWithFormat:@"%C%C%C", (unichar)0x65E5, (unichar)0x672C, (unichar)0x8A9E];
    NSString *plainText = [NSString stringWithFormat:@"/Users/me/Report\\ final.pdf %@ %Cnbsp %Cte", japanese, (unichar)0x00A0, (unichar)0x00E9];
    NSDictionary<NSString *, NSString *> *cases = @{
        [NSString stringWithFormat:@"cd /tmp/a%Cid%C", (unichar)0x15, (unichar)0x0F] : @"cd /tmp/aid",
        [NSString stringWithFormat:@"/bin/echo a%Cecho\\ %C%C%CMARKER%C", (unichar)0x15, (unichar)0x02, (unichar)0x08, (unichar)0x05, (unichar)0x0F] : @"/bin/echo aecho\\ MARKER",
        [NSString stringWithFormat:@"x%C[2Ky%C%Cz", (unichar)0x1B, (unichar)0x7F, (unichar)0x85] : @"x[2Kyz",
        @"echo one\ttwo\nthree\r" : @"echo one two\nthree\r",
        @"a\\\t\\;id" : @"a\\ \\;id", // a tab escaped by the default mode: completion could swallow the next backslash
        plainText : plainText,
        @"" : @"",
    };
    for(NSString *input in cases)
    {
        CFObj<CFStringRef> result( CreateCopyWithoutTerminalControlCharacters((__bridge CFStringRef)input) );
        XCTAssertEqualObjects((__bridge NSString *)(CFStringRef)result, cases[input], @"input %@", input);
    }
}

@end
