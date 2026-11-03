#!/usr/bin/env python3
"""Reject incomplete ABIs and native libraries incompatible with 16 KB pages.

Reads APK/AAB ZIP and ELF metadata only; never executes artifact contents.
This app distributes ARM64 only. AAB ZIP offsets are not installation offsets,
so ZIP alignment is checked only for uncompressed libraries in APKs.
"""
import argparse
import struct
import zipfile
from pathlib import Path

PAGE = 16384
SYSTEM_LIBRARIES = frozenset({
    "libc.so", "libm.so", "libdl.so", "liblog.so", "libandroid.so", "libz.so",
    "libjnigraphics.so", "libEGL.so", "libGLESv2.so", "libGLESv3.so",
    "libOpenSLES.so", "libaaudio.so", "libvulkan.so",
})


def elf_dependencies(data):
    if len(data) < 64 or data[:6] != b"\x7fELF\x02\x01":
        raise ValueError("expected a little-endian ELF64 library")
    if struct.unpack_from("<H", data, 18)[0] != 183:
        raise ValueError("expected ARM64 ELF machine type")
    phoff = struct.unpack_from("<Q", data, 32)[0]
    entsize, count = struct.unpack_from("<HH", data, 54)
    if entsize < 56 or count == 0 or phoff + entsize * count > len(data):
        raise ValueError("invalid ELF program headers")
    loads, dynamic = [], None
    for index in range(count):
        kind, _, offset, address, _, size, _, alignment = struct.unpack_from(
            "<IIQQQQQQ", data, phoff + index * entsize
        )
        if offset + size > len(data):
            raise ValueError("ELF segment exceeds file size")
        if kind == 1:
            if alignment < PAGE or (address - offset) % PAGE:
                raise ValueError("ELF LOAD segment is not 16 KB aligned")
            loads.append((address, offset, size))
        elif kind == 2:
            dynamic = (offset, size)
    if not loads or dynamic is None:
        raise ValueError("missing ELF LOAD or DYNAMIC segment")
    strings, string_size, needed = None, None, []
    offset, size = dynamic
    for entry in range(offset, offset + size, 16):
        tag, value = struct.unpack_from("<qQ", data, entry)
        if tag == 0:
            break
        if tag == 1:
            needed.append(value)
        elif tag == 5:
            strings = value
        elif tag == 10:
            string_size = value
    if not needed:
        return set()
    if strings is None or string_size is None:
        raise ValueError("missing ELF dynamic string table")
    for address, start, length in loads:
        if address <= strings and strings + string_size <= address + length:
            start += strings - address
            table = data[start:start + string_size]
            result = set()
            for index in needed:
                end = table.find(b"\0", index)
                if index >= len(table) or end < 0:
                    raise ValueError("invalid ELF dependency string")
                result.add(table[index:end].decode("utf-8"))
            return result
    raise ValueError("ELF string table is outside LOAD segments")


def verify(path):
    path = Path(path)
    if path.suffix not in (".apk", ".aab"):
        raise ValueError("expected an .apk or .aab")
    prefix = "base/lib/" if path.suffix == ".aab" else "lib/"
    libraries = {}
    with zipfile.ZipFile(path) as archive, path.open("rb") as raw:
        for entry in archive.infolist():
            if not entry.filename.startswith(prefix) or not entry.filename.endswith(".so"):
                continue
            parts = entry.filename[len(prefix):].split("/")
            if len(parts) != 2 or parts[0] != "arm64-v8a":
                raise ValueError(f"unsupported packaged ABI: {entry.filename}")
            name = parts[1]
            if name in libraries:
                raise ValueError(f"duplicate native library: {name}")
            if path.suffix == ".apk" and entry.compress_type == zipfile.ZIP_STORED:
                raw.seek(entry.header_offset + 26)
                name_length, extra_length = struct.unpack("<HH", raw.read(4))
                if (entry.header_offset + 30 + name_length + extra_length) % PAGE:
                    raise ValueError(f"uncompressed APK library is not 16 KB ZIP aligned: {name}")
            try:
                libraries[name] = elf_dependencies(archive.read(entry))
            except (ValueError, struct.error) as error:
                raise ValueError(f"{name}: {error}") from error
    required = {"libDontUnplugThat.so", "libswiftCore.so", "libFoundation.so", "libSwiftJNI.so"}
    if missing := required - libraries.keys():
        raise ValueError(f"missing app/runtime libraries: {', '.join(sorted(missing))}")
    for name, dependencies in libraries.items():
        if missing := dependencies - libraries.keys() - SYSTEM_LIBRARIES:
            raise ValueError(f"{name} has unpackaged dependencies: {', '.join(sorted(missing))}")
    return len(libraries)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path)
    args = parser.parse_args()
    try:
        count = verify(args.artifact)
    except (ValueError, OSError, zipfile.BadZipFile) as error:
        parser.exit(1, f"Android artifact rejected: {error}\n")
    print(f"Verified {args.artifact.name}: ARM64 only, {count} libraries, complete dependencies, 16 KB aligned")
