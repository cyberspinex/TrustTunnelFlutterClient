#!/usr/bin/env python3
"""Offline tests; optionally exercise the original and D1 adapter AARs.

Set NAVQS_TEST_UPSTREAM_AAR and NAVQS_TEST_ADAPTER_AAR to verified D1 artifacts
to additionally test the real payloads and the shell script with stubbed tools.
"""
import importlib.util
import io
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest
import warnings
import zipfile


HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("verify_aar", HERE / "verify-app-vpn-aar.py")
VERIFY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFY)
REVISION = "725e581555dca35cdbeef9e0e30f78c45ff68aba"
UPSTREAM = os.environ.get("NAVQS_TEST_UPSTREAM_AAR")
ADAPTER = os.environ.get("NAVQS_TEST_ADAPTER_AAR")


def elf(elf_class, machine):
    header = bytearray(52 if elf_class == 1 else 64)
    header[:7] = b"\x7fELF" + bytes((elf_class, 1, 1))
    struct.pack_into("<HHI", header, 16, 3, machine, 1)
    return bytes(header)


def zip_bytes(entries):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w") as archive, warnings.catch_warnings():
        warnings.filterwarnings("ignore", message="Duplicate name:")
        for name, data in entries:
            archive.writestr(name, data)
    return stream.getvalue()


class AarTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.archive = self.root / "test.aar"
        self.jni = self.root / "jni"
        self.arm32 = f"jni/armeabi-v7a/{VERIFY.ENGINE}"
        self.arm64 = f"jni/arm64-v8a/{VERIFY.ENGINE}"
        self.native = [(self.arm32, elf(1, 40)), (self.arm64, elf(2, 183))]
        self.engines = {
            "armeabi-v7a": (1, 40, VERIFY.digest(self.native[0][1])),
            "arm64-v8a": (2, 183, VERIFY.digest(self.native[1][1])),
        }
        self.classes = zip_bytes([(VERIFY.APP_VPN_CLASS, b"\xca\xfe\xba\xbe" + bytes(8))])
        self.adapter = self.native + [
            ("classes.jar", self.classes),
            (VERIFY.REVISION_ASSET, (REVISION + "\n").encode()),
        ]

    def write(self, entries):
        self.archive.write_bytes(zip_bytes(entries))

    def extract(self):
        # A custom digest/ELF fixture is permitted only for this direct unit call,
        # to reach the checks behind the production pin. CLI has no such override.
        VERIFY.extract_upstream(self.archive, self.jni,
                                expected_hash=VERIFY.file_digest(self.archive),
                                engines=self.engines)

    def verify_adapter(self):
        VERIFY.verify_adapter(self.archive, REVISION, engines=self.engines)

    def test_upstream_correct_only_arm_extracted(self):
        self.write(self.native + [("jni/x86/" + VERIFY.ENGINE, b"ignored")])
        self.extract()
        for name, expected in self.native:
            self.assertEqual((self.jni / name.removeprefix("jni/")).read_bytes(), expected)
        self.assertEqual(sorted(p.name for p in self.jni.iterdir()), ["arm64-v8a", "armeabi-v7a"])
        with self.assertRaises(FileExistsError):
            self.extract()

    def test_whole_archive_hash_precedes_zip_parsing(self):
        self.archive.write_bytes(b"not even a zip file")
        with self.assertRaisesRegex(ValueError, "upstream AAR SHA-256 mismatch"):
            VERIFY.extract_upstream(self.archive, self.jni)
        self.assertFalse(self.jni.exists())

    def test_upstream_missing_empty_duplicate_wrong_elf_and_hash(self):
        for index, (name, data) in enumerate(self.native):
            other = self.native[1-index]
            for entries, error in [
                ([other], "missing or empty"),
                ([other, (name, b"")], "missing or empty"),
                (self.native + [(name, data)], "duplicate ZIP entry"),
                ([other, (name, other[1])], "expected little-endian ELF"),
                ([other, (name, elf(index + 1, 1))], "e_machine"),
                ([other, (name, data + b"x")], "SHA-256 mismatch"),
            ]:
                with self.subTest(name=name, error=error):
                    self.write(entries)
                    with self.assertRaisesRegex(ValueError, error):
                        self.extract()
                    self.assertFalse(self.jni.exists())

    def test_upstream_unsafe_paths(self):
        self.write(self.native + [("jni/../evil", b"no")])
        with self.assertRaisesRegex(ValueError, "unsafe ZIP entry"):
            self.extract()
        self.assertFalse(self.jni.exists())

    def test_adapter_correct(self):
        self.write(self.adapter)
        self.verify_adapter()

    def test_adapter_invalid_native(self):
        extras = self.adapter[2:]
        for index, (name, data) in enumerate(self.native):
            other = self.native[1-index]
            for native, error in [
                ([other], "missing or empty"),
                ([other, (name, b"")], "missing or empty"),
                (self.native + [(name, data)], "duplicate ZIP entry"),
                ([other, (name, other[1])], "expected little-endian ELF"),
                ([other, (name, data + b"x")], "SHA-256 mismatch"),
            ]:
                with self.subTest(name=name, error=error):
                    self.write(native + extras)
                    with self.assertRaisesRegex(ValueError, error):
                        self.verify_adapter()

    def test_adapter_unexpected_jni(self):
        for name in ("jni/x86/" + VERIFY.ENGINE, "jni/x86/", "jni/arm64-v8a/other.so"):
            with self.subTest(name=name):
                self.write(self.adapter + [(name, b"x")])
                with self.assertRaisesRegex(ValueError, "unexpected local AAR JNI entries"):
                    self.verify_adapter()

    def test_adapter_wrong_marker_and_missing_or_bad_class(self):
        jar = ("classes.jar", self.classes)
        marker = self.adapter[-1]
        cases = [
            ([jar], "missing or empty"),
            ([jar, (VERIFY.REVISION_ASSET, b"wrong\n")], "revision does not match"),
            ([jar, marker, marker], "duplicate ZIP entry"),
            ([marker], "missing or empty"),
            ([marker, ("classes.jar", zip_bytes([]))], "missing or empty"),
            ([marker, ("classes.jar", zip_bytes([(VERIFY.APP_VPN_CLASS, b"bad")]))],
             "invalid class header"),
            ([marker, ("classes.jar", zip_bytes([(VERIFY.APP_VPN_CLASS, b"x")] * 2))],
             "duplicate ZIP entry"),
        ]
        for rest, error in cases:
            with self.subTest(error=error, entries=[name for name, _ in rest]):
                self.write(self.native + rest)
                with self.assertRaisesRegex(ValueError, error):
                    self.verify_adapter()

    @unittest.skipUnless(UPSTREAM and ADAPTER, "D1 AAR fixtures not supplied")
    def test_real_archives_and_corrupt_pin(self):
        VERIFY.extract_upstream(Path(UPSTREAM), self.jni)
        VERIFY.verify_adapter(Path(ADAPTER), REVISION)
        data = Path(UPSTREAM).read_bytes()
        self.archive.write_bytes(data[:-1])
        with self.assertRaisesRegex(ValueError, "upstream AAR SHA-256 mismatch"):
            VERIFY.extract_upstream(self.archive, self.root / "bad-jni")
        self.assertFalse((self.root / "bad-jni").exists())
        # Remove each required member from the actual D1 adapter, not only
        # from a synthetic archive. Preserve the remaining members verbatim.
        for missing, _ in self.native:
            with self.subTest(missing=missing):
                with zipfile.ZipFile(ADAPTER) as original, zipfile.ZipFile(
                        self.archive, "w") as modified:
                    for member in original.infolist():
                        if member.filename != missing:
                            modified.writestr(member, original.read(member))
                with self.assertRaisesRegex(ValueError, "missing or empty ZIP member"):
                    VERIFY.verify_adapter(self.archive, REVISION)

    @unittest.skipUnless(UPSTREAM and ADAPTER, "D1 AAR fixtures not supplied")
    def test_shell_fresh_publication_and_missing_output(self):
        # No network or Gradle required: real AARs, mocked checkout/download/publish.
        project = self.root / "project"
        scripts = project / ".github/scripts"
        scripts.mkdir(parents=True)
        for name in ("prepare-app-vpn-sdk.sh", "verify-app-vpn-aar.py"):
            shutil.copyfile(HERE / name, scripts / name)
        android = project / "android"
        android.mkdir()
        (android / "app-vpn-sdk.rev").write_text(REVISION + "\n")
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        runner = self.root / "runner"
        runner.mkdir()
        def executable(name, script):
            path = bin_dir / name
            path.write_text("#!/usr/bin/env bash\nset -euo pipefail\n" + script)
            path.chmod(0o700)
            return path

        gradle = executable("fake-gradle", r'''
test "$1" = --console=plain
test "$2" = :lib:publishReleasePublicationToMavenLocal
test "$3" = --no-build-cache
test "$4" = --rerun-tasks
version=${5#-PttClientVersion=}
jni=${6#-PttPrebuiltJniDir=}
maven=${7#-Dmaven.repo.local=}
test -z "$(ls -A "$maven")"
test "$(find "$jni" -type f | wc -l)" = 2
test -s "$jni/armeabi-v7a/libtrusttunnel_android.so"
test -s "$jni/arm64-v8a/libtrusttunnel_android.so"
test "$(cat lib/src/main/assets/navqs-app-vpn-sdk-revision)" = "$TEST_REVISION"
if [[ "${TEST_SKIP_PUBLISH:-}" == 1 ]]; then exit 0; fi
dir="$maven/com/adguard/trusttunnel/trusttunnel-client-android/$version"
mkdir -p "$dir"
cp "$TEST_ADAPTER" "$dir/trusttunnel-client-android-$version.aar"
''')
        executable("git", r'''
if [[ "$1" == init ]]; then
  mkdir -p "$3/platform/android/lib/src/main/assets"
  cp "$TEST_GRADLE" "$3/platform/android/gradlew"
elif [[ "$3" == rev-parse ]]; then
  printf '%s\n' "$TEST_REVISION"
fi
''')
        executable("curl", r'''
while [[ "$1" != -o ]]; do shift; done
cp "$TEST_UPSTREAM" "$2"
''')
        env = os.environ | {
            "PATH": str(bin_dir) + ":" + os.environ["PATH"],
            "GPR_KEY": "dummy-test-token", "RUN_APP_VPN_TESTS": "false",
            "RUNNER_TEMP": str(runner), "TEST_GRADLE": str(gradle),
            "TEST_REVISION": REVISION, "TEST_UPSTREAM": str(Path(UPSTREAM).resolve()),
            "TEST_ADAPTER": str(Path(ADAPTER).resolve()),
        }
        old = android / ".navqs-sdk"
        old.mkdir()
        (old / "obsolete").touch()
        command = ["bash", str(scripts / "prepare-app-vpn-sdk.sh")]
        first = subprocess.run(command, env=env, capture_output=True, text=True)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertFalse((old / "obsolete").exists())
        aar = next(old.rglob("*.aar"))
        self.assertEqual(VERIFY.file_digest(aar), VERIFY.file_digest(Path(ADAPTER)))
        # A successful publisher exit without new output must not accept the previous AAR.
        second = subprocess.run(command, env=env | {"TEST_SKIP_PUBLISH": "1"},
                                capture_output=True, text=True)
        self.assertNotEqual(second.returncode, 0)
        self.assertIn(".aar", second.stderr)
        self.assertEqual(VERIFY.file_digest(aar), VERIFY.file_digest(Path(ADAPTER)))
        self.assertEqual(list(android.glob(".navqs-sdk-stage.*")), [])
        self.assertEqual(list(runner.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
