#!/usr/bin/env python3
"""Check the pinned upstream AAR and the freshly published Android adapter AAR."""
import argparse
import hashlib
import io
from pathlib import Path
import stat
import struct
import sys
import zipfile


BASE_SHA256 = "4d9b8c6c820ce2605e1e470472b14786d1f5b917e3edda7f964dfcc0244cdfb0"
ENGINE = "libtrusttunnel_android.so"
# ABI -> (ELF class, e_machine, SHA-256)
ENGINES = {
    "armeabi-v7a": (1, 40, "4c9d7ebefffce9d947f35fbc57a205435788509b0f6942432a3a20a7e7e32906"),
    "arm64-v8a": (2, 183, "4f5b50de041439b4dfb4064e4753d9299cf3c64b00ed82adf8da7b75c9ac962f"),
}
REVISION_ASSET = "assets/navqs-app-vpn-sdk-revision"
APP_VPN_CLASS = "com/adguard/trusttunnel/AppVpnStore.class"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def file_digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def checked_entries(archive):
    """Reject ambiguous names and non-regular file entries before reading any member."""
    entries = {}
    for info in archive.infolist():
        name = info.filename
        if (info.orig_filename != name or "\\" in name or
                any(part in ("", ".", "..") for part in name.removesuffix("/").split("/"))):
            raise ValueError(f"unsafe ZIP entry: {name!r}")
        if name in entries:
            raise ValueError(f"duplicate ZIP entry: {name}")
        kind = stat.S_IFMT(info.external_attr >> 16)
        if kind not in (0, stat.S_IFDIR if info.is_dir() else stat.S_IFREG):
            raise ValueError(f"unexpected ZIP entry type: {name}")
        entries[name] = info
    return entries


def read_nonempty(archive, entries, name):
    info = entries.get(name)
    if info is None or info.is_dir() or info.file_size == 0:
        raise ValueError(f"missing or empty ZIP member: {name}")
    return archive.read(info)


def verify_engine(data, abi, spec):
    elf_class, machine, sha = spec
    name = f"jni/{abi}/{ENGINE}"
    header_size = 52 if elf_class == 1 else 64
    if (len(data) < header_size or data[:4] != b"\x7fELF" or
            data[4:7] != bytes((elf_class, 1, 1))):
        raise ValueError(f"{name}: expected little-endian ELF{32 if elf_class == 1 else 64}")
    elf_type, actual_machine, version = struct.unpack_from("<HHI", data, 16)
    if elf_type != 3 or actual_machine != machine or version != 1:
        raise ValueError(f"{name}: expected ET_DYN, e_machine={machine}, EV_CURRENT; "
                         f"got type={elf_type}, machine={actual_machine}, version={version}")
    actual = digest(data)
    if actual != sha:
        raise ValueError(f"{name}: SHA-256 mismatch (got {actual}, expected {sha})")


def read_engines(archive, entries, engines):
    result = {}
    for abi, spec in engines.items():
        name = f"jni/{abi}/{ENGINE}"
        data = read_nonempty(archive, entries, name)
        verify_engine(data, abi, spec)
        result[abi] = data
    return result


def extract_upstream(path, directory, *, expected_hash=BASE_SHA256, engines=ENGINES):
    # Hash the complete original archive, including its non-ARM entries, before ZIP parsing.
    actual = file_digest(path)
    if actual != expected_hash:
        raise ValueError(f"upstream AAR SHA-256 mismatch (got {actual}, expected {expected_hash})")
    with zipfile.ZipFile(path) as archive:
        payload = read_engines(archive, checked_entries(archive), engines)
    # Never extract arbitrary names or reuse an existing JNI tree. Verify both before writing.
    directory.mkdir()
    for abi, data in payload.items():
        target = directory / abi / ENGINE
        target.parent.mkdir()
        target.write_bytes(data)
        print(f"upstream {abi}: {len(data)} bytes, SHA-256 {digest(data)}")


def verify_adapter(path, revision, *, engines=ENGINES):
    with zipfile.ZipFile(path) as archive:
        entries = checked_entries(archive)
        allowed = {"jni/"}
        for abi in engines:
            allowed.update((f"jni/{abi}/", f"jni/{abi}/{ENGINE}"))
        unexpected = sorted(name for name in entries
                            if (name == "jni" or name.startswith("jni/")) and name not in allowed)
        if unexpected:
            raise ValueError(f"unexpected local AAR JNI entries: {', '.join(unexpected)}")
        payload = read_engines(archive, entries, engines)
        marker = read_nonempty(archive, entries, REVISION_ASSET)
        if marker != (revision + "\n").encode("ascii"):
            raise ValueError(f"{REVISION_ASSET}: revision does not match pinned adapter")
        jar = read_nonempty(archive, entries, "classes.jar")
        with zipfile.ZipFile(io.BytesIO(jar)) as classes:
            class_entries = checked_entries(classes)
            app_vpn = read_nonempty(classes, class_entries, APP_VPN_CLASS)
            if len(app_vpn) < 10 or app_vpn[:4] != b"\xca\xfe\xba\xbe":
                raise ValueError(f"{APP_VPN_CLASS}: invalid class header")
            bad_class = classes.testzip()
            if bad_class is not None:
                raise ValueError(f"classes.jar: corrupt ZIP member: {bad_class}")
        bad_member = archive.testzip()
        if bad_member is not None:
            raise ValueError(f"local AAR: corrupt ZIP member: {bad_member}")
    for abi, data in payload.items():
        print(f"local AAR {abi}: {len(data)} bytes, SHA-256 {digest(data)}")
    print(f"local AAR: {REVISION_ASSET} matches {revision}; {APP_VPN_CLASS} present")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    extract = commands.add_parser("extract")
    extract.add_argument("aar", type=Path)
    extract.add_argument("jni_dir", type=Path)
    verify = commands.add_parser("verify")
    verify.add_argument("aar", type=Path)
    verify.add_argument("revision")
    args = parser.parse_args()
    try:
        if args.command == "extract":
            extract_upstream(args.aar, args.jni_dir)
        else:
            verify_adapter(args.aar, args.revision)
    except (OSError, ValueError, zipfile.BadZipFile, RuntimeError) as error:
        print(f"{args.aar}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
