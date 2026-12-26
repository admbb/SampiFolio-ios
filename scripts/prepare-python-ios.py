"""Stage hash-pinned Apple support and iOS wheels before XcodeGen."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
LOCK = json.loads(Path(__file__).with_name("python-ios.lock.json").read_text())
VERSION = "3.12"


def fetch(entry, cache):
    url, digest = entry
    target = cache / url.rsplit("/", 1)[1]
    if not target.exists():
        for attempt in range(3):
            try:
                with urllib.request.urlopen(url, timeout=120) as response:
                    data = response.read()
                break
            except OSError:
                if attempt == 2:
                    raise
                time.sleep(2 ** attempt)
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f"Unexpected download hash for {target.name}")
        target.write_bytes(data)
    if hashlib.sha256(target.read_bytes()).hexdigest() != digest:
        raise ValueError(f"Invalid cache entry {target}")
    return target


def check(version, platform):
    entries = LOCK[version][platform]
    tag = "cp" + version.replace(".", "")
    names = set()
    for url, _ in entries:
        if not url.endswith(f"-{tag}-{tag}-ios_13_0_arm64_{platform}.whl"):
            raise ValueError(f"Wrong architecture or ABI: {url}")
        names.add(url.split("/")[-1].split("-")[0].lower())
    missing = {"numpy", "pillow", "matplotlib", "contourpy", "kiwisolver"} - names
    if missing:
        raise SystemExit(f"Missing locked {tag} {platform} wheels: {sorted(missing)}")


def install_wheel(wheel, dest):
    with zipfile.ZipFile(wheel) as archive:
        for name in archive.namelist():
            path = Path(name)
            if path.is_absolute() or ".." in path.parts:
                raise ValueError(name)
            if set(path.parts) & {"test", "tests", "__pycache__", "pip", "tkinter"}:
                continue
            if path.suffix in {".a", ".pyc", ".pyo"}:
                continue
            if path.suffix == ".dylib":
                raise ValueError(f"Unpackaged dylib: {name}")
            archive.extract(name, dest)


def stage(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        if target.is_symlink() or not (target / ".sf-generated").is_file():
            raise SystemExit(f"Refusing to overwrite unmanaged {target}")
        shutil.rmtree(target)
    (source / ".sf-generated").touch()
    source.rename(target)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("platform", choices=["iphoneos", "iphonesimulator", "both"], default="both", nargs="?")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    platforms = ["iphoneos", "iphonesimulator"] if args.platform == "both" else [args.platform]
    for platform in platforms:
        check(VERSION, platform)
    if args.check:
        return
    cache = ROOT / "build/python-downloads"
    cache.mkdir(parents=True, exist_ok=True)
    packages = ROOT / "ios-app/Vendor/python_packages"
    group = LOCK[VERSION]
    with tempfile.TemporaryDirectory(dir=cache) as temp:
        work = Path(temp)
        subprocess.run(["tar", "-xzf", str(fetch(group["framework"], cache)), "-C", temp], check=True)
        for platform in platforms:
            dest = work / ("app_packages." + platform)
            for entry in LOCK["pure"] + group[platform]:
                install_wheel(fetch(entry, cache), dest)
            stage(dest, packages / dest.name)
        stage(work / "Python.xcframework", ROOT / "ios-app/Frameworks/Python.xcframework")
        (packages / "version").write_text(VERSION + "\n")


if __name__ == "__main__":
    main()
