"""Collect G1.2 evidence; detailed ABI acceptance is reserved for G1.3."""
import hashlib
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import zipfile

OUT = Path(os.environ['DIAG_OUT'])
OUT.mkdir(parents=True, exist_ok=True)
ABIS = {'armeabi-v7a': (1, 40, '4c9d7ebefffce9d947f35fbc57a205435788509b0f6942432a3a20a7e7e32906'),
        'arm64-v8a': (2, 183, '4f5b50de041439b4dfb4064e4753d9299cf3c64b00ed82adf8da7b75c9ac962f')}
AAR_HASH = '4d9b8c6c820ce2605e1e470472b14786d1f5b917e3edda7f964dfcc0244cdfb0'
SQLITE_HASH = {'a42fa9d0f5c006d30b000d4904bc497705191c5d7330b178618546004295bb49',
               '0c2d3bfc8c87abceb21ed72a4bb49964121c5fe1a8ef3848d83ba907d01b6161'}
LIBS = {'libapp.so', 'libflutter.so', 'libdartjni.so', 'libdatastore_shared_counter.so', 'libsqlite3.so', 'libtrusttunnel_android.so'}
REV = os.environ['ADAPTER_SHA']

def sha(b): return hashlib.sha256(b).hexdigest()
def elf(b):
    assert len(b) > 20 and b[:4] == b'\x7fELF' and b[5] == 1, 'Not little-endian ELF'
    return b[4], struct.unpack_from('<H', b, 18)[0]

def check_zip(z):
    assert len(set(z.namelist())) == len(z.namelist()), 'Duplicate ZIP entries'
    assert z.testzip() is None, 'ZIP CRC failure'

def check_engine(z):
    for abi, (cls, machine, expected) in ABIS.items():
        name = f'jni/{abi}/libtrusttunnel_android.so'
        b = z.read(name)
        assert elf(b) == (cls, machine), name
        assert sha(b) == expected, name + ' hash differs'
        print(name, len(b), sha(b))

def extract(path, dst):
    src = Path(path)
    assert sha(src.read_bytes()) == AAR_HASH, 'Original AAR SHA-256 differs'
    with zipfile.ZipFile(src) as z:
        check_zip(z); check_engine(z)
        for abi in ABIS:
            name = Path(abi) / 'libtrusttunnel_android.so'
            dest = Path(dst) / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(z.read('jni/' + str(name)))
    shutil.copyfile(src, OUT/'original-1.3.0-rc.3.aar')
    print('Original AAR verified:', AAR_HASH)

def adapter():
    version = f'1.3.0-rc.3-navqs.{REV}'
    p = Path('android/.navqs-sdk/com/adguard/trusttunnel/trusttunnel-client-android') / version / f'trusttunnel-client-android-{version}.aar'
    with zipfile.ZipFile(p) as z:
        check_zip(z); check_engine(z)
        entries = {n for n in z.namelist() if n.startswith('jni/') and n.endswith('.so')}
        assert entries == {f'jni/{a}/libtrusttunnel_android.so' for a in ABIS}, entries
        assert z.read('assets/navqs-app-vpn-sdk-revision').decode().strip() == REV
        import io
        with zipfile.ZipFile(io.BytesIO(z.read('classes.jar'))) as classes:
            assert 'com/adguard/trusttunnel/AppVpnStore.class' in classes.namelist()
    shutil.copyfile(p, OUT/'adapter.aar')
    print('Adapter AAR verified:', sha(p.read_bytes()))

def graph():
    rows = [line.split('\t', 1) for line in (OUT/'resolved-artifacts.tsv').read_text().splitlines()]
    ds = [(id,Path(p)) for id,p in rows if id.startswith('androidx.datastore:datastore-core-android:') and p.endswith('.aar')]
    assert len(ds) == 1, f'Actual DataStore AAR not uniquely resolved: {ds}'
    id,p = ds[0]
    assert id == 'androidx.datastore:datastore-core-android:1.1.7', f'DataStore version differs: {id}'
    with zipfile.ZipFile(p) as z:
        check_zip(z)
        for abi,(cls,machine,_) in ABIS.items():
            name=f'jni/{abi}/libdatastore_shared_counter.so'
            b=z.read(name); assert elf(b)==(cls,machine), name
            print(id, name,len(b),sha(b))
    shutil.copyfile(p, OUT/'datastore-core-android-1.1.7.aar')
    adapters = [(id,Path(p)) for id,p in rows if id.startswith('com.adguard.trusttunnel:trusttunnel-client-android:') and p.endswith('.aar')]
    assert len(adapters)==1, f'Adapter not uniquely resolved: {adapters}'
    id,p=adapters[0]
    assert id==f'com.adguard.trusttunnel:trusttunnel-client-android:1.3.0-rc.3-navqs.{REV}'
    assert p.resolve().is_relative_to(Path('android/.navqs-sdk').resolve()), p
    assert sha(p.read_bytes())==sha((OUT/'adapter.aar').read_bytes())
    print('Gradle resolved exact local adapter:',id,p,sha(p.read_bytes()))

def capture():
    # Keep path-to-content mapping and one copy per unique ELF for G1.3.
    raw_dir=OUT/'native-by-sha256'; raw_dir.mkdir(exist_ok=True)
    roots=[Path('build'),Path('.dart_tool'),Path(os.environ['GRADLE_USER_HOME'])/'caches',Path(os.environ['FLUTTER_ROOT'])/'bin/cache/artifacts/engine']
    found=set()
    with (OUT/'native-stages.tsv').open('w') as f:
        f.write('path\tbytes\tsha256\tclass\tmachine\n')
        for root in roots:
            if not root.exists(): continue
            for base,dirs,files in os.walk(root):
                dirs.sort()
                for name in sorted(files):
                    if name not in LIBS and not (name.startswith('libsqlite3.') and name.endswith('.so')): continue
                    p=Path(base)/name
                    try:
                        b=p.read_bytes(); cls,machine=elf(b)
                    except (OSError,AssertionError): continue
                    if (cls,machine) not in {(1,40),(2,183)}: continue
                    digest=sha(b); found.add(digest)
                    f.write(f'{p}\t{len(b)}\t{digest}\t{cls}\t{machine}\n')
                    dest=raw_dir/(digest+'.so')
                    if not dest.exists(): dest.write_bytes(b)
    # Preserve manifest copies before/after merging, if Gradle made them.
    manifests=OUT/'manifests'; manifests.mkdir(exist_ok=True)
    for p in Path('build/app/intermediates').rglob('AndroidManifest.xml'):
        if any('manifest' in part for part in p.parts):
            dest=manifests/str(p.relative_to('build/app/intermediates')).replace('/','__')
            shutil.copyfile(p,dest)
    with (OUT/'source-final.diff').open('w') as f:
        subprocess.run(['git','diff','--binary'],stdout=f,check=True)
    out_apks=OUT/'unsigned'; out_apks.mkdir(exist_ok=True)
    built=Path('build/app/outputs/flutter-apk')
    tools=Path(os.environ['ANDROID_HOME'])/'build-tools/36.0.0'
    summaries=[]
    for abi in ABIS:
        p=built/f'app-{abi}-release.apk'
        if not p.is_file():
            print('Missing APK:',p); continue
        out=out_apks/p.name; shutil.copyfile(p,out)
        b=out.read_bytes()
        with zipfile.ZipFile(out) as z:
            check_zip(z)
            assert not any(n.upper().startswith('META-INF/') and n.upper().endswith(('.RSA','.DSA','.EC','.SF')) for n in z.namelist()), 'Unexpected v1 signature'
        eocd=b.rfind(b'PK\x05\x06'); assert eocd>=0
        cd=struct.unpack_from('<I',b,eocd+16)[0]
        assert b[cd-16:cd]!=b'APK Sig Block 42', 'Unexpected APK signing block'
        v=subprocess.run([str(tools/'apksigner'),'verify',str(out)],capture_output=True,text=True)
        (OUT/f'apksigner-{abi}.txt').write_text(v.stdout+v.stderr)
        assert v.returncode!=0, 'APK unexpectedly verifies as signed'
        badging=subprocess.check_output([str(tools/'aapt'),'dump','badging',str(out)],text=True)
        (OUT/f'badging-{abi}.txt').write_text(badging)
        # Record rather than conclude D1: full version/ELF acceptance is G1.3.
        summaries.append(f'{p.name}\t{len(b)}\t{sha(b)}\t{badging.splitlines()[0]}')
        print('Unsigned diagnostic APK:',summaries[-1])
    (OUT/'unsigned-apks.tsv').write_text('\n'.join(summaries)+'\n')
    assert len(summaries)==2, 'Both unsigned APKs were not produced'
    assert SQLITE_HASH.issubset(found), 'Original SQLite binaries not both traced in build intermediates'
    assert (OUT/'pubspec.lock.before').read_bytes()==Path('pubspec.lock').read_bytes(), 'Root lock changed during build'
    print('Both original SQLite hashes present in native-stages.tsv')

mode=sys.argv[1]
if mode=='extract': extract(*sys.argv[2:])
elif mode=='adapter': adapter()
elif mode=='graph': graph()
elif mode=='capture': capture()
else: raise SystemExit('Unknown diagnostic mode')
