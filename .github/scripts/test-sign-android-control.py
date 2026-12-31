#!/usr/bin/env python3
"""Offline G3.4 tests: actual D1 unsigned APKs, Build Tools 36.0.0, ephemeral key.
No NAVQS key or release issuance. Run with --d1 ZIP --build-tools DIRECTORY.
Only a disposable test copy of the signer has its certificate pin replaced.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
S = HERE / "sign-android-control.sh"
H = HERE / "navqs-android-version.py"
spec = importlib.util.spec_from_file_location("version_tests", HERE / "test-navqs-android-version.py")
T = importlib.util.module_from_spec(spec)
spec.loader.exec_module(T)
PIN = "17e7dd89e8323447136cc9439e2157f5efb6218b52848679d0a09c1f627c3454"


def run(args, env=None):
    return subprocess.run(list(map(str, args)), env=env, capture_output=True, text=True, timeout=180)


def ok(result):
    assert result.returncode == 0, (result.returncode, result.stdout, result.stderr)
    return result.stdout


def sha(path):
    return T.V.file_hash(path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--d1", type=Path, required=True)
    parser.add_argument("--build-tools", type=Path, required=True)
    args = parser.parse_args()
    tools = args.build_tools.resolve()
    assert sha(args.d1) == T.D1_SHA, "unexpected D1 ZIP"
    # Never use a key inherited from a real environment.
    assert "CONTROL_SIGNING_PEM" not in os.environ, "remove production secret before tests"
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="navqs-g34-test-") as temp:
        p = Path(temp).resolve()
        runner, pair, testsrc = [p / n for n in ("runner", "unsigned", "testsrc")]
        for d in (runner, pair, testsrc):
            d.mkdir()
        names = T.V.expected_names(T.VERSION)
        with zipfile.ZipFile(args.d1) as archive:
            for short, abi in T.V.ABIS.items():
                target = pair / names[short]
                with archive.open(f"unsigned/app-{abi}-release.apk") as source, target.open("xb") as dest:
                    shutil.copyfileobj(source, dest)
                assert sha(target) == T.APK_SHA[short]
        current = T.ident()
        identity, guard, manifest = (p / n for n in ("identity.json", "guard.json", "unsigned.json"))
        identity.write_text(json.dumps(current))
        guard.write_text(json.dumps(T.guard(current)))
        common = ["--identity", identity, "--guard", guard, "--version", T.VERSION,
                  "--inputs-sha256", T.INPUTS, "--build-tools", tools]
        base = dict(os.environ, RUNNER_TEMP=str(runner), ANDROID_HOME=str(tools.parent.parent))
        ok(run([sys.executable, H, "seal", *common, "--directory", pair, "--stage", "unsigned",
                "--manifest", manifest], base))
        digest = sha(manifest)
        key, cert, der = (p / n for n in ("ephemeral.key", "ephemeral.pem", "ephemeral.der"))
        # A new disposable key for this process only. No output of PEM or key details.
        ok(run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                "-subj", "/CN=Disposable NAVQS G3.4 test/", "-keyout", key, "-out", cert], base))
        ok(run(["openssl", "x509", "-in", cert, "-outform", "DER", "-out", der], base))
        test_pin = sha(der)
        assert test_pin != PIN
        pem = key.read_text() + cert.read_text()
        key.unlink()
        cert.unlink()
        der.unlink()
        content = S.read_text()
        assert content.count(PIN) == 1
        test_signer = testsrc / S.name
        test_signer.write_text(content.replace(PIN, test_pin))
        shutil.copyfile(H, testsrc / H.name)
        assert sha(testsrc / H.name) == sha(H)
        out = p / "signed"

        def invoke(mode="preflight", *, signer=S, secret=False, directory=pair,
                   target=out, pin=digest, sdk=None, version=T.VERSION, trace=False):
            env = dict(base)
            if secret:
                env["CONTROL_SIGNING_PEM"] = pem
            if sdk:
                env["ANDROID_HOME"] = str(sdk)
            cmd = ["bash", *(["-x"] if trace else []), signer, mode, directory, target,
                   identity, guard, version, T.INPUTS, manifest, pin]
            r = run(cmd, env)
            assert "BEGIN PRIVATE KEY" not in r.stdout + r.stderr
            assert "BEGIN CERTIFICATE" not in r.stdout + r.stderr
            assert not list(runner.iterdir()), "private work directory leaked"
            assert not list(p.glob(".navqs-sign-output.*")), "staging directory leaked"
            return r

        def rejected(label, reason, **kwargs):
            result = invoke(**kwargs)
            assert result.returncode != 0, label
            assert reason in result.stderr, (label, result.stdout, result.stderr)
            assert not out.exists(), "partial output exposed"
            print(f"PASS rejection / cleanup: {label}", flush=True)

        ok(invoke())
        assert not out.exists()
        print("PASS keyless preflight with genuine D1 pair", flush=True)
        rejected("secret in preflight", "must not receive", secret=True)
        rejected("wrong pinned manifest", "SHA-256 mismatch", pin="0"*64, mode="sign")
        rejected("valid pair without secret", "secret missing after successful preflight", mode="sign")
        rejected("incorrect version", "incomplete or extra", version="0.4.2", mode="sign")
        rejected("noncanonical path", "noncanonical path", directory=str(pair)+"/../unsigned", mode="sign")
        rejected("repeated path separator", "noncanonical path", directory=str(pair.parent)+"//unsigned", mode="sign")
        outlink = p / "linked-output"
        outlink.symlink_to(p / "absent")
        rejected("dangling destination link", "noncanonical path or symlink", target=outlink, mode="sign")
        assert outlink.is_symlink() and not (p/"absent").exists()
        outlink.unlink()
        link = p / "linked-directory"
        link.symlink_to(pair, target_is_directory=True)
        rejected("symlink directory", "noncanonical path or symlink", directory=link, mode="sign")
        link.unlink()
        a32 = pair / names["arm32"]
        a64 = pair / names["arm64"]
        backup = p / "saved"
        a32.rename(backup)
        rejected("missing ARM32", "incomplete or extra", mode="sign")
        a32.symlink_to(backup)
        rejected("symlink input", "non-linked file", mode="sign")
        a32.unlink()
        os.link(backup, a32)
        rejected("hardlinked input", "non-linked file", mode="sign")
        a32.unlink()
        backup.rename(a32)
        extra = pair / "extra.apk"
        shutil.copyfile(a32, extra)
        rejected("extra APK", "incomplete or extra", mode="sign")
        extra.unlink()
        (pair / "extra-dir").mkdir()
        rejected("extra directory", "incomplete or extra", mode="sign")
        (pair / "extra-dir").rmdir()
        a32.rename(backup)
        shutil.copyfile(a64, a32)
        rejected("wrong or duplicate ABI", "native-code", mode="sign")
        a32.unlink()
        backup.rename(a32)
        # A same-version payload changed after the trusted manifest was sealed.
        a32.rename(backup)
        shutil.copyfile(backup, a32)
        with zipfile.ZipFile(a32, "a") as z:
            z.writestr("assets/g34-substitution.bin", b"untrusted")
        rejected("changed APK", "non-native APK payload differs", mode="sign")
        a32.unlink()
        backup.rename(a32)
        rejected("permanent S0 pin rejects disposable certificate", "differs from trusted S0 pin",
                 mode="sign", secret=True, trace=True)
        # In a disposable SDK facade, retain real aapt/zipalign and invoke
        # real apksigner except for explicit failure injection. All child
        # apksigner calls also verify the secret is not exported.
        sdk = p / "fake-sdk"
        bt = sdk / "build-tools/36.0.0"
        bt.mkdir(parents=True)
        (bt / "source.properties").symlink_to(tools / "source.properties")
        for name in ("aapt", "zipalign"):
            tool = bt / name
            tool.write_text("#!/usr/bin/env python3\nimport os,sys\n"
                            "assert 'CONTROL_SIGNING_PEM' not in os.environ\n"
                            f"real={str(tools / name)!r}\nos.execv(real,[real,*sys.argv[1:]])\n")
            tool.chmod(0o700)
        wrapper = bt / "apksigner"
        real = str(tools / "apksigner")
        def wrap(code):
            wrapper.write_text("#!/usr/bin/env python3\nimport os,sys,subprocess\n"
                               "assert 'CONTROL_SIGNING_PEM' not in os.environ\n"
                               f"real={real!r}\na=sys.argv[1:]\n" + code)
            wrapper.chmod(0o700)
        wrap("if a[0]=='sign' and 'arm64' in a[a.index('--out')+1]:\n"
             "    sys.exit(43)\nos.execv(real,[real,*a])\n")
        rejected("real ARM32 signed but ARM64 signing fails", "could not sign TrustTunnel-NAVQS-arm64",
                 mode="sign", signer=test_signer, secret=True, sdk=sdk)
        for label, old, new, reason in (
            ("incorrect verified certificate", f"Signer #1 certificate SHA-256 digest: {test_pin}",
             "Signer #1 certificate SHA-256 digest: " + "0"*64, "unexpected signer certificate"),
            ("multiple signers", "Number of signers: 1", "Number of signers: 2", "not exactly one signer"),
            ("v2 missing", "Verified using v2 scheme (APK Signature Scheme v2): true",
             "Verified using v2 scheme (APK Signature Scheme v2): false", "v2 signature missing"),
        ):
            wrap("if a[0]=='verify':\n"
                 "    r=subprocess.run([real,*a],capture_output=True,text=True)\n"
                 f"    print(r.stdout.replace({old!r},{new!r}),end='')\n"
                 "    print(r.stderr,end='',file=sys.stderr)\n    sys.exit(r.returncode)\n"
                 "os.execv(real,[real,*a])\n")
            rejected(label, reason, mode="sign", signer=test_signer, secret=True, sdk=sdk)
        # Full success uses actual Build Tools and the test certificate only.
        log = ok(invoke(mode="sign", signer=test_signer, secret=True, trace=True))
        assert set(x.name for x in out.iterdir()) == set(names.values()) | {"SHA256SUMS"}
        for n in names.values():
            verify = ok(run([tools / "apksigner", "verify", "--verbose", "--print-certs", out / n], base))
            assert f"Signer #1 certificate SHA-256 digest: {test_pin}" in verify
            assert "Number of signers: 1" in verify
            assert "Verified using v2 scheme (APK Signature Scheme v2): true" in verify
            ok(run([tools / "zipalign", "-c", "-P", "16", "4", out / n], base))
        T.V.check_sums(out, {s: {"name": n, "sha256": sha(out / n)} for s, n in names.items()})
        signed = p / "signed.json"
        ok(run([sys.executable, H, "seal", *common, "--directory", out, "--stage", "signed",
                "--manifest", signed], base))
        assert f"SIGNED_PAIR_MANIFEST_SHA256={sha(signed)}" in log
        T.V.compare_payloads(json.loads(manifest.read_text()), json.loads(signed.read_text()))
        print("PASS actual signing / v2 / one signer / alignment / SHA256SUMS / unchanged payloads for both ABIs", flush=True)
        print("PASS injected SDK wrappers observed no secret in aapt, zipalign or apksigner environment", flush=True)
        original = {f.name: sha(f) for f in out.iterdir()}
        r = invoke(mode="sign", signer=test_signer, secret=True)
        assert r.returncode != 0 and "output must be absent" in r.stderr
        assert original == {f.name: sha(f) for f in out.iterdir()}
        print("PASS existing output preserved; no overwrite", flush=True)
        # Even with a new pinned manifest not available to the attacker, a
        # genuinely signed APK is rejected explicitly as an unsigned input.
        (out / "SHA256SUMS").unlink()
        rejected_result = invoke(directory=out, target=p/"other")
        assert rejected_result.returncode != 0 and "APK signing block present" in rejected_result.stderr
        print("PASS already signed APK rejected before key access", flush=True)
    print("G3.4 TESTS PASSED; disposable key and signed APKs removed; no release issuance", flush=True)


if __name__ == "__main__":
    main()
