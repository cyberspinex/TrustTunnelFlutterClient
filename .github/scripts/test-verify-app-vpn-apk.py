#!/usr/bin/env python3
"""Regression tests against original, unsigned D1 artifacts (not installable APKs).

Usage:
  python3 .github/scripts/test-verify-app-vpn-apk.py --d1 <artifact.zip> \
      --ndk <ndk/29.0.14206865> --build-tools <build-tools/36.0.0>
The exact D1 Actions artifact 18337289157 is required. No keys/network/build needed.
"""
import argparse
import csv
import hashlib
import importlib.util
import io
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile
import zlib


HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "verify-app-vpn-apk.py"
SPEC = importlib.util.spec_from_file_location("verify_apk", SCRIPT)
VERIFY = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = VERIFY
SPEC.loader.exec_module(VERIFY)
D1_SHA = "2a6444991699e37d06334f5844a300ce5752e82682104856944a515a518a414e"
APK_SHA = {
    "armeabi-v7a": "bb3b7d6127fbfb1731b24941e6b997f68e7422e1fb8bd642ac8f661bff0b4ac0",
    "arm64-v8a": "b859a3a4f563c9c207f5077019a46ca65e66295e7784f0e206580b6e33711ff9",
}


def file_sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def replace_once(data, old, new):
    assert len(old) == len(new) and old in data, (old, new)
    return data.replace(old, new, 1)


def rehash_dex(data):
    data = bytearray(data)
    data[12:32] = hashlib.sha1(data[32:]).digest()
    struct.pack_into("<I", data, 8, zlib.adler32(data[12:]))
    return bytes(data)


def os_link_dex(data):
    """Turn one real DEX method_id into an Os.link reference; fix the DEX digests.
    This is a deliberately negative static test fixture, never run on Android.
    """
    data = bytearray(data)
    string_count, strings = struct.unpack_from("<II", data, 0x38)
    _, types = struct.unpack_from("<II", data, 0x40)
    method_count, methods = struct.unpack_from("<II", data, 0x58)
    def string(index):
        offset, = struct.unpack_from("<I", data, strings + 4 * index)
        while data[offset] & 0x80:
            offset += 1
        return bytes(data[offset+1:data.index(0, offset+1)])
    link = next(i for i in range(string_count) if string(i) == b"link")
    for i in range(method_count):
        owner, _, _ = struct.unpack_from("<HHI", data, methods + 8*i)
        descriptor, = struct.unpack_from("<I", data, types + 4*owner)
        if string(descriptor) == b"Landroid/system/Os;":
            struct.pack_into("<I", data, methods + 8*i + 4, link)
            break
    else:
        raise AssertionError("D1 DEX has no Os method fixture")
    return rehash_dex(data)


def misalign_load(data):
    data = bytearray(data)
    elf_class = data[4]
    phoff = struct.unpack_from("<I" if elf_class == 1 else "<Q", data, 28 if elf_class == 1 else 32)[0]
    entsize, count = struct.unpack_from("<HH", data, 42 if elf_class == 1 else 54)
    for i in range(count):
        offset = phoff + entsize*i
        if struct.unpack_from("<I", data, offset)[0] == 1:
            struct.pack_into("<I" if elf_class == 1 else "<Q", data, offset + (28 if elf_class == 1 else 48), 1)
            return bytes(data)
    raise AssertionError("no PT_LOAD in D1 fixture")


def bad_manifest(data):
    for encoding in ("utf-8", "utf-16le"):
        old = "android.intent.category.LEANBACK_LAUNCHER".encode(encoding)
        if old in data:
            return replace_once(data, old, "android.intent.category.LEANBACK_LAUNCHEX".encode(encoding))
    raise AssertionError("missing Leanback string in D1 fixture")


class Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        cls.root = Path(cls.temp.name)
        assert file_sha(ARGS.d1) == D1_SHA, "unexpected D1 artifact hash"
        cls.fixtures = {}
        with zipfile.ZipFile(ARGS.d1) as archive:
            rows = list(csv.DictReader(io.StringIO(archive.read("native-stages.tsv").decode()), delimiter="\t"))
            for abi in VERIFY.ABI:
                root = cls.root / abi
                root.mkdir()
                apk = root / f"app-{abi}-release.apk"
                apk.write_bytes(archive.read(f"unsigned/{apk.name}"))
                assert file_sha(apk) == APK_SHA[abi]
                paths = {}
                for stage, marker in (
                    ("source", "/download-"),
                    ("merged", "build/app/intermediates/merged_native_libs/"),
                    ("stripped", "build/app/intermediates/stripped_native_libs/"),
                ):
                    if stage == "source":
                        matches = [r for r in rows if marker + VERIFY.ABI[abi][4][:8] + "/" in r["path"]
                                   and r["path"].endswith("/libsqlite3.so")]
                    else:
                        matches = [r for r in rows if marker in r["path"] and
                                   r["path"].endswith(f"/{abi}/libsqlite3.so")]
                    assert len(matches) == 1, (abi, stage, matches)
                    path = root / f"{stage}.so"
                    digest = matches[0]["sha256"]
                    path.write_bytes(archive.read(f"native-by-sha256/{digest}.so"))
                    assert file_sha(path) == digest
                    paths[stage] = path
                cls.fixtures[abi] = apk, paths

    def execute(self, apk, abi, *, source=None, merged=None, stripped=None):
        _, paths = self.fixtures[abi]
        command = [sys.executable, str(SCRIPT), str(apk), "--abi", abi, "--ndk", str(ARGS.ndk),
                   "--build-tools", str(ARGS.build_tools), "--sqlite-source", str(source or paths["source"]),
                   "--sqlite-merged", str(merged or paths["merged"]),
                   "--sqlite-stripped", str(stripped or paths["stripped"])]
        return subprocess.run(command, capture_output=True, text=True, timeout=120)

    def rejected(self, label, apk, abi, reason, **kwargs):
        result = self.execute(apk, abi, **kwargs)
        self.assertNotEqual(result.returncode, 0, f"{label} unexpectedly passed")
        self.assertIn(reason, result.stderr, result.stdout + result.stderr)
        print(f"{abi} {label}: rejected: {result.stderr.strip()}", flush=True)

    def mutated(self, original, root, *, remove=(), replace=None, add=(), align=True, compress=None):
        raw = root / "raw.apk"
        result = root / "mutated.apk"
        replace = replace or {}
        with zipfile.ZipFile(original) as src, zipfile.ZipFile(raw, "w", compresslevel=1) as out:
            for info in src.infolist():
                if info.filename in remove:
                    continue
                data = src.read(info)
                if info.filename in replace:
                    data = replace[info.filename](data)
                if info.filename == compress:
                    info.compress_type = zipfile.ZIP_DEFLATED
                out.writestr(info, data, compresslevel=1)
            with warnings.catch_warnings():
                warnings.filterwarnings("ignore", message="Duplicate name:")
                for name, data in add:
                    out.writestr(name, data)
        if align:
            subprocess.run([str(ARGS.build_tools / "zipalign"), "-P", "16", "-f", "4", str(raw), str(result)],
                           check=True, capture_output=True, timeout=120)
            return result
        return raw

    def per_abi(self, abi):
        original, _ = self.fixtures[abi]
        other = next(x for x in VERIFY.ABI if x != abi)
        result = self.execute(original, abi)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        print(f"\n{abi} authentic APK: PASSED\n{result.stdout}", flush=True)
        self.rejected("wrong expected ABI", original, other, "unexpected native entries")
        prefix = f"lib/{abi}/"
        engine = prefix + VERIFY.ENGINE
        jni = prefix + "libdartjni.so"
        with zipfile.ZipFile(original) as src:
            engine_bytes = src.read(engine)
            late_dex = os_link_dex(src.read("classes.dex"))
        # Every mutation must be rejected for its own cause, not just for ZIP alignment.
        cases = [
            ("missing .so", {"remove": [jni]}, "missing native entries"),
            ("extra ABI", {"add": [(f"lib/{other}/{VERIFY.ENGINE}", engine_bytes)]}, "unexpected native entries"),
            ("extra library", {"add": [(prefix + "libunexpected.so", b"x")]}, "unexpected native entries"),
            ("duplicate library", {"add": [(engine, engine_bytes)], "align": False}, "duplicate ZIP entry"),
            ("wrong ELF machine", {"replace": {jni: lambda d: d[:18] + struct.pack("<H", VERIFY.ABI[other][1]) + d[20:]}},
             "expected ET_DYN/e_machine"),
            ("bad ELF magic", {"replace": {jni: lambda d: b"NOPE" + d[4:]}}, "expected little-endian ELF"),
            ("engine hash", {"replace": {engine: lambda d: d[:-1] + bytes([d[-1] ^ 1])}}, "engine SHA-256 mismatch"),
            ("unexpected dependency", {"replace": {jni: lambda d: replace_once(d,b"liblog.so\0",b"libfoo.so\0")}},
             "DT_NEEDED libfoo.so"),
            ("missing strong symbol", {"replace": {jni: lambda d: replace_once(d,b"__android_log_print\0",b"__android_log_prinx\0")}},
             "unresolved GLOBAL import __android_log_prinx"),
            ("missing versioned symbol", {"replace": {jni: lambda d: replace_once(d,b"LIBC\0",b"LIXC\0")}},
             "@LIXC"),
            ("Android note above API 26", {"replace": {jni: lambda d: replace_once(
                d,b"Android\0" + struct.pack("<I",21),b"Android\0" + struct.pack("<I",27))}}, "Android ELF note requires API 27"),
            ("bad PT_LOAD alignment", {"replace": {jni: misalign_load}}, "PT_LOAD["),
            ("compressed native library", {"compress": jni}, "must be uncompressed and 16 KiB aligned"),
            ("unaligned ZIP", {"align": False}, "must be uncompressed and 16 KiB aligned"),
            ("revision mismatch", {"replace": {VERIFY.REVISION: lambda d: b"0"*40+b"\n"}},
             "different Android adapter revision"),
            ("late forbidden DEX", {"add": [("classes2.dex", late_dex)]}, "classes2.dex: DEX references android.system.Os.link"),
            ("missing AppVpnStore definition", {"replace": {"classes.dex": lambda d: rehash_dex(
                replace_once(d,b"Lcom/adguard/trusttunnel/AppVpnStore;\0",b"Lcom/adguard/trusttunnel/AppVpnStorz;\0"))}},
             "does not define AppVpnStore"),
            ("missing Leanback entry", {"replace": {"AndroidManifest.xml": bad_manifest}}, "missing MAIN/android.intent.category.LEANBACK_LAUNCHER"),
            ("missing JNI/FFI export", {"replace": {jni: lambda d: replace_once(d,b"FindClass\0",b"FindClasz\0")}}, "missing mandatory D1 JNI/FFI/AOT exports"),
        ]
        for label, kwargs, reason in cases:
            with self.subTest(abi=abi, case=label), tempfile.TemporaryDirectory(dir=self.root) as temp:
                apk = self.mutated(original, Path(temp), **kwargs)
                self.rejected(label, apk, abi, reason)
        # A wrong pre-strip file must fail even when the APK itself is authentic.
        self.rejected("wrong SQLite source", original, abi, "SQLite original SHA-256",
                      source=self.fixtures[other][1]["source"])
        self.rejected("wrong SQLite merged input", original, abi, "SQLite merged bytes differ",
                      merged=self.fixtures[other][1]["merged"])
        self.rejected("wrong SQLite stripped input", original, abi, "SQLite processed bytes differ",
                      stripped=self.fixtures[other][1]["stripped"])
        with tempfile.TemporaryDirectory(dir=self.root) as temp:
            path = Path(temp)
            forged = path / "forged.so"
            with zipfile.ZipFile(original) as src:
                data = src.read(prefix + VERIFY.SQLITE)
            forged.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
            apk = self.mutated(original, path, replace={prefix + VERIFY.SQLITE: lambda _: forged.read_bytes()})
            self.rejected("unreproducible SQLite transformation", apk, abi, "SQLite processing is not reproducible",
                          stripped=forged)

        # Manifest semantics against the real decoded tree, without pretending
        # that a text-only edit is itself a new compiled Android manifest.
        tree = VERIFY.run(ARGS.build_tools / "aapt", "dump", "xmltree", original, "AndroidManifest.xml")
        for label, change, reason in [
            ("required leanback", lambda r: r.nodes("uses-feature")[0].attrs.update({"android:required": 0xffffffff}),
             "optional leanback and touchscreen"),
            ("missing banner", lambda r: r.nodes("application")[0].attrs.pop("android:banner"),
             "missing application banner"),
            ("wrong minSdk", lambda r: r.nodes("uses-sdk")[0].attrs.update({"android:minSdkVersion": 27}),
             "expected minSdk 26"),
            ("wrong VPN service permission", lambda r: next(
                n for n in r.nodes("application")[0].nodes("service")
                if n.attr("name") == "com.adguard.trusttunnel.VpnService").attrs.update({"android:permission": "wrong"}),
             "incorrect permission/exported/intent"),
        ]:
            with self.subTest(abi=abi, case=label):
                root = VERIFY.manifest_tree(tree)
                change(root)
                with self.assertRaisesRegex(ValueError, reason):
                    VERIFY.verify_manifest_tree(root)
                print(f"{abi} {label}: rejected (manifest tree): {reason}", flush=True)

    def test_arm32(self):
        self.per_abi("armeabi-v7a")

    def test_arm64(self):
        self.per_abi("arm64-v8a")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--d1", type=Path, required=True)
    parser.add_argument("--ndk", type=Path, required=True)
    parser.add_argument("--build-tools", type=Path, required=True)
    ARGS, remaining = parser.parse_known_args()
    unittest.main(argv=[sys.argv[0], *remaining], verbosity=2)
