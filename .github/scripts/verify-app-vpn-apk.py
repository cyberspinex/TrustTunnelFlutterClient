"""Check the App VPN adapter and the pinned native engine in the packaged APK."""

import hashlib
from pathlib import Path
import re
import struct
import sys
import zipfile


ENGINE_SHA256 = "4f5b50de041439b4dfb4064e4753d9299cf3c64b00ed82adf8da7b75c9ac962f"


def check_dex(dex):
    """Reject Os.link method references and report whether this DEX defines AppVpnStore."""
    if dex[:4] != b"dex\n":
        raise ValueError("Invalid DEX header")
    _, strings = struct.unpack_from("<II", dex, 0x38)
    _, types = struct.unpack_from("<II", dex, 0x40)
    method_count, methods = struct.unpack_from("<II", dex, 0x58)
    class_count, classes = struct.unpack_from("<II", dex, 0x60)

    def string_at(index):
        offset, = struct.unpack_from("<I", dex, strings + 4 * index)
        # Each DEX string starts with a ULEB128 length, then NUL-terminated MUTF-8.
        while dex[offset] & 0x80:
            offset += 1
        start = offset + 1
        return dex[start:dex.index(b"\0", start)]

    def type_name(index):
        descriptor, = struct.unpack_from("<I", dex, types + 4 * index)
        return string_at(descriptor)

    for index in range(method_count):
        owner, _, name = struct.unpack_from("<HHI", dex, methods + 8 * index)
        if type_name(owner) == b"Landroid/system/Os;" and string_at(name) == b"link":
            raise ValueError("APK references android.system.Os.link")

    for index in range(class_count):
        class_type, = struct.unpack_from("<I", dex, classes + 32 * index)
        if type_name(class_type) == b"Lcom/adguard/trusttunnel/AppVpnStore;":
            return True
    return False


def verify(apk_path):
    revision = Path("android/app-vpn-sdk.rev").read_text().strip()
    with zipfile.ZipFile(apk_path) as apk:
        if apk.read("assets/navqs-app-vpn-sdk-revision").decode().strip() != revision:
            raise ValueError("APK contains a different Android adapter revision")
        abis = {name.split("/")[1] for name in apk.namelist() if name.startswith("lib/") and name.endswith(".so")}
        if abis != {"arm64-v8a"}:
            raise ValueError(f"Unexpected APK native ABIs: {sorted(abis)}")
        engine = apk.read("lib/arm64-v8a/libtrusttunnel_android.so")
        if hashlib.sha256(engine).hexdigest() != ENGINE_SHA256:
            raise ValueError("ARM64 engine differs from NAVQS .31")
        has_store = False
        for name in apk.namelist():
            if re.fullmatch(r"classes[0-9]*\.dex", name):
                # Inspect every DEX even after finding the adapter.
                if check_dex(apk.read(name)):
                    has_store = True
        if not has_store:
            raise ValueError("APK does not define AppVpnStore")
    print(f"Verified ARM64 engine {ENGINE_SHA256} and App VPN adapter {revision}")


if __name__ == "__main__":
    verify(sys.argv[1])
