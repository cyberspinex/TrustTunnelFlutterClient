#!/usr/bin/env bash
# Run preflight without the secret in a separate step, then sign with the secret.
# Both modes verify the same pinned unsigned pair using the trusted G3.3 helper.
set +x
set +a
set -euo pipefail
umask 077

die() { printf 'NAVQS signing: %s\n' "$*" >&2; exit 1; }
[[ $# == 9 ]] || die 'usage: preflight|sign INPUT_DIR OUTPUT_DIR IDENTITY GUARD VERSION INPUTS_SHA256 UNSIGNED_MANIFEST MANIFEST_SHA256'
mode=$1
case "$mode" in
  preflight) [[ ! -v CONTROL_SIGNING_PEM ]] || die 'preflight must not receive the signing secret' ;;
  sign) export -n CONTROL_SIGNING_PEM ;;
  *) die 'unknown mode' ;;
esac
input_dir=$2
output_dir=$3
identity=$4
guard=$5
version=$6
inputs_sha=$7
manifest=$8
manifest_sha=$9
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
helper="$script_dir/navqs-android-version.py"
sdk_tools="${ANDROID_HOME:?ANDROID_HOME is required}/build-tools/36.0.0"
# This pin is unchanged from the trusted signing revision S0.
expected_cert=17e7dd89e8323447136cc9439e2157f5efb6218b52848679d0a09c1f627c3454

work=''
stage=''
cleanup() {
  [[ -z "$stage" ]] || rm -rf -- "$stage"
  [[ -z "$work" ]] || rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/navqs-sign.XXXXXXXX")
work=$(realpath -- "$work")

# Reject alternate paths and links, then snapshot only the permitted bytes into
# a private directory. All later checks and signing use the snapshots, never
# the downloaded artifact paths. The expected hash is supplied independently.
python3 -I -B - "$helper" "$input_dir" "$output_dir" "$identity" "$guard" "$manifest" "$work" "$version" <<'PY'
import importlib.util
import os
from pathlib import Path
import shutil
import stat
import sys
import zipfile

helper, input_raw, output_raw, identity, guard, manifest, work, version = sys.argv[1:]
spec = importlib.util.spec_from_file_location("navqs_version", helper)
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)

def path(raw):
    p = Path(raw)
    v.require(raw and not any(ord(c) < 32 or ord(c) == 127 for c in raw)
              and str(p) == raw and not raw.startswith("//")
              and all(part not in (".", "..") for part in raw.split("/"))
              and p.resolve() == p.absolute(),
              f"{raw!r}: noncanonical path or symlink")
    return p.resolve()

def stamp(s):
    return s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns, s.st_nlink

def copy(src, dest):
    before = v.regular(src)
    fd = os.open(src, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as source:
        opened = os.fstat(source.fileno())
        v.require(stat.S_ISREG(opened.st_mode) and stamp(opened) == stamp(before),
                  f"{src}: changed before snapshot")
        with dest.open("xb") as target:
            shutil.copyfileobj(source, target)
        v.require(stamp(os.fstat(source.fileno())) == stamp(before)
                  and stamp(v.regular(src)) == stamp(before),
                  f"{src}: changed during snapshot")

try:
    inputs, output, private = path(input_raw), path(output_raw), Path(work)
    names = v.expected_names(version)
    v.check_directory(inputs, names, "unsigned")
    v.require(not os.path.lexists(output) and output.parent.is_dir()
              and not output.is_relative_to(inputs),
              "output must be absent, outside input, with an existing real parent")
    (private / "destination").write_text(str(output) + "\n")
    files = [path(raw) for raw in (identity, guard, manifest)]
    v.require(len(set(files)) == 3, "identity, guard and manifest must be distinct")
    for source in files:
        v.outside_pair(inputs, source)
        v.require(not source.is_relative_to(output), "metadata cannot be inside output")
    snapshots = private / "input"
    snapshots.mkdir()
    for name in names.values():
        dest = snapshots / name
        copy(inputs / name, dest)
        # G3.3 detects JAR signatures; additionally reject APK signing blocks
        # and the reserved JAR SIG-* entries before accepting unsigned input.
        with zipfile.ZipFile(dest) as apk, dest.open("rb") as raw:
            if apk.start_dir >= 16:
                raw.seek(apk.start_dir - 16)
                v.require(raw.read(16) != b"APK Sig Block 42", f"{name}: APK signing block present")
            v.require(not any(n.upper().startswith("META-INF/SIG-") for n in apk.namelist()),
                      f"{name}: signature member present")
    v.check_directory(inputs, names, "unsigned")
    for source, name in zip(files, ("identity.json", "guard.json", "unsigned.json")):
        copy(source, private / name)
except (ValueError, OSError, RuntimeError, zipfile.BadZipFile) as error:
    print(f"NAVQS signing input: {error}", file=sys.stderr)
    sys.exit(1)
PY

common_args=(--identity "$work/identity.json" --guard "$work/guard.json"
             --version "$version" --inputs-sha256 "$inputs_sha" --build-tools "$sdk_tools")
python3 -I -B "$helper" verify-new "${common_args[@]}" --directory "$work/input" \
  --stage unsigned --manifest "$work/unsigned.json" --manifest-sha256 "$manifest_sha"
if [[ "$mode" == preflight ]]; then
  printf '%s\n' 'NAVQS signing preflight passed (no signing secret)'
  exit 0
fi

# No external process before this point has received the secret. No output
# directory is created until both APKs and their payloads have been verified.
[[ -n "${CONTROL_SIGNING_PEM:-}" ]] || die 'signing secret missing after successful preflight'
key_dir="$work/key"
mkdir -- "$key_dir"
printf '%s\n' "$CONTROL_SIGNING_PEM" > "$key_dir/bundle.pem"
unset CONTROL_SIGNING_PEM
openssl x509 -in "$key_dir/bundle.pem" -outform DER -out "$key_dir/cert.der" \
  2>"$key_dir/openssl.log" || die 'could not extract signing certificate'
printf '%s  %s\n' "$expected_cert" "$key_dir/cert.der" | sha256sum --check --status \
  || die 'signing certificate differs from trusted S0 pin'
openssl pkcs8 -topk8 -nocrypt -passin pass: -in "$key_dir/bundle.pem" -outform DER -out "$key_dir/key.der" \
  2>"$key_dir/openssl.log" || die 'could not extract signing key'
rm -- "$key_dir/bundle.pem"

IFS= read -r output_dir < "$work/destination"
check_destination() {
  [[ $(realpath -m -- "$output_dir") == "$output_dir" &&
     -d "$(dirname -- "$output_dir")" && ! -e "$output_dir" && ! -L "$output_dir" ]] \
    || die 'output destination changed or already exists'
}
check_destination
# The staging directory resides on the destination filesystem, so publication
# is a single directory rename. Never overwrite an existing destination.
stage=$(mktemp -d "$(dirname -- "$output_dir")/.navqs-sign-output.XXXXXXXX")
names=("TrustTunnel-NAVQS-arm32-$version.apk" "TrustTunnel-NAVQS-arm64-$version.apk")
for name in "${names[@]}"; do
  output="$stage/$name"
  "$sdk_tools/zipalign" -f -P 16 4 "$work/input/$name" "$key_dir/aligned.apk"
  "$sdk_tools/apksigner" sign --key "$key_dir/key.der" --cert "$key_dir/cert.der" \
    --v2-signing-enabled true --v4-signing-enabled false --out "$output" "$key_dir/aligned.apk" \
    >"$key_dir/sign.log" 2>&1 || die "could not sign $name"
  "$sdk_tools/apksigner" verify --verbose --print-certs "$output" > "$key_dir/signature" 2>&1 \
    || die "signature verification failed: $name"
  [[ $(grep -c '^Number of signers:' "$key_dir/signature") == 1 ]] &&
    grep -Fxq 'Number of signers: 1' "$key_dir/signature" || die "not exactly one signer: $name"
  [[ $(grep -Ec '^Signer #[0-9]+ certificate SHA-256 digest:' "$key_dir/signature") == 1 ]] \
    || die "unexpected signer digest count: $name"
  grep -Fxq "Signer #1 certificate SHA-256 digest: $expected_cert" "$key_dir/signature" \
    || die "unexpected signer certificate: $name"
  grep -Fxq 'Verified using v2 scheme (APK Signature Scheme v2): true' "$key_dir/signature" \
    || die "v2 signature missing: $name"
  "$sdk_tools/zipalign" -c -P 16 4 "$output"
done
rm -rf -- "$key_dir"

(cd -- "$stage" && sha256sum -- "${names[@]}" > SHA256SUMS && sha256sum --check --strict SHA256SUMS)
signed_manifest="$work/signed.json"
python3 -I -B "$helper" seal "${common_args[@]}" --directory "$stage" \
  --stage signed --manifest "$signed_manifest"
signed_sha=$(sha256sum -- "$signed_manifest")
signed_sha=${signed_sha%% *}
python3 -I -B "$helper" compare-payload --unsigned-manifest "$work/unsigned.json" \
  --unsigned-manifest-sha256 "$manifest_sha" --signed-manifest "$signed_manifest" \
  --signed-manifest-sha256 "$signed_sha"
check_destination
mv -T -n -- "$stage" "$output_dir"
[[ ! -e "$stage" && ! -L "$stage" ]] || die 'destination appeared during signing; no output replaced'
stage=''
printf 'SIGNED_PAIR_MANIFEST_SHA256=%s\n' "$signed_sha"
printf '%s\n' 'NAVQS signed pair published'
