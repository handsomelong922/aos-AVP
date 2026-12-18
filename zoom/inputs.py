"""Fetch immutable upstream inputs and verify exact per-ABI native parity."""
import hashlib
from pathlib import Path
import re
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile

BASE = "https://github.com/nova-video-player"
VERSION = "v6.6.16"
MANIFEST_SHA = "9b524fdf3627f2522fa4e30c4e3e47c7ca935c7471d7115b490ccb3507a9ac81"
SOURCE = {"AVP": "aos-AVP", "Video": "aos-Video", "MediaLib": "aos-MediaLib",
          "FileCoreLibrary": "aos-FileCoreLibrary"}
APK_HASH = {
    "armeabi-v7a": "c274abb452fb34de0b65044d0d9e25c4fb50f7ba29b3977111f4b53db9458890",
    "arm64-v8a": "a3643888ed0a5a5f68d18348a144c1b39957191dc6eaa317c7f2ae992591f869",
}
DEPENDENCY_LIBS = {"libsentry.so", "libsentry-android.so"}


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def native(apk, abi):
    with zipfile.ZipFile(apk) as z:
        items = [i for i in z.namelist() if i.startswith("lib/") and i.endswith(".so")]
        require(len(items) == len(set(items)) == 22, f"{apk}: expected 22 unique .so files")
        libs = {}
        for i in items:
            match = re.fullmatch(r"lib/([^/]+)/(lib[-\w.]+\.so)", i)
            require(match and match[1] == abi, f"{apk}: unexpected native path: {i}")
            data = z.read(i)
            klass, machine = (2, 183) if abi == "arm64-v8a" else (1, 40)
            require(data[:6] == b"\x7fELF" + bytes((klass, 1))
                    and struct.unpack_from("<H", data, 18)[0] == machine, f"{apk}: invalid ELF {i}")
            libs[match[2]] = data
    return libs


def verify_startup_provider(apk, aapt):
    """Check both the packaged manifest and release DEX, not just the debug variant."""
    package = "org.courville.nova.zoom.next"
    authorities = {package + ".video", package + ".scraper"}
    manifest = run(str(aapt), "dump", "xmltree", str(apk), "AndroidManifest.xml")
    providers = re.findall(r"^ +E: provider \(.*?\)\n((?: +A: .*\n)+)", manifest, re.M)
    video_names = [p for p in providers if re.search(
        r'android:name\(0x[0-9a-f]+\)="com\.archos\.mediaprovider\.video\.VideoProvider"', p)]
    require(len(video_names) == 1, f"{apk}: expected one VideoProvider in APK manifest")
    declared = re.search(r'android:authorities\(0x[0-9a-f]+\)="([^"]+)"', video_names[0])
    require(declared and set(declared[1].split(";")) == authorities,
            f"{apk}: packaged VideoProvider has incorrect authorities")

    require(re.search(r'android:exported\(0x[0-9a-f]+\)=\(type 0x12\)0x0\s', video_names[0]),
            f"{apk}: media provider must stay private")
    # Check final merged providers, including TV search's compiled string resource.
    def provider_authority(name):
        entries = [p for p in providers if f'="{name}"' in p]
        require(len(entries) == 1, f"{apk}: expected one provider for {name}")
        value = re.search(r'android:authorities\(0x[0-9a-f]+\)=("[^"]+"|@0x[0-9a-f]+)', entries[0])
        require(value, f"{apk}: missing authority for {name}")
        return value[1].strip('"')

    prefix = "com.archos.mediacenter.video."
    require(provider_authority(prefix + "leanback.channels.TvArtworkProvider") == package + ".tvartwork",
            f"{apk}: incorrect artwork authority")
    require(provider_authority(prefix + "browser.SearchProviderVideo") == package + ".search",
            f"{apk}: incorrect browser search authority")
    search = provider_authority(prefix + "leanback.search.VideoSearchProvider")
    expected = package + ".leanback.search.VideoSearchProvider"
    if search.startswith("@"):
        resources = run(str(aapt), "dump", "--values", "resources", str(apk))
        values = re.findall(r'^\s*resource ' + re.escape(search[1:]) +
                            r' [^\n]+:string/tv_search_authority:[^\n]*\n\s+\(string(?:8|16)?\) "([^"]+)"',
                            resources, re.M)
        require(values and set(values) == {expected}, f"{apk}: wrong TV search resource")
    else:
        require(search == expected, f"{apk}: incorrect TV search authority")

    with zipfile.ZipFile(apk) as z:
        dex = [z.read(file) for file in z.namelist() if re.fullmatch(r"classes[0-9]*\.dex", file)]

    def has_dex_string(authority):
        value = authority.encode("ascii")
        # These short ASCII DEX strings have a one-byte ULEB128 length.
        encoded = bytes([len(value)]) + value + b"\0"
        return any(encoded in item for item in dex)

    for authority in authorities:
        require(has_dex_string(authority), f"{apk}: missing compiled authority {authority}")
        stale = authority.replace(".next.", ".")
        require(not has_dex_string(stale), f"{apk}: stale compiled authority {stale}")
    print(f"{apk.name}: TV startup media-provider contract verified")


def prepare(root, work):
    manifest = root / "manifest.xml"
    require(sha(manifest) == MANIFEST_SHA, "Official manifest hash mismatch")
    manifest_projects = {p.attrib["path"]: p.attrib for p in ET.parse(manifest).findall("project")}
    for directory, repo in SOURCE.items():
        p = manifest_projects[directory]
        rev = p["revision"]
        require(p["name"] == repo and re.fullmatch(r"[a-f0-9]{40}", rev), "Invalid source pin")
        dest = work / directory
        dest.mkdir()
        git = ("git", "-C", str(dest))
        run(*git, "init", "--quiet")
        run(*git, "fetch", "--quiet", "--depth=1", f"{BASE}/{repo}.git", rev)
        run(*git, "-c", "core.hooksPath=/dev/null", "checkout", "--quiet", "--detach", "FETCH_HEAD")
        require(run(*git, "rev-parse", "HEAD") == rev, f"Wrong source at {directory}")
    # SurfaceGeometryTest consumes AVOS's official, non-executable subtitle rectangle fixtures.
    avos = manifest_projects["native/avos"]
    require(avos["name"] == "aos-avos" and re.fullmatch(r"[a-f0-9]{40}", avos["revision"]), "Invalid AVOS pin")
    fixture = "test/integration/subtitles/geometry/surface-cases.psv"
    target = work / "native" / "avos" / fixture
    target.parent.mkdir(parents=True, exist_ok=True)
    run("curl", "--proto", "=https", "--proto-redir", "=https", "-fsSL", "--retry", "3",
        "--max-time", "120", "-o", str(target),
        f"https://raw.githubusercontent.com/nova-video-player/aos-avos/{avos['revision']}/{fixture}")
    require(sha(target) == "0f4eb5737c0ca4a9fa260eb525bc6cdec18fb70bd4e62e98ca90de0230d25fb8",
            "AVOS geometry fixture changed")
    for abi, expected in APK_HASH.items():
        name = f"org.courville.nova-2678156-6.6.16-20261218.2236-{abi}-release.apk"
        dest = work / f"{abi}-official.apk"
        run("curl", "--proto", "=https", "--proto-redir", "=https", "-fsSL", "--retry", "3",
            "--max-time", "300", "-o", str(dest), f"{BASE}/aos-AVP/releases/download/{VERSION}/{name}")
        require(sha(dest) == expected, f"Official release APK hash mismatch: {abi}")
        libs = native(dest, abi)
        require(DEPENDENCY_LIBS | {"libfilecoreutils.so", "libavos.so"} <= libs.keys(), "Missing native library")
        for library, data in libs.items():
            if library in DEPENDENCY_LIBS:
                continue
            module = "FileCoreLibrary" if library == "libfilecoreutils.so" else "MediaLib"
            target = work / module / "libs" / abi / library
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)


if __name__ == "__main__":
    if sys.argv[1] == "prepare":
        prepare(Path(sys.argv[2]), Path(sys.argv[3]))
    elif sys.argv[1] == "verify":
        work, apk, abi = Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4]
        official = work / f"{abi}-official.apk"
        require(sha(official) == APK_HASH[abi], "Official APK changed")
        require(native(apk, abi) == native(official, abi), f"Native parity failed: {abi}")
        print(f"{abi}: 22 exact upstream native objects")
    elif sys.argv[1] == "verify-startup":
        verify_startup_provider(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        raise SystemExit("Unknown command")
