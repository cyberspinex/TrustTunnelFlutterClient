#!/usr/bin/env python3
"""Offline G3.3 regression tests. Optional real D1 fixture tests:
  python3 .github/scripts/test-navqs-android-version.py --d1 <artifact.zip> --build-tools <36.0.0>
All identities, maxima, attempts and receipts in these tests are SYNTHETIC.
The D1 APK files are genuine unsigned diagnostics, not release candidates.
"""
import argparse
from copy import deepcopy
import importlib.util
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile


HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "navqs-android-version.py"
SPEC = importlib.util.spec_from_file_location("navqs_version", SCRIPT)
V = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(V)
D1_SHA = "2a6444991699e37d06334f5844a300ce5752e82682104856944a515a518a414e"
APK_SHA = {"arm32": "bb3b7d6127fbfb1731b24941e6b997f68e7422e1fb8bd642ac8f661bff0b4ac0",
           "arm64": "b859a3a4f563c9c207f5077019a46ca65e66295e7784f0e206580b6e33711ff9"}
VERSION = "0.4.1"  # D1's example, not assigned to a new run
INPUTS = "b" * 64


def ident(run=19, attempt=1, **overrides):
    return {"repository": V.REPOSITORY, "ref": V.REF, "event": "push", "workflow_id": V.WORKFLOW_ID,
            "run_id": 900000001, "run_number": run, "run_attempt": attempt, "sha": "a"*40} | overrides


def guard(current, maximum=2035, previous=None, **overrides):
    return {"schema": 1, "max_issued_code": maximum, "latest_run": deepcopy(current),
            "highest_seen_run_number": current["run_number"], "highest_seen_run_id": current["run_id"],
            "branch_head_sha": current["sha"],
            "previous_attempt": previous} | overrides


def previous(current, **overrides):
    return {"identity": current | {"run_attempt": current["run_attempt"] - 1},
            "version": VERSION, "inputs_sha256": INPUTS} | overrides


def plan(current=None, state=None, version=VERSION, inputs=INPUTS):
    current = current or ident()
    return V.plan_for(current, version, inputs, guard(current) if state is None else state)


class VersionTests(unittest.TestCase):
    def rejected(self, label, action, reason):
        with self.assertRaisesRegex(ValueError, reason):
            action()
        print(f"REJECTED {label}: {reason}", flush=True)

    def test_formula_boundaries(self):
        for run, code in ((1, 2001), (18, 2035), (19, 2037), (20, 2039), (V.MAX_RUN, 2099999999)):
            with self.subTest(run=run):
                self.assertEqual(V.code_for_run(run), code)
                self.assertEqual(V.code_for_run(str(run)), code)
                print(f"PASS R={run} -> C={code} (before M)", flush=True)
        for value in (0, -1, True, 1.0, "0", "01", "+19", "-19", " 19", "19 ", "19\n",
                      "1e2", "19.0", "１９", V.MAX_RUN+1, str(V.MAX_RUN+1), "9"*100):
            with self.subTest(value=value):
                self.rejected(f"invalid R {value!r}", lambda: V.code_for_run(value), "run_number")

    def test_version_single_source_and_flutter_argv(self):
        for value in ("0.4.1", "1.2.3", "0.0.0", "10.20.300"):
            p = plan(version=value)
            self.assertEqual(p["version"], value)
            self.assertEqual(p["version_code"], 2037)
            self.assertEqual(p["flutter_argv"], [
                "build", "apk", "--release", "--no-pub", "--split-per-abi",
                "--target-platform", "android-arm,android-arm64",
                "--android-project-arg=force-version-code-ignoring-abi=true",
                "--build-name", value, "--build-number", "2037"])
            self.assertEqual(p["flutter_env"], {"ORG_GRADLE_PROJECT_unsignedControlBuild": "true"})
            self.assertEqual(p["apk_outputs"], {
                short: {"abi": abi, "flutter_output": f"build/app/outputs/flutter-apk/app-{abi}-release.apk",
                        "name": f"TrustTunnel-NAVQS-{short}-{value}.apk"}
                for short, abi in V.ABIS.items()})
            print(f"PASS version {value}: single exact Flutter argv", flush=True)
        for value in ("", "01.2.3", "1.02.3", "1.2.03", "1.2", "1.2.3.4",
                      "v0.4.1", "0.4.1-rc.1", "0.4.1+2", " 0.4.1", "0.4.1\n"):
            with self.subTest(value=value):
                self.rejected(f"invalid SemVer {value!r}", lambda: plan(version=value), "NAVQS_VERSION")

    def test_maximum_and_overflow_block(self):
        for r, m in ((18, 2035), (19, 2037), (19, 2038), (20, 2039)):
            current = ident(run=r)
            self.rejected(f"new issuance R={r}, M={m}", lambda: plan(current, guard(current, m)), "must exceed M")
        current = ident()
        for value in (None, "", "unknown", 0, 2033, True, 2035.0, "02035", V.MAX_CODE+1):
            self.rejected(f"unknown/invalid M {value!r}", lambda: plan(current, guard(current, value)),
                          "max_issued_code")
        state = guard(current)
        del state["max_issued_code"]
        self.rejected("missing M", lambda: plan(current, state), "trusted guard")
        self.assertEqual(plan(current, guard(current, 2036))["version_code"], 2037)
        newest = ident(run=V.MAX_RUN)
        self.assertEqual(plan(newest, guard(newest, V.MAX_CODE-2))["version_code"], V.MAX_CODE-1)

    def test_identity_freshness_and_counter_reset(self):
        current = ident()
        for change in ({"workflow_id": 474814337}, {"ref": "refs/heads/feature/navqs-arm32"},
                       {"event": "workflow_dispatch"}, {"repository": "example/Fork"}, {"sha": "a"*7},
                       {"run_id": "0900000001"}, {"run_attempt": 0}):
            self.rejected(f"bad identity {change}", lambda: plan(ident(**change)), "identity|workflow_id|source SHA|run_id|run_attempt")
        for change in ({"run_id": 900000002}, {"run_number": 20}, {"run_attempt": 2}, {"sha": "c"*40}):
            latest = current | change
            state = guard(current, latest_run=latest, highest_seen_run_number=latest["run_number"],
                          highest_seen_run_id=latest["run_id"])
            self.rejected(f"stale identity {change}", lambda: plan(current, state), "stale or different run identity")
        self.rejected("counter reset", lambda: plan(current, guard(current, highest_seen_run_number=20)),
                      "counter reset")
        self.rejected("same number conflicting observed run ID",
                      lambda: plan(current, guard(current, highest_seen_run_id=900000002)),
                      "conflicting run ID")
        self.rejected("branch advanced", lambda: plan(current, guard(current, branch_head_sha="c"*40)),
                      "stale source SHA")

    def test_retries_before_and_after_issuance(self):
        current = ident(attempt=2)
        state = guard(current, previous=previous(current))
        self.assertEqual(plan(current, state)["version_code"], 2037)
        print("PASS retry before issuance, same inputs/run/SHA/version, next attempt", flush=True)
        self.rejected("retry missing prior attempt", lambda: plan(current, guard(current)), "previous attempt")
        for change in ({"identity": current | {"run_attempt": 2}},
                       {"identity": current | {"run_attempt": 1, "run_id": 900000002}},
                       {"identity": current | {"run_attempt": 1, "sha": "c"*40}},
                       {"version": "0.4.2"}, {"inputs_sha256": "c"*64}):
            self.rejected(f"retry changed {change}", lambda: plan(current, guard(current, previous=previous(current, **change))),
                          "retry:")
        self.rejected("retry after issuance", lambda: plan(current, guard(current, 2037, previous(current))),
                      "must exceed M")
        self.rejected("unexpected prior on first attempt", lambda: plan(ident(), guard(ident(), previous=previous(current))),
                      "unexpected previous attempt")

    def test_json_duplicate_keys(self):
        with self.assertRaisesRegex(ValueError, "duplicate key"):
            json.loads('{"max_issued_code":2035,"max_issued_code":0}', object_pairs_hook=V.no_duplicates)


def change_axml_code(data, code):
    """Edit a typed versionCode value in D1's actual Android binary XML."""
    data = bytearray(data)
    head = struct.unpack_from("<H", data, 2)[0]
    resource_ids = []
    pos = head
    while pos < len(data):
        kind, hsize, size = struct.unpack_from("<HHI", data, pos)
        assert size >= hsize >= 8 and pos + size <= len(data)
        if kind == 0x0180:
            resource_ids = struct.unpack_from(f"<{(size-hsize)//4}I", data, pos+hsize)
        if kind == 0x0102:
            ext = pos + hsize
            attr_start, attr_size, count = struct.unpack_from("<HHH", data, ext+8)
            for i in range(count):
                attr = ext + attr_start + i*attr_size
                name = struct.unpack_from("<I", data, attr+4)[0]
                if name < len(resource_ids) and resource_ids[name] == 0x0101021b:
                    assert data[attr+15] == 0x10
                    struct.pack_into("<I", data, attr+16, code)
                    return bytes(data)
        pos += size
    raise AssertionError("versionCode attribute not found")


def change_axml_version(data):
    for encoding in ("utf-8", "utf-16le"):
        old, new = VERSION.encode(encoding), "0.4.2".encode(encoding)
        if old in data:
            return data.replace(old, new, 1)
    raise AssertionError("versionName string not found")


class PairTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not ARGS.d1:
            raise unittest.SkipTest("use --d1 and --build-tools for genuine APK fixture tests")
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        cls.root = Path(cls.temp.name)
        assert V.file_hash(ARGS.d1) == D1_SHA
        cls.samples = cls.root / "d1"
        cls.samples.mkdir()
        with zipfile.ZipFile(ARGS.d1) as archive:
            for short, abi in V.ABIS.items():
                target = cls.samples / V.expected_names(VERSION)[short]
                target.write_bytes(archive.read(f"unsigned/app-{abi}-release.apk"))
                assert V.file_hash(target) == APK_SHA[short]

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=self.root)
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.pair = self.work / "pair"
        shutil.copytree(self.samples, self.pair)
        self.current = ident()
        self.plan = plan()
        self.manifest = self.work / "manifest.json"
        self.idfile = self.work / "identity.json"
        self.guardfile = self.work / "guard.json"
        self.write_context(self.current, guard(self.current))

    def write_context(self, current, state):
        self.idfile.write_bytes(V.canonical(current))
        self.guardfile.write_bytes(V.canonical(state))

    def command(self, operation, *, stage="unsigned", manifest=None, manifest_sha=None, extra=()):
        args = [sys.executable, str(SCRIPT), operation, "--identity", str(self.idfile),
                "--guard", str(self.guardfile), "--version", VERSION, "--inputs-sha256", INPUTS]
        if operation != "plan":
            manifest = manifest or self.manifest
            args += ["--directory", str(self.pair), "--stage", stage, "--manifest",
                     str(manifest), "--build-tools", str(ARGS.build_tools)]
            if operation == "verify-new":
                args += ["--manifest-sha256", manifest_sha or V.file_hash(manifest)]
        return subprocess.run(args + list(extra), text=True, capture_output=True, timeout=120)

    def successful(self, label, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        print(f"PASS {label}: {result.stdout.strip()}", flush=True)

    def failed(self, label, result, reason):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(reason, result.stderr, result.stdout + result.stderr)
        print(f"REJECTED {label}: {result.stderr.strip()}", flush=True)

    def filename(self, short):
        return self.pair / V.expected_names(VERSION)[short]

    def edit_apk(self, short, member, transform):
        target = self.filename(short)
        tmp = self.work / "edited.apk"
        with zipfile.ZipFile(target) as src, zipfile.ZipFile(tmp, "w", compresslevel=1) as out:
            assert member in src.namelist()
            for item in src.infolist():
                data = src.read(item)
                if item.filename == member:
                    data = transform(data)
                out.writestr(item, data, compresslevel=1)
        tmp.replace(target)

    def sums(self):
        (self.pair / "SHA256SUMS").write_text("".join(
            f"{V.file_hash(self.filename(short))}  {self.filename(short).name}\n" for short in V.ABIS))

    def test_actual_d1_plan_seal_and_verify(self):
        result = self.command("plan")
        self.successful("synthetic run 19 plan", result)
        self.assertEqual(json.loads(result.stdout), self.plan)
        self.successful("both actual D1 manifests 0.4.1/2037, real aapt", self.command("seal"))
        real = V.read_json(self.manifest)
        self.assertEqual({short: f["sha256"] for short,f in real["files"].items()}, APK_SHA)
        self.successful("same authentic pair/provenance", self.command("verify-new"))
        self.failed("cannot overwrite sealed evidence", self.command("seal"), "manifest already exists")
        digest = V.file_hash(self.manifest)
        forged = V.read_json(self.manifest)
        forged["files"]["arm32"]["sha256"] = "0"*64
        self.manifest.write_bytes(V.canonical(forged))
        self.failed("tampered manifest with independent pinned SHA", self.command("verify-new", manifest_sha=digest),
                    "trusted manifest/receipt SHA-256 mismatch")

    def test_pair_absent_extra_and_links(self):
        file = self.filename("arm32")
        file.unlink()
        self.failed("missing ARM32 APK", self.command("seal"), "incomplete or extra pair entries")
        file.symlink_to(self.samples / file.name)
        self.failed("symbolic link", self.command("seal"), "expected regular, non-linked file")
        file.unlink()
        file.hardlink_to(self.samples / file.name)
        self.failed("hard link", self.command("seal"), "expected regular, non-linked file")
        file.unlink()
        shutil.copyfile(self.samples / file.name, file)
        (self.pair / "extra.apk").touch()
        self.failed("extra APK", self.command("seal"), "incomplete or extra pair entries")

    def test_architecture_swapped(self):
        a,b = (self.filename(short) for short in V.ABIS)
        tmp = self.work / "swap.apk"
        a.rename(tmp)
        b.rename(a)
        tmp.rename(b)
        self.failed("swapped ARM32 and ARM64", self.command("seal"), "aapt native-code")

    def test_version_code_and_offset_per_abi(self):
        # Real binary AndroidManifest.xml, real aapt. No textual aapt mock.
        for short, wrong_code in (("arm32", 1037), ("arm64", 4037)):
            with self.subTest(short=short, wrong_code=wrong_code):
                self.edit_apk(short, "AndroidManifest.xml", lambda d: change_axml_code(d, wrong_code))
                self.failed(f"{short} ABI-offset code {wrong_code}", self.command("seal"),
                            f"'{wrong_code}'")
                shutil.copyfile(self.samples / self.filename(short).name, self.filename(short))

    def test_version_name_disagreement(self):
        self.edit_apk("arm64", "AndroidManifest.xml", change_axml_version)
        self.failed("different version in real ARM64 manifest", self.command("seal"), "'0.4.2'")

    def test_same_version_different_common_payload(self):
        self.edit_apk("arm64", "assets/navqs-app-vpn-sdk-revision", lambda d: b"0"*40+b"\n")
        self.failed("mixed pair with different common payload", self.command("seal"),
                    "non-native APK payload differs")

    def test_manifest_binds_run_attempt_source_and_bytes(self):
        self.successful("seal attempt 1", self.command("seal"))
        current = ident(attempt=2)
        self.write_context(current, guard(current, previous=previous(current)))
        self.failed("attempt 1 manifest in attempt 2", self.command("verify-new"), "pair manifest mismatch: identity")
        fresh = self.work / "attempt2.json"
        self.successful("new pre-issuance attempt with same immutable inputs", self.command("seal", manifest=fresh))
        self.successful("attempt 2 manifest", self.command("verify-new", manifest=fresh))
        self.edit_apk("arm32", "lib/armeabi-v7a/libapp.so", lambda d: d[:-1]+bytes([d[-1]^1]))
        self.failed("changed ARM32 bytes after sealing", self.command("verify-new", manifest=fresh), "manifest mismatch:")

    def test_simulated_signed_receipt_and_retrieval_only(self):
        # Deliberately simulate the signed-stage data contract using D1 UNSIGNED bytes.
        # Certificate and actual signing are separate G3.4/G3.5 checks.
        self.successful("unsigned fixture manifest", self.command("seal"))
        receipt = self.work / "trusted-signed-receipt.json"
        self.sums()
        self.successful("simulated signed receipt", self.command("seal", stage="signed", manifest=receipt))
        comparison = [sys.executable, str(SCRIPT), "compare-payload",
                      "--unsigned-manifest", str(self.manifest), "--unsigned-manifest-sha256", V.file_hash(self.manifest),
                      "--signed-manifest", str(receipt), "--signed-manifest-sha256", V.file_hash(receipt)]
        self.successful("unchanged simulated unsigned/signed payloads",
                        subprocess.run(comparison, capture_output=True, text=True, timeout=120))
        retained = [sys.executable, str(SCRIPT), "verify-retained", "--directory", str(self.pair),
                    "--receipt", str(receipt), "--receipt-sha256", V.file_hash(receipt),
                    "--expected-code", "2037", "--max-issued-code", "2037",
                    "--build-tools", str(ARGS.build_tools)]
        r = subprocess.run(retained, capture_output=True, text=True, timeout=120)
        self.successful("simulated retained original bytes, retrieval only", r)
        self.write_context(self.current, guard(self.current, 2037))
        self.failed("same issued code as new release", self.command("seal", stage="signed", manifest=self.work/"new.json"),
                    "must exceed M")
        self.edit_apk("arm64", "lib/arm64-v8a/libapp.so", lambda d: d[:-1]+bytes([d[-1]^1]))
        self.sums()  # even a freshly recomputed SHA256SUMS cannot change the trusted receipt
        r = subprocess.run(retained, capture_output=True, text=True, timeout=120)
        self.failed("altered retained pair and recomputed sums", r, "manifest mismatch:")
        self.write_context(self.current, guard(self.current))
        forged = self.work / "forged.json"
        self.successful("synthetic second signed manifest for comparison test", self.command("seal", stage="signed", manifest=forged))
        with self.assertRaisesRegex(ValueError, "payload changed during signing"):
            V.compare_payloads(V.read_json(self.manifest), V.read_json(forged))
        receipt.write_bytes(forged.read_bytes())  # adversary changes both bytes and metadata
        r = subprocess.run(retained, capture_output=True, text=True, timeout=120)
        self.failed("altered pair AND retained receipt", r, "trusted manifest/receipt SHA-256 mismatch")
        print("REJECTED modified signed payload in unsigned/signed comparison", flush=True)
        with (self.pair / "SHA256SUMS").open("a") as out:
            out.write((self.pair / "SHA256SUMS").read_text().splitlines()[0]+"\n")
        self.failed("duplicate checksums", self.command("seal", stage="signed", manifest=self.work/"bad.json"),
                    "SHA256SUMS: invalid or duplicate line")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--d1", type=Path)
    parser.add_argument("--build-tools", type=Path)
    ARGS, remaining = parser.parse_known_args()
    if bool(ARGS.d1) != bool(ARGS.build_tools):
        parser.error("--d1 and --build-tools must be supplied together")
    unittest.main(argv=[sys.argv[0], *remaining], verbosity=2)
