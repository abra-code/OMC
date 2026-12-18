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

Usage:
    elf-runpath.py print <file>                  the path, or nothing when there is none
    elf-runpath.py check <path> <file>...        each file's path must be exactly <path>, in one
                                                 DT_RUNPATH entry; prints each that is not, and why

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

    def path_entries(self):
        """(tag, path) for each DT_RUNPATH and DT_RPATH entry, in file order."""
        return [(tag, self.string(value)) for (tag, value) in self.dynamic if tag in (DT_RUNPATH, DT_RPATH)]


def read_elf(path):
    with open(path, "rb") as source:
        return Elf(source.read())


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
    if len(arguments) >= 3 and arguments[0] == "check":
        expected = arguments[1]
        failed = 0
        for path in arguments[2:]:
            try:
                problem = problem_with(path, expected)
            except Refused as refusal:
                problem = "cannot read it: %s" % refusal
            except (OSError, struct.error, ValueError, IndexError) as error:
                problem = "cannot read it: %s" % error
            if problem is not None:
                print("elf-runpath: %s: %s" % (path, problem), file=sys.stderr)
                failed += 1
        if failed:
            print("elf-runpath: %s" % WHY, file=sys.stderr)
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
