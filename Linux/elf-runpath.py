#!/usr/bin/env python3
"""Shows or checks the library search path (DT_RUNPATH, or an old DT_RPATH) of a 64-bit
little-endian ELF file (Linux on aarch64 or x86_64). It never changes the file.

build-linux.sh links every engine program and ActionUI helper with the path its bundle needs: the
folder of the programs' Swift runtime version (/usr/lib/command-engine/swift-<runtime version>, the
command-engine-swift-<runtime version> package; see Linux/Packaging/swift-runtime-versions), and in a
debug build the toolchain's folder after it. Linux/make-applet-bundle.sh, make-appletbuilder.sh,
make-tests-archive.sh and check-release-install.sh check that a program carries that path and nothing
else: a folder searched before the package's, such as another Swift installation's
/usr/lib/swift/linux, can hold different versions of the same libraries, and the program then fails
to start, or crashes, with nothing to tell the user why.

A release program must also carry no debug information: build-linux.sh moves it into separate files
(Linux/split-debug-info.sh), kept privately for reading crash reports, so --no-debug-info refuses a
file that still has a .debug_* section.

Usage:
    elf-runpath.py print <file>                  the path, or nothing when there is none
    elf-runpath.py check [--no-debug-info] <path> <file>...
                                                 each file's path must be exactly <path>, in one
                                                 DT_RUNPATH entry (and with --no-debug-info, the
                                                 file must have no .debug_* section); prints each
                                                 file that does not, and why

Exit status: 0 done (check: every file has the path), 1 a file does not or cannot be read,
64 bad arguments.
"""

import struct
import sys

PT_LOAD = 1
PT_DYNAMIC = 2
DT_NULL = 0
DT_STRTAB = 5
DT_STRSZ = 10
DT_RPATH = 15
DT_RUNPATH = 29

WHY = ("A program we ship must look for the Swift runtime only where its bundle says: a folder "
       "searched before the runtime package's, such as another Swift installation's /usr/lib/swift/linux, "
       "can hold different versions of the same libraries. Build the programs with build-linux.sh, which "
       "links each with this path.")
WHY_DEBUG = ("A release program ships without its debug information, which build-linux.sh moves into "
             "separate files (Linux/split-debug-info.sh): build the release with build-linux.sh.")


class Refused(Exception):
    pass


class Elf:
    def __init__(self, data):
        if len(data) < 64 or data[:4] != b"\x7fELF":
            raise Refused("not an ELF file")
        if data[4] != 2 or data[5] != 1:
            raise Refused("not a 64-bit little-endian ELF file")
        self.data = data
        self.phoff = struct.unpack_from("<Q", data, 0x20)[0]
        (self.phentsize, self.phnum) = struct.unpack_from("<HH", data, 0x36)
        if self.phentsize != 56:
            raise Refused("unexpected program header size")
        self.segments = []
        for index in range(self.phnum):
            fields = struct.unpack_from("<IIQQQQQQ", data, self.phoff + index * self.phentsize)
            self.segments.append(fields)  # type, flags, offset, vaddr, paddr, filesz, memsz, align
        self.dynamic = self.read_dynamic()
        strtab = self.single(DT_STRTAB)
        if strtab is None:
            raise Refused("no dynamic string table")
        self.strtab = self.file_offset(strtab)
        self.strsz = self.single(DT_STRSZ) or 0

    def read_dynamic(self):
        for (kind, _, offset, _, _, filesz, _, _) in self.segments:
            if kind == PT_DYNAMIC:
                entries = []
                for position in range(offset, offset + filesz, 16):
                    (tag, value) = struct.unpack_from("<qQ", self.data, position)
                    if tag == DT_NULL:
                        break
                    entries.append((tag, value))
                return entries
        raise Refused("no dynamic section (a static program)")

    def single(self, tag):
        for (entry_tag, value) in self.dynamic:
            if entry_tag == tag:
                return value
        return None

    def file_offset(self, address):
        for (kind, _, offset, vaddr, _, filesz, _, _) in self.segments:
            if kind == PT_LOAD and vaddr <= address < vaddr + filesz:
                return offset + (address - vaddr)
        raise Refused("the dynamic string table is in no loaded segment")

    def string(self, offset):
        if offset >= self.strsz:
            raise Refused("a name outside the dynamic string table")
        start = self.strtab + offset
        end = self.data.index(b"\0", start, self.strtab + self.strsz)
        return self.data[start:end].decode("utf-8", "replace")

    def section_names(self):
        """The names of the file's sections (none when it has no section headers)."""
        shoff = struct.unpack_from("<Q", self.data, 0x28)[0]
        (shentsize, shnum, shstrndx) = struct.unpack_from("<HHH", self.data, 0x3A)
        if not shoff:
            return []
        if shentsize != 64:
            raise Refused("unexpected section header size")
        if shnum == 0:
            # Extended numbering: the count is in the first section header's size
            shnum = struct.unpack_from("<Q", self.data, shoff + 0x20)[0]
        headers = [struct.unpack_from("<IIQQQQIIQQ", self.data, shoff + index * shentsize) for index in range(shnum)]
        if shstrndx >= len(headers):
            raise Refused("no section name table")
        names_offset = headers[shstrndx][4]
        names_size = headers[shstrndx][5]
        names = []
        for header in headers:
            start = names_offset + header[0]
            end = self.data.index(b"\0", start, names_offset + names_size)
            names.append(self.data[start:end].decode("utf-8", "replace"))
        return names

    def path_entries(self):
        """(tag, path) for each DT_RUNPATH and DT_RPATH entry, in file order."""
        return [(tag, self.string(value)) for (tag, value) in self.dynamic if tag in (DT_RUNPATH, DT_RPATH)]


def read_elf(path):
    with open(path, "rb") as source:
        return Elf(source.read())


def debug_problem_with(path):
    """Why the file is not free of debug information, or None when it is."""
    debug_sections = [name for name in read_elf(path).section_names() if name.startswith(".debug_")]
    if debug_sections:
        return "it still carries debug information (%s)" % ", ".join(debug_sections)
    return None


def problem_with(path, expected):
    """Why the file's search path is not exactly <expected>, or None when it is."""
    entries = read_elf(path).path_entries()
    if not entries:
        return "it has no library search path; it needs '%s'" % expected
    if any(tag == DT_RPATH for (tag, _) in entries):
        # Without a DT_RUNPATH the loader searches a DT_RPATH before LD_LIBRARY_PATH, so a check could
        # not put another runtime first
        return "it has an old-style DT_RPATH ('%s'), which the loader can search before LD_LIBRARY_PATH; it needs a DT_RUNPATH of '%s' alone" % (
            ":".join(found for (_, found) in entries), expected)
    if len(entries) > 1:
        return "it has %d library search paths ('%s'); it needs one, '%s'" % (
            len(entries), "', '".join(found for (_, found) in entries), expected)
    found = entries[0][1]
    if found != expected:
        return "its library search path is '%s', not '%s'" % (found, expected)
    return None


def main(arguments):
    if len(arguments) == 2 and arguments[0] == "print":
        for (_, found) in read_elf(arguments[1]).path_entries():
            print(found)
        return 0
    if len(arguments) >= 1 and arguments[0] == "check":
        no_debug_info = len(arguments) >= 2 and arguments[1] == "--no-debug-info"
        operands = arguments[2:] if no_debug_info else arguments[1:]
        if len(operands) < 2:
            print(__doc__.split("Usage:")[1].split("Exit status")[0].rstrip(), file=sys.stderr)
            return 64
        expected = operands[0]
        path_failed = 0
        debug_failed = 0
        for path in operands[1:]:
            try:
                problem = problem_with(path, expected)
                debug_problem = debug_problem_with(path) if no_debug_info else None
            except Refused as refusal:
                problem = "cannot read it: %s" % refusal
                debug_problem = None
            except (OSError, struct.error, ValueError, IndexError) as error:
                problem = "cannot read it: %s" % error
                debug_problem = None
            if problem is not None:
                print("elf-runpath: %s: %s" % (path, problem), file=sys.stderr)
                path_failed += 1
            if debug_problem is not None:
                print("elf-runpath: %s: %s" % (path, debug_problem), file=sys.stderr)
                debug_failed += 1
        if path_failed:
            print("elf-runpath: %s" % WHY, file=sys.stderr)
        if debug_failed:
            print("elf-runpath: %s" % WHY_DEBUG, file=sys.stderr)
        if path_failed or debug_failed:
            return 1
        return 0
    print(__doc__.split("Usage:")[1].split("Exit status")[0].rstrip(), file=sys.stderr)
    return 64


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Refused as problem:
        print("elf-runpath: %s: %s" % (sys.argv[2] if len(sys.argv) > 2 else "", problem), file=sys.stderr)
        sys.exit(1)
    except (OSError, struct.error, ValueError, IndexError) as problem:
        print("elf-runpath: %s" % problem, file=sys.stderr)
        sys.exit(1)
