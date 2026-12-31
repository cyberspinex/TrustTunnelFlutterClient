"""NAVQS direct-distribution version and APK-pair gates (G3.3).

The build/sign/release orchestrator must obtain identity from its authenticated
Actions context/API, and the guard from freshly checked API/owner issuance
records, NEVER from the APK artifact. The expected manifest SHA-256 must come
from an independently trusted build/verification-step output, not a checksum
downloaded beside that manifest. It must serialize new issuance, refresh the
guard before signing/hand-off and persist the approved signed receipt and its
digest in the trusted owner ledger.
This module checks those inputs; it neither discovers M nor writes that ledger,
signs APKs, grants permission to sign, or issues a release.

Commands:
  plan          calculate C and a single Flutter argv from NAVQS_VERSION
  seal          check a pair, create a new provenance manifest OUTSIDE the pair
  verify-new    recheck pair, manifest, and fresh new-issuance guard
  verify-retained  verify exact original signed bytes using a trusted receipt
  compare-payload  compare already independently verified unsigned/signed manifests

Identity JSON (trusted): repository, ref, event, workflow_id, run_id,
run_number, run_attempt, sha. Use canonical positive decimal values.
Guard JSON (trusted, schema=1): max_issued_code (known integer), latest_run
(identity from the current highest run), highest_seen_run_number and
highest_seen_run_id (the independently established highest run, including
earlier observations; reject conflicting IDs for one run number upstream),
branch_head_sha, previous_attempt (null for attempt 1;
otherwise {identity, version, inputs_sha256} from the preceding attempt).
inputs_sha256 identifies the independently verified immutable build inputs.
No fallback M, version, run number, or attempt. Tests use synthetic context
and the real D1 diagnostic APKs only; no release code is reserved by this script.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import zipfile


REPOSITORY = "cyberspinex/TrustTunnelFlutterClient"
REF = "refs/heads/build/navqs-sync-20261210"
WORKFLOW_ID = 422990474
PACKAGE = "com.adguard.trusttunnel.control"
MIN_KNOWN_ISSUED_CODE = 2035  # historical floor (run 18), NOT the current maximum M
MIN_KNOWN_RUN = 18
MAX_RUN = 1_049_999_000
MAX_CODE = 2_100_000_000
MAX_ID = 2**63 - 1
ABIS = {"arm32": "armeabi-v7a", "arm64": "arm64-v8a"}
LIBS = {"libapp.so", "libflutter.so", "libdartjni.so",
        "libdatastore_shared_counter.so", "libsqlite3.so", "libtrusttunnel_android.so"}
HEX40 = re.compile(r"[0-9a-f]{40}")
HEX64 = re.compile(r"[0-9a-f]{64}")
SEMVER = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
IDENTITY_KEYS = {"repository", "ref", "event", "workflow_id", "run_id", "run_number",
                 "run_attempt", "sha"}
MANIFEST_KEYS = {"schema", "stage", "identity", "version", "version_code", "inputs_sha256",
                 "common_payload_sha256", "files"}


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def exact_keys(obj, keys, context):
    require(isinstance(obj, dict) and set(obj) == keys,
            f"{context}: expected exactly {sorted(keys)}")


def number(value, lower, upper, context):
    # Reject bool, float, sign, whitespace, leading zero, and oversized text before arithmetic.
    if type(value) is str:
        require(len(value) <= len(str(upper)) and re.fullmatch(r"[1-9][0-9]*", value),
                f"{context}: expected canonical positive decimal")
        value = int(value)
    require(type(value) is int and lower <= value <= upper,
            f"{context}: expected integer in [{lower}, {upper}]")
    return value


def schema(obj, context):
    require(type(obj.get("schema")) is int and obj["schema"] == 1, f"{context}: unknown schema")


def hex_digest(value, pattern, context):
    require(isinstance(value, str) and pattern.fullmatch(value), f"{context}: invalid digest")
    return value


def version_name(value):
    require(isinstance(value, str) and SEMVER.fullmatch(value),
            "NAVQS_VERSION: expected strict MAJOR.MINOR.PATCH")
    return value


def code_for_run(run):
    r = number(run, 1, MAX_RUN, "run_number")
    return 2000 + 2 * r - 1


def known_max(value):
    # An explicit trustworthy M is mandatory, including the already confirmed historical floor.
    return number(value, MIN_KNOWN_ISSUED_CODE, MAX_CODE, "max_issued_code (M)")


def identity(value):
    exact_keys(value, IDENTITY_KEYS, "run identity")
    require(value["repository"] == REPOSITORY and value["ref"] == REF and value["event"] == "push",
            "run identity: wrong repository, ref or event")
    workflow = number(value["workflow_id"], 1, MAX_ID, "workflow_id")
    require(workflow == WORKFLOW_ID, "run identity: wrong release workflow_id")
    return {
        "repository": REPOSITORY, "ref": REF, "event": "push", "workflow_id": workflow,
        "run_id": number(value["run_id"], 1, MAX_ID, "run_id"),
        "run_number": number(value["run_number"], 1, MAX_RUN, "run_number"),
        "run_attempt": number(value["run_attempt"], 1, MAX_ID, "run_attempt"),
        "sha": hex_digest(value["sha"], HEX40, "source SHA"),
    }


def plan_for(ident, version, inputs, guard):
    ident = identity(ident)
    version = version_name(version)
    inputs = hex_digest(inputs, HEX64, "verified build inputs SHA-256")
    exact_keys(guard, {"schema", "max_issued_code", "latest_run", "highest_seen_run_number",
                       "highest_seen_run_id", "branch_head_sha", "previous_attempt"}, "trusted guard")
    schema(guard, "trusted guard")
    maximum = known_max(guard["max_issued_code"])
    code = code_for_run(ident["run_number"])
    require(code > maximum, f"new issuance blocked: versionCode {code} must exceed M={maximum}")
    latest = identity(guard["latest_run"])
    highest = number(guard["highest_seen_run_number"], MIN_KNOWN_RUN, MAX_RUN,
                     "highest_seen_run_number")
    highest_id = number(guard["highest_seen_run_id"], 1, MAX_ID, "highest_seen_run_id")
    require((latest["run_number"], latest["run_id"]) == (highest, highest_id),
            "run counter reset, conflicting run ID or stale latest-run observation")
    require(latest == ident, "stale or different run identity (including attempt)")
    require(hex_digest(guard["branch_head_sha"], HEX40, "current branch head") == ident["sha"],
            "stale source SHA: current branch head differs")
    previous = guard["previous_attempt"]
    if ident["run_attempt"] == 1:
        require(previous is None, "unexpected previous attempt for attempt 1")
    else:
        exact_keys(previous, {"identity", "version", "inputs_sha256"}, "previous attempt")
        old = identity(previous["identity"])
        require(old == (ident | {"run_attempt": ident["run_attempt"] - 1}),
                "retry: previous run/attempt/SHA differs")
        require(version_name(previous["version"]) == version and
                hex_digest(previous["inputs_sha256"], HEX64, "previous build inputs") == inputs,
                "retry: version or immutable build inputs changed")
    return {
        "identity": ident, "version": version, "version_code": code, "inputs_sha256": inputs,
        # No shell evaluation and no second ABI offset. Use this argv as one call.
        "flutter_argv": ["build", "apk", "--release", "--no-pub", "--split-per-abi",
                         "--target-platform", "android-arm,android-arm64",
                         "--android-project-arg=force-version-code-ignoring-abi=true",
                         "--build-name", version, "--build-number", str(code)],
        "flutter_env": {"ORG_GRADLE_PROJECT_unsignedControlBuild": "true"},
        "apk_outputs": {
            short: {"abi": abi, "flutter_output": f"build/app/outputs/flutter-apk/app-{abi}-release.apk",
                    "name": name}
            for short, name in expected_names(version).items() for abi in (ABIS[short],)
        },
    }


def no_duplicates(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"JSON duplicate key: {key}")
        result[key] = value
    return result


def regular(path):
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1,
            f"{path}: expected regular, non-linked file")
    return info


def read_json(path):
    regular(path)
    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=no_duplicates)


def read_pinned_json(path, expected_sha):
    regular(path)
    data = path.read_bytes()
    require(sha(data) == hex_digest(expected_sha, HEX64, "trusted manifest/receipt SHA-256"),
            f"{path}: trusted manifest/receipt SHA-256 mismatch")
    return json.loads(data.decode("utf-8"), object_pairs_hook=no_duplicates)


def canonical(obj):
    return json.dumps(obj, sort_keys=True, ensure_ascii=True, separators=(",", ":"), allow_nan=False).encode()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def file_hash(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def expected_names(version):
    version_name(version)
    return {short: f"TrustTunnel-NAVQS-{short}-{version}.apk" for short in ABIS}


def check_directory(directory, names, stage):
    require(stage in ("unsigned", "signed"), "unknown pair stage")
    require(directory.is_dir() and not directory.is_symlink() and
            directory.resolve() == directory.absolute(),
            f"{directory}: expected real pair directory without links or noncanonical components")
    actual = {p.name for p in directory.iterdir()}
    expected = set(names.values()) | ({"SHA256SUMS"} if stage == "signed" else set())
    require(actual == expected,
            f"{directory}: incomplete or extra pair entries; missing={sorted(expected-actual)}, extra={sorted(actual-expected)}")
    for name in sorted(expected):
        regular(directory / name)


def badging(path, build_tools, version, code, abi):
    props = (build_tools / "source.properties").read_text()
    require(re.search(r"(?m)^Pkg\.Revision\s*=\s*36\.0\.0\s*$", props),
            "expected Android Build Tools 36.0.0")
    result = subprocess.run([str((build_tools / "aapt").resolve()), "dump", "badging", str(path.resolve())],
                            capture_output=True, text=True, timeout=120)
    require(result.returncode == 0, f"{path.name}: aapt failed: {result.stderr.strip()}")
    packages = re.findall(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'(?: |$)",
                          result.stdout, re.MULTILINE)
    require(packages == [(PACKAGE, str(code), version)],
            f"{path.name}: aapt package/versionCode/versionName {packages}, expected {PACKAGE}/{code}/{version}")
    natives = re.findall(r"^native-code:\s*(.*?)\s*$", result.stdout, re.MULTILINE)
    require(natives == [f"'{abi}'"], f"{path.name}: aapt native-code {natives}, expected {abi}")


def signature_member(name):
    return re.fullmatch(r"META-INF/(?:MANIFEST\.MF|[A-Za-z0-9_-]+\.(?:SF|RSA|DSA|EC))",
                        name, flags=re.IGNORECASE) is not None


def payloads(path, abi, stage):
    """Hash every non-directory payload member; do not hash ZIP layout or signature metadata."""
    native_expected = {f"lib/{abi}/{name}" for name in LIBS}
    native_actual = set()
    seen, all_payload, common = set(), {}, {}
    with zipfile.ZipFile(path) as apk:
        for info in apk.infolist():
            name = info.filename
            require(name == info.orig_filename and "\\" not in name and
                    all(p not in ("", ".", "..") for p in name.removesuffix("/").split("/")),
                    f"{path.name}: unsafe ZIP member {name!r}")
            require(name not in seen, f"{path.name}: duplicate ZIP member {name}")
            seen.add(name)
            kind = stat.S_IFMT(info.external_attr >> 16)
            require(kind in (0, stat.S_IFDIR if info.is_dir() else stat.S_IFREG)
                    and not info.flag_bits & 1, f"{path.name}: non-regular/encrypted ZIP member {name}")
            if info.is_dir():
                require(not name.startswith("lib/") or name in {"lib/", f"lib/{abi}/"},
                        f"{path.name}: unexpected native directory {name}")
                continue
            if name == "lib" or name.startswith("lib/") or name.endswith(".so"):
                require(info.file_size > 0, f"{path.name}: empty native member {name}")
                native_actual.add(name)
            if name in {"AndroidManifest.xml", "classes.dex"}:
                require(info.file_size > 0, f"{path.name}: empty {name}")
            if signature_member(name):
                require(stage == "signed", f"{path.name}: signature member in unsigned stage: {name}")
                continue
            with apk.open(info) as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            all_payload[name] = digest
            if name not in native_expected:
                common[name] = digest
    require(native_actual == native_expected,
            f"{path.name}: foreign or incomplete native entries; missing={sorted(native_expected-native_actual)}, extra={sorted(native_actual-native_expected)}")
    require("AndroidManifest.xml" in common and "classes.dex" in common,
            f"{path.name}: manifest or classes.dex missing")
    return sha(canonical(all_payload)), common


def check_sums(directory, files):
    expected = {value["name"]: value["sha256"] for value in files.values()}
    observed = {}
    for line in (directory / "SHA256SUMS").read_text(encoding="ascii").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  ([A-Za-z0-9.-]+\.apk)", line)
        require(match and match[2] not in observed, "SHA256SUMS: invalid or duplicate line")
        observed[match[2]] = match[1]
    require(observed == expected, "SHA256SUMS: must match exactly the two APKs")


def pair_manifest(directory, stage, plan, build_tools):
    version, code = plan["version"], plan["version_code"]
    names = expected_names(version)
    check_directory(directory, names, stage)
    files, first_common = {}, None
    for short, abi in ABIS.items():
        path = directory / names[short]
        before = regular(path)
        # Compare actual version/ABI, not the filename or caller's declaration.
        digest = file_hash(path)
        badging(path, build_tools, version, code, abi)
        payload, common = payloads(path, abi, stage)
        after = regular(path)
        require((before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns) ==
                (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
                and file_hash(path) == digest, f"{path.name}: changed during verification")
        if first_common is None:
            first_common = common
        else:
            differing = sorted(k for k in set(first_common) | set(common) if first_common.get(k) != common.get(k))
            require(not differing, f"{path.name}: non-native APK payload differs between ABIs: {differing[:10]}")
        files[short] = {"name": names[short], "abi": abi, "bytes": before.st_size,
                        "sha256": digest, "payload_sha256": payload}
    if stage == "signed":
        check_sums(directory, files)
    return {"schema": 1, "stage": stage, "identity": plan["identity"], "version": version,
            "version_code": code, "inputs_sha256": plan["inputs_sha256"],
            "common_payload_sha256": sha(canonical(first_common)), "files": files}


def validate_manifest(value):
    exact_keys(value, MANIFEST_KEYS, "pair manifest")
    schema(value, "pair manifest")
    require(value["stage"] in ("unsigned", "signed"), "pair manifest: unexpected stage")
    ident = identity(value["identity"])
    require(canonical(ident) == canonical(value["identity"]), "pair manifest: noncanonical identity")
    version = version_name(value["version"])
    code = number(value["version_code"], 1, MAX_CODE, "manifest version_code")
    require(type(value["version_code"]) is int and code == code_for_run(ident["run_number"]),
            "pair manifest: version_code does not match run number")
    hex_digest(value["inputs_sha256"], HEX64, "manifest build inputs")
    hex_digest(value["common_payload_sha256"], HEX64, "manifest common payload")
    exact_keys(value["files"], set(ABIS), "manifest files")
    for short, abi in ABIS.items():
        file = value["files"][short]
        exact_keys(file, {"name", "abi", "bytes", "sha256", "payload_sha256"}, f"manifest {short}")
        require(file["name"] == expected_names(version)[short] and file["abi"] == abi,
                f"manifest {short}: wrong name or ABI")
        require(type(file["bytes"]) is int and file["bytes"] > 0, f"manifest {short}: invalid size")
        hex_digest(file["sha256"], HEX64, f"manifest {short} SHA-256")
        hex_digest(file["payload_sha256"], HEX64, f"manifest {short} payload SHA-256")
    return value


def check_manifest(expected, actual):
    validate_manifest(expected)
    validate_manifest(actual)
    for key in MANIFEST_KEYS - {"files"}:
        require(canonical(expected[key]) == canonical(actual[key]), f"pair manifest mismatch: {key}")
    for short, file in expected["files"].items():
        for key in file:
            require(canonical(file[key]) == canonical(actual["files"][short][key]),
                    f"{file['name']}: manifest mismatch: {key}")


def compare_payloads(unsigned, signed):
    # These manifests must first be verified against actual files with verify-new.
    validate_manifest(unsigned)
    validate_manifest(signed)
    require(unsigned["stage"] == "unsigned" and signed["stage"] == "signed", "wrong manifest stages")
    for key in ("identity", "version", "version_code", "inputs_sha256", "common_payload_sha256"):
        require(canonical(unsigned[key]) == canonical(signed[key]), f"unsigned/signed mismatch: {key}")
    for short in ABIS:
        require(unsigned["files"][short]["payload_sha256"] == signed["files"][short]["payload_sha256"],
                f"{short}: payload changed during signing")


def outside_pair(directory, path):
    require(not path.resolve().is_relative_to(directory.resolve()),
            f"{path}: identity/guard/receipt/manifest must be separate from APK directory")


def write_new_manifest(path, value):
    # Never overwrite an earlier manifest. A failure leaves no usable receipt.
    payload = canonical(value) + b"\n"
    try:
        stream = path.open("xb")
    except FileExistsError as error:
        raise ValueError(f"{path}: manifest already exists; verify it rather than overwrite") from error
    try:
        with stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
    except Exception:
        path.unlink(missing_ok=True)
        raise


def verify_retained(directory, receipt, expected_code, maximum, build_tools):
    """Only original retained bytes, never permission to sign or issue again."""
    validate_manifest(receipt)
    require(receipt["stage"] == "signed", "retained receipt must be for signed pair")
    code = number(expected_code, 1, MAX_CODE, "requested previously issued code")
    require(receipt["version_code"] == code and code <= known_max(maximum),
            "retained receipt does not match a known previously issued code")
    actual = pair_manifest(directory, "signed", receipt, build_tools)
    check_manifest(receipt, actual)
    return actual


def add_new_inputs(parser):
    parser.add_argument("--identity", type=Path, required=True, help="trusted current Actions identity JSON")
    parser.add_argument("--guard", type=Path, required=True, help="fresh trusted issuance guard JSON")
    parser.add_argument("--version", required=True, help="single NAVQS_VERSION value")
    parser.add_argument("--inputs-sha256", required=True, help="verified immutable build-input fingerprint")


def add_pair_inputs(parser):
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--build-tools", type=Path, required=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    subs = parser.add_subparsers(dest="command", required=True)
    add_new_inputs(subs.add_parser("plan"))
    for name in ("seal", "verify-new"):
        sub = subs.add_parser(name)
        add_new_inputs(sub)
        add_pair_inputs(sub)
        sub.add_argument("--stage", choices=("unsigned", "signed"), required=True)
        sub.add_argument("--manifest", type=Path, required=True)
        if name == "verify-new":
            sub.add_argument("--manifest-sha256", required=True,
                             help="expected manifest SHA-256 from independently trusted build output")
    sub = subs.add_parser("verify-retained")
    add_pair_inputs(sub)
    sub.add_argument("--receipt", type=Path, required=True, help="trusted previously issued signed receipt")
    sub.add_argument("--receipt-sha256", required=True, help="trusted digest recorded with the issued receipt")
    sub.add_argument("--expected-code", required=True)
    sub.add_argument("--max-issued-code", required=True)
    sub = subs.add_parser("compare-payload")
    sub.add_argument("--unsigned-manifest", type=Path, required=True)
    sub.add_argument("--unsigned-manifest-sha256", required=True)
    sub.add_argument("--signed-manifest", type=Path, required=True)
    sub.add_argument("--signed-manifest-sha256", required=True)
    args = parser.parse_args()
    try:
        if args.command == "compare-payload":
            compare_payloads(read_pinned_json(args.unsigned_manifest, args.unsigned_manifest_sha256),
                             read_pinned_json(args.signed_manifest, args.signed_manifest_sha256))
            print("Verified unchanged per-ABI unsigned/signed payloads")
        elif args.command == "verify-retained":
            outside_pair(args.directory, args.receipt)
            verify_retained(args.directory, read_pinned_json(args.receipt, args.receipt_sha256),
                            args.expected_code, args.max_issued_code, args.build_tools)
            print("Verified original retained signed pair only; not a new issuance")
        else:
            if args.command != "plan":
                for path in (args.identity, args.guard, args.manifest):
                    outside_pair(args.directory, path)
            plan = plan_for(read_json(args.identity), args.version, args.inputs_sha256, read_json(args.guard))
            if args.command == "plan":
                print(canonical(plan).decode())
            else:
                pinned = (read_pinned_json(args.manifest, args.manifest_sha256)
                          if args.command == "verify-new" else None)
                manifest = pair_manifest(args.directory, args.stage, plan, args.build_tools)
                if args.command == "seal":
                    write_new_manifest(args.manifest, manifest)
                    print(f"PAIR_MANIFEST_SHA256={file_hash(args.manifest)}")
                else:
                    check_manifest(pinned, manifest)
                print(f"Verified {args.stage} pair: version {plan['version']}, code {plan['version_code']}, "
                      f"run {plan['identity']['run_id']}, attempt {plan['identity']['run_attempt']}, "
                      f"source {plan['identity']['sha']}")
                for value in manifest["files"].values():
                    print(f"{value['sha256']}  {value['name']}")
    except (ValueError, OSError, TypeError, zipfile.BadZipFile, RuntimeError, subprocess.SubprocessError) as error:
        print(f"NAVQS version/pair: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
