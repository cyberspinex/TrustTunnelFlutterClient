"""Temporary, exact-base modification of the original adapter preparation."""
from pathlib import Path
p = Path('.github/scripts/prepare-app-vpn-sdk.sh')
s = p.read_text()
old = '''mkdir -p "$work/jni/arm64-v8a"
jni="arm64-v8a/libtrusttunnel_android.so"
unzip -p "$work/base.aar" "jni/$jni" > "$work/jni/$jni"
test -s "$work/jni/$jni"'''
new = '''python3 "$GITHUB_WORKSPACE/controller/.github/scripts/navqs-arm32-diagnostics/collect.py" extract "$work/base.aar" "$work/jni"'''
assert s.count(old) == 1, 'Original extraction block differs from pinned B'
p.write_text(s.replace(old, new))
