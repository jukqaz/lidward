#!/usr/bin/env python3
import struct
import sys
import zipfile

SEGMENT, UUID, SIGNATURE = 0x19, 0x1B, 0x1D
SEAL = "Lidward.app/Contents/_CodeSignature/CodeResources"


def unsigned(data):
    if data[:4] != b"\xcf\xfa\xed\xfe":
        return data
    data, at, end = bytearray(data), 32, len(data)
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, size = struct.unpack_from("<II", data, at)
        if command == UUID:
            data[at + 8:at + 24] = bytes(16)
        elif command == SIGNATURE:
            end = struct.unpack_from("<I", data, at + 8)[0]
            data[at + 8:at + 16] = bytes(8)
        elif command == SEGMENT and data[at + 8:at + 24].rstrip(b"\0") == b"__LINKEDIT":
            data[at + 32:at + 40] = data[at + 48:at + 56] = bytes(8)
        at += size
    return bytes(data[:end])


def files(path):
    with zipfile.ZipFile(path) as archive:
        return {i.filename: (i.external_attr >> 16, unsigned(archive.read(i))) for i in archive.infolist()}


def main():
    ours, theirs = map(files, sys.argv[1:3])
    names = sorted(name for name in ours.keys() | theirs.keys() if name != SEAL)
    different = [name for name in names if ours.get(name) != theirs.get(name)]
    if different or not names:
        sys.exit("Not the same build: " + (", ".join(different) or "empty"))
    print(f"The same build: {len(names)} files, apart from signatures and the linker's UUIDs.")


if __name__ == "__main__":
    main()
