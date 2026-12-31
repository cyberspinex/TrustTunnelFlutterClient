"""Verify one NAVQS APK against its explicitly selected ARM ABI and D1 constraints.

Static gates, not a substitute for Android runtime/JNI/FFI and traffic tests.
Use the pinned Android NDK r29 and build-tools 36.0.0 from the build environment.
"""
import argparse
from collections import defaultdict
from dataclasses import dataclass, field
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile
import zlib


ABI = {
    # ELF class, machine, NDK triple, engine SHA-256, SQLite original SHA-256,
    # Flutter ELF SHA-256 with the D1-approved weak import guards.
    "armeabi-v7a": (1, 40, "arm-linux-androideabi",
                    "4c9d7ebefffce9d947f35fbc57a205435788509b0f6942432a3a20a7e7e32906",
                    "a42fa9d0f5c006d30b000d4904bc497705191c5d7330b178618546004295bb49",
                    "8894d811f896ea4cd5d9eb18a169badea8954f76f5988b05e7172eec1991814a"),
    "arm64-v8a": (2, 183, "aarch64-linux-android",
                  "4f5b50de041439b4dfb4064e4753d9299cf3c64b00ed82adf8da7b75c9ac962f",
                  "0c2d3bfc8c87abceb21ed72a4bb49964121c5fe1a8ef3848d83ba907d01b6161",
                  "30aafee9297a7cd3547449efdc72dd0e55d177d82a54c85f473919e20f2a760b"),
}
LIBS = {"libapp.so", "libflutter.so", "libdartjni.so", "libdatastore_shared_counter.so",
        "libsqlite3.so", "libtrusttunnel_android.so"}
ENGINE = "libtrusttunnel_android.so"
SQLITE = "libsqlite3.so"
PACKAGE = "com.adguard.trusttunnel.control"
MAIN = "com.adguard.trusttunnel.MainActivity"
REVISION = "assets/navqs-app-vpn-sdk-revision"
ASSET_MANIFEST = "assets/flutter_assets/NativeAssetsManifest.json"
PAGE = 16384
DATASTORE_SHA256 = {
    # D1 proved that these bytes match the resolved AndroidX DataStore 1.1.7 AAR.
    "armeabi-v7a": "716c5d8d2cac8ca0edf65da8f139c7886b726ac79d542a14edeb94994ba6d3dc",
    "arm64-v8a": "d3e48717c9aa147e0ab21063ba0e8e0211cabf8bf40b222640829519edbf58e1",
}
# These absent weak imports were investigated in D1 (conditional BoringSSL hooks,
# SDK check/fallback for close_range, and core DNS/syscall/fallback wrappers).
# Approval is tied to the exact ELF bytes, ABI, symbol, binding, type and API.
HOOKS = {"OPENSSL_memory_alloc", "OPENSSL_memory_free", "OPENSSL_memory_get_size"}
WEAK_CORE_26 = {"getrandom", "android_res_nsend", "android_res_nresult", "android_res_cancel"}
BINDINGS = {"GLOBAL", "WEAK", "UNIQUE"}
PERMISSIONS = {
    "android.permission.WRITE_EXTERNAL_STORAGE": 28,
    **{p: None for p in (
        "android.permission.QUERY_ALL_PACKAGES", "android.permission.INTERNET",
        "android.permission.FOREGROUND_SERVICE", "android.permission.FOREGROUND_SERVICE_SYSTEM_EXEMPTED",
        "android.permission.ACCESS_NETWORK_STATE", "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
        PACKAGE + ".DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION",
    )},
}


def require(condition, context, reason):
    if not condition:
        raise ValueError(f"{context}: {reason}")


def sha(data):
    return hashlib.sha256(data).hexdigest()


def run(*args):
    result = subprocess.run([str(x) for x in args], capture_output=True, text=True,
                            env={**os.environ, "LC_ALL": "C"}, timeout=120)
    # readelf warnings, including malformed ELF tables, are not a successful check.
    if result.returncode or (str(args[0]) == "readelf" and result.stderr.strip()):
        raise ValueError(f"{args[0]} {args[-1]}: {result.stderr.strip() or result.stdout.strip()}")
    return result.stdout


def entries(archive):
    result = {}
    for info in archive.infolist():
        name = info.filename
        require(info.orig_filename == name and "\\" not in name and
                all(x not in ("", ".", "..") for x in name.removesuffix("/").split("/")),
                name, "unsafe ZIP entry")
        require(name not in result, name, "duplicate ZIP entry")
        kind = stat.S_IFMT(info.external_attr >> 16)
        require(kind in (0, stat.S_IFDIR if info.is_dir() else stat.S_IFREG),
                name, "unexpected ZIP entry type")
        require(not info.flag_bits & 1, name, "encrypted ZIP entry")
        result[name] = info
    return result


def nonempty(archive, files, name):
    info = files.get(name)
    require(info is not None and not info.is_dir() and info.file_size > 0,
            name, "missing or empty ZIP member")
    return archive.read(info)


def native_entries(files, abi):
    expected = {f"lib/{abi}/{name}" for name in LIBS}
    allowed_dirs = {"lib/", f"lib/{abi}/"}
    actual = {name for name in files if name == "lib" or name.startswith("lib/")}
    # Also reject disguised extra libraries outside the normal native directory.
    actual.update(name for name in files if name.endswith(".so"))
    extra = actual - expected - allowed_dirs
    require(not extra, "APK", f"unexpected native entries for {abi}: {sorted(extra)}")
    missing = expected - actual
    require(not missing, "APK", f"missing native entries for {abi}: {sorted(missing)}")
    return expected


def zip_offset(apk_path, info):
    with apk_path.open("rb") as stream:
        stream.seek(info.header_offset)
        header = stream.read(30)
    require(len(header) == 30 and header[:4] == b"PK\x03\x04", info.filename,
            "invalid ZIP local file header")
    flags, method = struct.unpack_from("<HH", header, 6)
    require(flags == info.flag_bits and method == info.compress_type, info.filename,
            "local and central ZIP headers disagree")
    lengths = struct.unpack_from("<HH", header, 26)
    return info.header_offset + 30 + sum(lengths)


def elf_header(data, abi, context):
    elf_class, machine, *_ = ABI[abi]
    size = 52 if elf_class == 1 else 64
    require(len(data) >= size and data[:7] == b"\x7fELF" + bytes((elf_class, 1, 1)),
            context, f"expected little-endian ELF{32 if elf_class == 1 else 64} for {abi}")
    typ, actual_machine, version = struct.unpack_from("<HHI", data, 16)
    require((typ, actual_machine, version) == (3, machine, 1), context,
            f"expected ET_DYN/e_machine={machine}/EV_CURRENT, got {typ}/{actual_machine}/{version}")
    if elf_class == 1:
        phoff, = struct.unpack_from("<I", data, 28)
        flags, ehsize, phentsize, phnum = struct.unpack_from("<IHHH", data, 36)
        require(flags >> 24 == 5 and not flags & 0x400, context, "expected Android ARM EABI5 (soft-float ABI)")
        phformat = "<IIIIIIII"
    else:
        phoff, = struct.unpack_from("<Q", data, 32)
        ehsize, phentsize, phnum = struct.unpack_from("<HHH", data, 52)
        phformat = "<IIQQQQQQ"
    require(ehsize == size and phentsize == struct.calcsize(phformat) and phnum > 0 and
            phoff >= size and phoff + phentsize * phnum <= len(data),
            context, "invalid ELF program-header table")
    loads, dynamic, executable = [], 0, False
    minimum = PAGE if elf_class == 2 else 4096
    for i in range(phnum):
        fields = struct.unpack_from(phformat, data, phoff + i * phentsize)
        if elf_class == 1:
            kind, offset, vaddr, _, filesz, memsz, flags, align = fields
        else:
            kind, flags, offset, vaddr, _, filesz, memsz, align = fields
        require(offset + filesz <= len(data), context, f"ELF segment {i} outside file")
        if kind == 2:
            dynamic += 1
        if kind != 1:
            continue
        require(filesz <= memsz and align >= minimum and (align & (align - 1)) == 0 and
                offset % align == vaddr % align,
                context, f"PT_LOAD[{i}] invalid sizes or alignment {align}; need >= {minimum}")
        loads.append(align)
        executable |= bool(flags & 1 and filesz)
    require(loads and executable and dynamic == 1, context,
            "missing executable PT_LOAD or invalid PT_DYNAMIC count")
    return loads


def android_metadata(path, abi, name):
    notes = run("readelf", "-nW", path)
    # GNU readelf displays the Android NT_VERSION descriptor as little-endian bytes.
    ids = re.findall(r"^\s*Android\s+.*?description data:\s*((?:[0-9a-fA-F]{2}\s*)+)$",
                     notes, re.MULTILINE)
    require(len(ids) == len(re.findall(r"^\s*Android\s+0x", notes, re.MULTILINE)),
            name, "unreadable Android ELF note")
    values = []
    for value in ids:
        desc = bytes.fromhex(value)
        require(len(desc) >= 4, name, "truncated Android ELF note")
        api = int.from_bytes(desc[:4], "little")
        require(0 < api <= 26, name, f"Android ELF note requires API {api}, minimum supported 26")
        values.append(api)
    # Missing note is not a failure; Android AOT has no such note.
    if abi == "armeabi-v7a":
        attrs = run("readelf", "-AW", path)
        cpu = re.findall(r"Tag_CPU_arch:\s*(\S+)", attrs)
        require(all(x == "v7" for x in cpu) and (cpu or name == "libapp.so"),
                name, f"expected ARMv7 attributes, got {cpu}")
        neon = re.findall(r"Tag_Advanced_SIMD_arch:\s*(\S+)", attrs)
        # ARMv7 NEON is the agreed device requirement; absence is fine for code
        # not using it, but a different/higher required SIMD generation isn't.
        require(all(x == "NEONv1" for x in neon), name, f"unexpected ARM SIMD requirement: {neon}")
    return values


@dataclass
class Symbol:
    name: str
    version: str
    default: bool
    index: int | None
    typ: str
    bind: str
    visibility: str
    ndx: str


@dataclass
class Library:
    name: str
    digest: str
    needed: list
    symbols: list
    refs: dict
    exports: dict


def dynamic_symbols(path):
    output = run("readelf", "--dyn-syms", "-W", path)
    count = re.search(r"Symbol table '\.dynsym' contains (\d+) entr", output)
    require(count, path.name, "missing or unreadable dynamic symbol table")
    rows = []
    for line in output.splitlines():
        match = re.match(r"^\s*(\d+):\s+[0-9a-fA-F]+\s+(?:0x[0-9a-fA-F]+|\d+)\s+"
                         r"(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s*(.*?)\s*$", line)
        if not match:
            continue
        num, typ, bind, vis, ndx, value = match.groups()
        require(int(num) == len(rows), path.name, "nonsequential dynamic symbol table")
        idx = re.search(r" \((\d+)\)$", value)
        index = int(idx[1]) if idx else None
        if idx:
            value = value[:idx.start()]
        name, _, version = value.partition("@")
        rows.append(Symbol(name, version.lstrip("@"), version.startswith("@"),
                           index, typ, bind, vis, ndx))
    require(len(rows) == int(count[1]), path.name, "incomplete dynamic symbol table")
    return rows


def version_refs(path):
    output = run("readelf", "-VW", path)
    refs, provider = {}, None
    for line in output.splitlines():
        file = re.search(r"File: (\S+)\s+Cnt:", line)
        if file:
            provider = file[1]
        entry = re.search(r"Name: (\S+)\s+Flags:.*?Version: (\d+)", line)
        if entry:
            key = int(entry[2])
            require(provider and key not in refs, path.name, "invalid version-need entry")
            refs[key] = (provider, entry[1])
    return refs


def inspect_library(path, digest="", *, local=False):
    symbols = dynamic_symbols(path)
    exports = defaultdict(list)
    for symbol in symbols:
        if symbol.name and symbol.ndx not in ("UND", "ABS") and symbol.bind in BINDINGS and \
                symbol.visibility in ("DEFAULT", "PROTECTED"):
            exports[symbol.name].append(symbol)
    dynamic = run("readelf", "-dW", path)
    needed = re.findall(r"\(NEEDED\).*?\[(.*?)\]", dynamic)
    if local:
        require("Dynamic section" in dynamic and len(needed) == dynamic.count("(NEEDED)"),
                path.name, "malformed dynamic section")
        # D1's pinned SQLite uses RUNPATH=$ORIGIN, i.e. its own packaged directory.
        # Its exact source/strip lineage is checked separately.
        paths = re.findall(r"\((RPATH|RUNPATH)\).*?\[(.*?)\]", dynamic)
        require(not paths or (path.name == SQLITE and paths == [("RUNPATH", "$ORIGIN")]),
                path.name, f"unexpected RPATH/RUNPATH: {paths}")
        sonames = re.findall(r"\(SONAME\).*?\[(.*?)\]", dynamic)
        require(not sonames or sonames == [path.name], path.name, f"unexpected SONAME {sonames}")
    require(len(set(needed)) == len(needed) and all(re.fullmatch(r"[A-Za-z0-9_.+-]+\.so", n)
                                                    for n in needed),
            path.name, f"invalid DT_NEEDED entries {needed}")
    return Library(path.name, digest, needed, symbols, version_refs(path) if local else {}, exports)


def compatible(symbol, candidate):
    version_ok = ((not symbol.version and (not candidate.version or candidate.default)) or
                  (symbol.version and symbol.version == candidate.version))
    type_ok = (symbol.typ == candidate.typ or "NOTYPE" in (symbol.typ, candidate.typ) or
               {symbol.typ, candidate.typ} <= {"FUNC", "IFUNC"})
    return version_ok and type_ok


def approved_weak(lib, symbol, abi, api):
    if (symbol.bind != "WEAK" or symbol.typ != "NOTYPE" or
            symbol.visibility != "DEFAULT" or symbol.version):
        return False
    if lib.name == "libflutter.so" and lib.digest == ABI[abi][5]:
        return symbol.name in HOOKS | {"close_range"}
    if lib.name == ENGINE and lib.digest == ABI[abi][3]:
        return symbol.name in HOOKS | {"copy_file_range"} | (WEAK_CORE_26 if api == 26 else set())
    return False


def verify_imports(local, abi, ndk):
    _, _, triple, *_ = ABI[abi]
    public = json.loads((ndk / "meta/system_libs.json").read_text())
    sysroot = ndk / "toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib" / triple
    for api in (26, 29):
        cached = {}
        require((sysroot / str(api)).is_dir(), f"NDK {abi}", f"missing API {api} sysroot")
        for lib in local.values():
            context = f"{lib.name} [{abi}, API {api}]"
            providers = {}
            pending = list(lib.needed)
            while pending:
                name = pending.pop()
                if name in providers:
                    continue
                if name in local:
                    provider = local[name]
                    pending.extend(provider.needed)
                else:
                    path = sysroot / str(api) / name
                    require(name in public and int(public[name]) <= api and path.is_file(),
                            context, f"DT_NEEDED {name} has no public system or packaged provider")
                    if name not in cached:
                        # Stubs need not include their implementation-internal transitive dependencies
                        # or satisfy the real shared-library page-alignment requirements.
                        with path.open("rb") as stream:
                            header = stream.read(24)
                        elf_class, machine, *_ = ABI[abi]
                        require(len(header) == 24 and header[:7] == b"\x7fELF" + bytes((elf_class, 1, 1))
                                and struct.unpack_from("<HHI", header, 16) == (3, machine, 1),
                                path, f"invalid NDK stub ELF for {abi}")
                        cached[name] = inspect_library(path)
                    provider = cached[name]
                providers[name] = provider
            counts = {"strong": 0, "weak": 0, "approved_missing_weak": 0}
            for symbol in lib.symbols:
                if not symbol.name or symbol.ndx != "UND":
                    continue
                require(symbol.bind in BINDINGS, context,
                        f"unexpected undefined binding {symbol.bind} for {symbol.name}")
                target = None
                if symbol.version:
                    ref = lib.refs.get(symbol.index)
                    require(ref and ref[1] == symbol.version and ref[0] in providers,
                            context, f"invalid version/provider for {symbol.name}@{symbol.version}")
                    target = ref[0]
                found = any(compatible(symbol, candidate)
                            for name, provider in providers.items() if not target or target == name
                            for candidate in provider.exports.get(symbol.name, []))
                if found:
                    counts["weak" if symbol.bind == "WEAK" else "strong"] += 1
                elif approved_weak(lib, symbol, abi, api):
                    counts["approved_missing_weak"] += 1
                    print(f"{context}: D1-approved conditional weak import {symbol.name} absent")
                else:
                    raise ValueError(f"{context}: unresolved {symbol.bind} import {symbol.name}"
                                     f"{'@' + symbol.version if symbol.version else ''}"
                                     f"{' from ' + target if target else ''}")
            print(f"{context}: DT_NEEDED={lib.needed}; imports {counts}")


def check_dex(dex):
    """Reject Os.link method references in every DEX; return whether AppVpnStore is defined."""
    require(len(dex) >= 0x70 and re.fullmatch(rb"dex\n(?:035|037|038|039|040)\0", dex[:8]),
            "DEX", "invalid/unsupported header")
    file_size, header_size, endian = struct.unpack_from("<III", dex, 32)
    require((file_size, header_size, endian) == (len(dex), 0x70, 0x12345678),
            "DEX", "invalid size, header size or byte order")
    require(dex[12:32] == hashlib.sha1(dex[32:]).digest() and
            struct.unpack_from("<I", dex, 8)[0] == zlib.adler32(dex[12:]),
            "DEX", "invalid signature/checksum")
    def table(offset, width):
        count, start = struct.unpack_from("<II", dex, offset)
        require((count == 0 and start == 0) or
                (count > 0 and start >= header_size and start % 4 == 0 and
                 start + count * width <= len(dex)), "DEX", f"invalid table at {offset:#x}")
        return count, start
    string_count, strings = table(0x38, 4)
    type_count, types = table(0x40, 4)
    method_count, methods = table(0x58, 8)
    class_count, classes = table(0x60, 32)
    def string_at(index):
        require(index < string_count, "DEX", "invalid string index")
        offset, = struct.unpack_from("<I", dex, strings + 4 * index)
        require(header_size <= offset < len(dex), "DEX", "invalid string data offset")
        for _ in range(5):
            require(offset < len(dex), "DEX", "truncated string ULEB128")
            byte = dex[offset]
            offset += 1
            if not byte & 0x80:
                break
        else:
            raise ValueError("DEX: invalid string ULEB128")
        end = dex.find(b"\0", offset)
        require(end >= offset, "DEX", "unterminated string data")
        return dex[offset:end]
    def type_name(index):
        require(index < type_count, "DEX", "invalid type index")
        return string_at(struct.unpack_from("<I", dex, types + 4 * index)[0])
    for i in range(method_count):
        owner, _, name = struct.unpack_from("<HHI", dex, methods + 8 * i)
        if type_name(owner) == b"Landroid/system/Os;" and string_at(name) == b"link":
            raise ValueError("DEX references android.system.Os.link")
    return any(type_name(struct.unpack_from("<I", dex, classes + 32 * i)[0]) ==
               b"Lcom/adguard/trusttunnel/AppVpnStore;" for i in range(class_count))


@dataclass
class Node:
    name: str
    attrs: dict = field(default_factory=dict)
    children: list = field(default_factory=list)

    def nodes(self, name):
        return [n for n in self.children if n.name == name]

    def attr(self, name):
        return self.attrs.get("android:" + name)


def manifest_tree(text):
    """Parse the pinned aapt xmltree format, preserving parent/child associations."""
    root, stack = None, []
    for line in text.splitlines():
        if line.lstrip().startswith("N:"):
            continue
        element = re.fullmatch(r"( *)E: ([^ ]+) \(line=\d+\)", line)
        if element:
            indent, name = len(element[1]), element[2]
            while stack and stack[-1][0] >= indent:
                stack.pop()
            node = Node(name)
            if stack:
                stack[-1][1].children.append(node)
            else:
                require(root is None, "AndroidManifest.xml", "multiple root elements")
                root = node
            stack.append((indent, node))
            continue
        attr = re.fullmatch(r"( *)A: ([^=( ]+)(?:\(0x[0-9a-fA-F]+\))?=(.*)", line)
        if attr:
            require(stack and len(attr[1]) > stack[-1][0],
                    "AndroidManifest.xml", "attribute without element")
            name, value = attr[2], attr[3]
            typed = re.fullmatch(r"\(type 0x[0-9a-fA-F]+\)0x([0-9a-fA-F]+)", value)
            if typed:
                value = int(typed[1], 16)
            elif value.startswith('"'):
                match = re.match(r'^"([^"]*)"', value)
                require(match, "AndroidManifest.xml", f"unreadable attribute {name}")
                value = match[1]
            node = stack[-1][1]
            require(name not in node.attrs, "AndroidManifest.xml", f"duplicate attribute {name}")
            node.attrs[name] = value
        elif line.strip():
            raise ValueError(f"AndroidManifest.xml: unreadable aapt xmltree line: {line}")
    require(root and root.name == "manifest", "AndroidManifest.xml", "missing manifest root")
    return root


def only(nodes, context):
    require(len(nodes) == 1, "AndroidManifest.xml", f"expected exactly one {context}")
    return nodes[0]


def names(node, children):
    return {n.attr("name") for n in node.nodes(children)}


def verify_manifest_tree(root):
    context = "AndroidManifest.xml"
    require(root.attrs.get("package") == PACKAGE and root.attr("compileSdkVersion") == 36,
            context, "unexpected package or compileSdk (expected 36)")
    sdk = only(root.nodes("uses-sdk"), "uses-sdk")
    require((sdk.attr("minSdkVersion"), sdk.attr("targetSdkVersion")) == (26, 36),
            context, "expected minSdk 26 and targetSdk 36")
    permissions = {}
    for p in root.children:
        if p.name.startswith("uses-permission"):
            require(p.name == "uses-permission" and p.attr("name") not in permissions,
                    context, f"unexpected/duplicate permission {p.name}: {p.attr('name')}")
            permissions[p.attr("name")] = p.attr("maxSdkVersion")
    require(permissions == PERMISSIONS, context,
            f"permission set or maxSdk changed: {permissions}")
    features = root.nodes("uses-feature")
    require({n.attr("name") for n in features} == {"android.software.leanback", "android.hardware.touchscreen"}
            and len(features) == 2 and all(n.attr("required") == 0 for n in features),
            context, "expected only optional leanback and touchscreen features")
    app = only(root.nodes("application"), "application")
    require(app.attr("label") == "TrustTunnel NAVQS" and app.attr("extractNativeLibs") == 0,
            context, "unexpected application label or extractNativeLibs")
    banner = app.attr("banner")
    require(isinstance(banner, str) and re.fullmatch(r"@0x[0-9a-fA-F]+", banner)
            and int(banner[1:], 16) != 0, context, "missing application banner resource")
    main = only([a for a in app.nodes("activity") if a.attr("name") == MAIN], MAIN)
    require(main.attr("exported") == 0xffffffff, context, "MainActivity not exported")
    filters = main.nodes("intent-filter")
    for category in ("android.intent.category.LAUNCHER", "android.intent.category.LEANBACK_LAUNCHER"):
        require(any("android.intent.action.MAIN" in names(f, "action") and
                    category in names(f, "category") and not f.nodes("data") for f in filters),
                context, f"missing MAIN/{category} on MainActivity")
    require(any("android.intent.action.VIEW" in names(f, "action") and
                "android.intent.category.DEFAULT" in names(f, "category") and
                "content" in {d.attr("scheme") for d in f.nodes("data")} and
                {"application/octet-stream", "application/vnd.trusttunnel.navqs"} <=
                {d.attr("mimeType") for d in f.nodes("data")} for f in filters),
            context, "missing NAVQS content URI import intent")
    for name, permission, action, exported in (
        ("com.adguard.trusttunnel.VpnService", "android.permission.BIND_VPN_SERVICE",
         "android.net.VpnService", 0),
        ("com.adguard.trusttunnel.vpn_plugin.TrustTunnelTileService", "android.permission.BIND_QUICK_SETTINGS_TILE",
         "android.service.quicksettings.action.QS_TILE", 0xffffffff),
    ):
        service = only([s for s in app.nodes("service") if s.attr("name") == name], name)
        require(service.attr("permission") == permission and service.attr("exported") == exported and
                any(action in names(f, "action") for f in service.nodes("intent-filter")),
                context, f"incorrect permission/exported/intent for {name}")
        if name.endswith(".VpnService"):
            require(service.attr("foregroundServiceType") == 0x400, context,
                    "VPN service must retain systemExempted foreground type")
        else:
            toggle = only([m for m in service.nodes("meta-data")
                           if m.attr("name") == "android.service.quicksettings.TOGGLEABLE_TILE"], "toggleable tile")
            require(toggle.attr("value") == 0xffffffff, context, "tile is not toggleable")
    require(all(n.attr("required") == 0 for n in app.nodes("uses-library")),
            context, "new required system Java library")


def verify_manifest(apk_path, files, aapt, abi):
    require("AndroidManifest.xml" in files, "APK", "missing AndroidManifest.xml")
    verify_manifest_tree(manifest_tree(run(aapt, "dump", "xmltree", apk_path, "AndroidManifest.xml")))
    badging = run(aapt, "dump", "badging", apk_path)
    for expected in (f"package: name='{PACKAGE}'", "sdkVersion:'26'", "targetSdkVersion:'36'",
                     "application-label:'TrustTunnel NAVQS'", f"launchable-activity: name='{MAIN}'",
                     f"leanback-launchable-activity: name='{MAIN}'", f"native-code: '{abi}'"):
        require(re.search(r"^" + re.escape(expected) + r"(?:\s|$)", badging, re.MULTILINE),
                "AndroidManifest.xml", f"aapt badging missing {expected}")
    banner = re.search(r"^application: .*? banner='([^']+)'", badging, re.MULTILINE)
    require(banner and banner[1] in files and files[banner[1]].file_size > 0,
            "AndroidManifest.xml", "banner resource missing from APK")
    print("AndroidManifest.xml: package, SDK 26/36/36, LAUNCHER/LEANBACK, banner, permissions and services verified")


def check_tool_revision(directory, revision):
    text = (directory / "source.properties").read_text()
    require(re.search(r"(?m)^Pkg\.Revision\s*=\s*" + re.escape(revision) + r"\s*$", text),
            directory, f"expected tools revision {revision}")


def verify_sqlite(data, abi, source, merged, stripped, strip):
    source_data = source.read_bytes()
    expected = ABI[abi][4]
    require(sha(source_data) == expected, source, f"SQLite original SHA-256 != {expected}")
    require(merged.read_bytes() == source_data, merged, "SQLite merged bytes differ from pinned source")
    require(stripped.read_bytes() == data, stripped, "SQLite processed bytes differ from APK")
    if data != source_data:
        with tempfile.TemporaryDirectory() as work:
            result = Path(work) / SQLITE
            run(strip, "--strip-unneeded", "-o", result, source)
            require(result.read_bytes() == data, SQLITE, "SQLite processing is not reproducible with pinned llvm-strip")
    print(f"{SQLITE}: source/merged={expected}, stripped/APK={sha(data)}, transformation verified")


def verify_asset_manifest(data):
    parsed = json.loads(data)
    expected = {"package:sqlite3/src/ffi/libsqlite3.g.dart": ["absolute", SQLITE]}
    require(parsed == {"format-version": [1, 0, 0],
                       "native-assets": {"android_arm": expected, "android_arm64": expected}},
            ASSET_MANIFEST, "unexpected Android native-asset mapping")


# The D1 JNI/FFI export audit covers dynamically resolved names that do not occur
# as ELF undefined symbols. Keep its known mandatory Android names as minimums.
# The separate Flutter RegisterNatives table audit is bound to the exact D1
# Flutter ELF when missing weak imports are allowed; runtime registration and
# new dynamic calls still need the independent G4/device checks.
REQUIRED_EXPORTS = {
    "libapp.so": {"_kDartSnapshotData", "_kDartSnapshotText"},
    "libflutter.so": {"JNI_OnLoad"},
    "libdartjni.so": set("""
        DartException__ctor FindClass GetClassLoader GetCurrentIsolateId GetExceptionDetails
        GetGlobalEnv GetJavaVM GetJniEnv GetMainPortId InitDartApiDL
        Java_com_github_dart_1lang_jni_JniPlugin_setClassLoader
        Java_com_github_dart_1lang_jni_JniUtils_fromReferenceAddress
        Java_com_github_dart_1lang_jni_PortCleaner_clean
        Java_com_github_dart_1lang_jni_PortContinuation__1resumeWith
        Java_com_github_dart_1lang_jni_PortProxyBuilder__1cleanUp
        Java_com_github_dart_1lang_jni_PortProxyBuilder__1invoke PortContinuation__ctor
        deleteFinalizableHandle getCaptureStackTraceOnRelease globalEnv_CallBooleanMethod
        globalEnv_CallByteMethod globalEnv_CallCharMethod globalEnv_CallDoubleMethod
        globalEnv_CallFloatMethod globalEnv_CallIntMethod globalEnv_CallLongMethod
        globalEnv_CallObjectMethod globalEnv_CallShortMethod globalEnv_CallStaticBooleanMethod
        globalEnv_CallStaticByteMethod globalEnv_CallStaticCharMethod
        globalEnv_CallStaticDoubleMethod globalEnv_CallStaticFloatMethod
        globalEnv_CallStaticIntMethod globalEnv_CallStaticLongMethod
        globalEnv_CallStaticObjectMethod globalEnv_CallStaticShortMethod globalEnv_CallVoidMethod
        globalEnv_NewObject newBooleanFinalizableHandle newJObjectFinalizableHandle
        newStackTraceFinalizableHandle resultFor setCaptureStackTraceOnRelease tlsKey
    """.split()),
    SQLITE: set("""
        sqlite3_aggregate_context sqlite3_auto_extension sqlite3_backup_finish sqlite3_backup_init
        sqlite3_backup_pagecount sqlite3_backup_remaining sqlite3_backup_step sqlite3_bind_blob64
        sqlite3_bind_double sqlite3_bind_int64 sqlite3_bind_null sqlite3_bind_parameter_count
        sqlite3_bind_parameter_index sqlite3_bind_text sqlite3_busy_handler sqlite3_changes
        sqlite3_close_v2 sqlite3_column_blob sqlite3_column_bytes sqlite3_column_count
        sqlite3_column_double sqlite3_column_int64 sqlite3_column_name sqlite3_column_text
        sqlite3_column_type sqlite3_commit_hook sqlite3_compileoption_get
        sqlite3_compileoption_used sqlite3_create_collation_v2 sqlite3_create_function_v2
        sqlite3_create_window_function sqlite3_db_config sqlite3_db_filename sqlite3_errmsg
        sqlite3_error_offset sqlite3_errstr sqlite3_exec sqlite3_extended_errcode
        sqlite3_extended_result_codes sqlite3_finalize sqlite3_free sqlite3_get_autocommit
        sqlite3_initialize sqlite3_last_insert_rowid sqlite3_libversion sqlite3_libversion_number
        sqlite3_open_v2 sqlite3_prepare_v2 sqlite3_prepare_v3 sqlite3_reset sqlite3_result_blob64
        sqlite3_result_double sqlite3_result_error sqlite3_result_int64 sqlite3_result_null
        sqlite3_result_subtype sqlite3_result_text sqlite3_rollback_hook sqlite3_sourceid
        sqlite3_step sqlite3_stmt_isexplain sqlite3_stmt_readonly sqlite3_update_hook
        sqlite3_user_data sqlite3_value_blob sqlite3_value_bytes sqlite3_value_double
        sqlite3_value_int64 sqlite3_value_subtype sqlite3_value_text sqlite3_value_type
        sqlite3_vfs_register sqlite3_vfs_unregister sqlite3changeset_apply
        sqlite3changeset_finalize sqlite3changeset_invert sqlite3changeset_new
        sqlite3changeset_next sqlite3changeset_old sqlite3changeset_op sqlite3changeset_start
        sqlite3session_attach sqlite3session_changeset sqlite3session_create sqlite3session_delete
        sqlite3session_diff sqlite3session_enable sqlite3session_indirect sqlite3session_isempty
        sqlite3session_patchset
    """.split()),
    ENGINE: set("""
        Java_com_adguard_trusttunnel_DeepLink_decode Java_com_adguard_trusttunnel_DeepLink_encode
        Java_com_adguard_trusttunnel_PersistentRingBuffer_nativeAppend
        Java_com_adguard_trusttunnel_PersistentRingBuffer_nativeClear
        Java_com_adguard_trusttunnel_PersistentRingBuffer_nativeReadAll
        Java_com_adguard_trusttunnel_VpnClient_createNative
        Java_com_adguard_trusttunnel_VpnClient_destroyNative
        Java_com_adguard_trusttunnel_VpnClient_excludeCidr
        Java_com_adguard_trusttunnel_VpnClient_notifyNetworkChangeNative
        Java_com_adguard_trusttunnel_VpnClient_setSystemDnsServersNative
        Java_com_adguard_trusttunnel_VpnClient_startNative
        Java_com_adguard_trusttunnel_VpnClient_stopNative
        Java_com_adguard_trusttunnel_log_NativeLogger_getDefaultLogLevel0
        Java_com_adguard_trusttunnel_log_NativeLogger_setDefaultLogLevel
        Java_com_adguard_trusttunnel_log_NativeLogger_setupSlf4j
    """.split()),
    "libdatastore_shared_counter.so": {
        "Java_androidx_datastore_core_NativeSharedCounter_" + name for name in (
            "nativeTruncateFile", "nativeCreateSharedCounter",
            "nativeGetCounterValue", "nativeIncrementAndGetCounterValue")
    },
}


def verify_exports(local):
    for name, required in REQUIRED_EXPORTS.items():
        missing = required - set(local[name].exports)
        require(not missing, name, f"missing mandatory D1 JNI/FFI/AOT exports: {sorted(missing)}")


def verify(args):
    abi, apk_path, ndk, build_tools = args.abi, args.apk, args.ndk, args.build_tools
    check_tool_revision(ndk, "29.0.14206865")
    check_tool_revision(build_tools, "36.0.0")
    strip = ndk / "toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip"
    revision = (Path(__file__).resolve().parents[2] / "android/app-vpn-sdk.rev").read_text().strip()
    require(re.fullmatch(r"[0-9a-f]{40}", revision), "android/app-vpn-sdk.rev", "invalid pinned revision")
    with zipfile.ZipFile(apk_path) as apk, tempfile.TemporaryDirectory() as temp:
        files = entries(apk)
        native = native_entries(files, abi)
        require(nonempty(apk, files, REVISION) == (revision + "\n").encode(),
                REVISION, "different Android adapter revision")
        dex_names = sorted(n for n in files if re.fullmatch(r"classes[^/]*\.dex", n))
        require("classes.dex" in dex_names, "APK", "missing classes.dex")
        # No gaps, aliases or zero-padded names: Android multi-DEX numbering is canonical.
        require(set(dex_names) == {"classes.dex"} | {f"classes{i}.dex" for i in range(2, len(dex_names)+1)},
                "APK", f"noncanonical multi-DEX set: {dex_names}")
        has_store = False
        for name in dex_names:
            try:
                has_store |= check_dex(nonempty(apk, files, name))
            except (ValueError, struct.error) as error:
                raise ValueError(f"{name}: {error}") from error
        require(has_store, "APK", "does not define AppVpnStore")
        print(f"DEX: inspected {dex_names}, AppVpnStore defined, no Os.link; adapter {revision}")
        verify_asset_manifest(nonempty(apk, files, ASSET_MANIFEST))
        local = {}
        for member in sorted(native):
            name = member.rsplit("/", 1)[1]
            data = nonempty(apk, files, member)
            info = files[member]
            offset = zip_offset(apk_path, info)
            require(info.compress_type == zipfile.ZIP_STORED and offset % PAGE == 0,
                    member, f"native ZIP member must be uncompressed and 16 KiB aligned (offset {offset})")
            loads = elf_header(data, abi, member)
            digest = sha(data)
            if name == ENGINE:
                require(digest == ABI[abi][3], member, f"engine SHA-256 mismatch (got {digest})")
            elif name == "libflutter.so":
                require(digest == ABI[abi][5], member,
                        f"Flutter engine differs from the D1-audited pinned build (got {digest})")
            elif name == "libdatastore_shared_counter.so":
                require(digest == DATASTORE_SHA256[abi], member,
                        f"DataStore 1.1.7 ELF differs from D1 (got {digest})")
            elif name == SQLITE:
                verify_sqlite(data, abi, args.sqlite_source, args.sqlite_merged, args.sqlite_stripped, strip)
            path = Path(temp) / name
            path.write_bytes(data)
            api_notes = android_metadata(path, abi, name)
            local[name] = inspect_library(path, digest, local=True)
            print(f"{member}: {len(data)} bytes SHA-256={digest}; PT_LOAD align={loads}; Android API notes={api_notes or 'absent'}")
        verify_imports(local, abi, ndk)
        verify_exports(local)
        verify_manifest(apk_path, files, build_tools / "aapt", abi)
        bad = apk.testzip()
        require(bad is None, apk_path, f"corrupt ZIP member {bad}")
    run(build_tools / "zipalign", "-c", "-P", "16", "4", apk_path)
    print(f"Verified {abi} APK {apk_path}: ZIP, ELF, API 26/29, SQLite lineage, DEX and manifest")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--abi", choices=sorted(ABI), required=True)
    parser.add_argument("--ndk", type=Path, required=True, help="pinned Android NDK r29 directory")
    parser.add_argument("--build-tools", type=Path, required=True, help="Android build-tools 36.0.0 directory")
    parser.add_argument("--sqlite-source", type=Path, required=True, help="original SQLite download from this build")
    parser.add_argument("--sqlite-merged", type=Path, required=True, help="merged_native_libs SQLite from this build")
    parser.add_argument("--sqlite-stripped", type=Path, required=True, help="stripped_native_libs SQLite from this build")
    args = parser.parse_args()
    try:
        verify(args)
    except (ValueError, OSError, zipfile.BadZipFile, struct.error, subprocess.SubprocessError, RuntimeError) as error:
        print(f"{args.apk}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
