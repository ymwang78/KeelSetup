"""Read-only preflight for the two Windows MPC installers. See mpc_components.md."""
import argparse
import base64
import csv
from datetime import datetime
from email.parser import BytesParser
import hashlib
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import zipfile


SERVER = "121.40.220.135"
ROOT = "/root/downloads/windows"
SITE = Path("WinPy313/python/Lib/site-packages")
CLIENT = {"taiji_dataviewer": "dataviewer", "taiji_datacollector": "datacollector",
          "tsdbadmin": "tsdbadmin", "tsdbpy": "tsdbpy"}
SIM = {"taiji_pysimulator": "pySimulator"}
# The PostgreSQL cluster and TimescaleDB schema are a single qualified snapshot.
# Changing the database image requires a migration review, never an in-place overlay.
SERVICE = "TaiJiDataSvc_17.7_2.24.0_20251230.zip"
SERVICE_SHA = "435371f341f74cc2a624a0e5cb1cb98c5e971f9df9965c991f21d86c295a37d9"
SERVICE_LOCAL = "51b52eee592e1e49c836c25a224c76fa2f2948656bd7c24daebaaca7b610ced7"
RUS_SHA = "133e7524a8eae3e7631297d67b78a8b5feba2c1da247a070cac3eb814d0469fa"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def remote(command, output=subprocess.PIPE):
    args = ["ssh", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes", "-oConnectTimeout=15"]
    if os.environ.get("TAIJI_RELEASE_USER"):
        args += ["-l", os.environ["TAIJI_RELEASE_USER"]]
    return subprocess.run([*args, SERVER, "sudo -n " + command], stdout=output,
                          check=True, timeout=600).stdout


def catalog(folder):
    return remote(f"ls -1 '{ROOT}/{folder}'").decode().splitlines()


def fetch(folder, name, cache):
    require(re.fullmatch(r"[A-Za-z0-9_.-]+", name), f"Invalid release name: {name}")
    path = f"'{ROOT}/{folder}/{name}'"
    digest = remote("sha256sum " + path).decode().split()[0]
    require(re.fullmatch("[0-9a-f]{64}", digest), f"Missing SHA256: {name}")
    target = cache / (digest + Path(name).suffix)
    if not target.is_file() or sha(target) != digest:
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            part = Path(tmp) / name
            with part.open("wb") as out:
                remote("cat " + path, out)
            require(sha(part) == digest, f"Download SHA256 mismatch: {name}")
            os.replace(part, target)
    print(f"Tai-Ji {folder}/{name} SHA256 {digest}", flush=True)
    return target


def version(s):
    require(re.fullmatch(r"\d+(?:\.\d+){2,3}", s), f"Unsupported version: {s}")
    return tuple(map(int, s.split(".")))


def latest(names, simulator=False):
    pattern = (r"TaijiPYSim-v(\d+\.\d+\.\d+)-win-integrated\.7z" if simulator
               else r"TaiJiDataClient-win-integrated-(\d{8})\.7z")
    candidates = {}
    for name in names:
        match = re.fullmatch(pattern, name)
        if match:
            tag = match[1]
            key = version(tag) if simulator else datetime.strptime(tag, "%Y%m%d")
            if not simulator or key[0] == 2:
                candidates[key] = name
    require(candidates, "No compatible Windows integrated component")
    integrated = candidates[max(candidates)]
    standalone = integrated.replace("integrated", "standalone")
    require(standalone in names, "Missing matching dependency source: " + standalone)
    return integrated, standalone


def seven(*args, cwd=None):
    subprocess.run(["7z", *args], check=True, cwd=cwd, stdout=subprocess.DEVNULL, timeout=600)


def extract(archive, dst, masks):
    # Only request the vendor packages, never overlay the standalone environment.
    seven("x", "-y", archive, "-o" + str(dst), *masks)
    for p in dst.rglob("*"):
        require(not p.is_symlink() and not p.is_junction() and p.resolve().is_relative_to(dst.resolve()),
                f"Unexpected link in archive: {p}")


def machine(path, expected):
    with path.open("rb") as f:
        require(f.read(2) == b"MZ", f"Invalid PE: {path}")
        f.seek(60)
        f.seek(int.from_bytes(f.read(4), "little"))
        require(f.read(6) == b"PE\0\0" + struct.pack("<H", expected), f"Wrong architecture: {path}")


def distribution(site, name, module):
    infos = list(site.glob(name + "-*.dist-info"))
    require(len(infos) == 1, f"Expected one {name} in {site}: {infos}")
    info = infos[0]
    meta = BytesParser().parsebytes((info / "METADATA").read_bytes())
    tag = "py3-none-any" if name == "tsdbpy" else "cp313-cp313-win_amd64"
    require(meta["Name"].lower().replace("-", "_") == name and
            info.name == f"{name}-{meta['Version']}.dist-info" and
            "Tag: " + tag in (info / "WHEEL").read_text().splitlines(),
            f"Wrong package identity or ABI: {info}")
    files = {}
    with (info / "RECORD").open(encoding="utf8", newline="") as src:
        for rel, signature, size in csv.reader(src):
            if rel.endswith(".pyc") or rel == info.name + "/RECORD":
                continue
            p = site / rel
            require(rel.startswith((module + "/", info.name + "/")) and
                    not set(rel.split("/")) & {"", ".", ".."} and "\\" not in rel and ":" not in rel
                    and rel not in files and p.is_file(), f"Bad RECORD member: {rel}")
            digest = bytes.fromhex(sha(p))
            require(signature == "sha256=" + base64.urlsafe_b64encode(digest).decode().rstrip("=")
                    and int(size) == p.stat().st_size, f"RECORD mismatch: {p}")
            if p.suffix.lower() in (".pyd", ".dll", ".exe"):
                machine(p, 0x8664)
                if p.suffix.lower() == ".pyd":
                    require(p.name.endswith(".cp313-win_amd64.pyd"), f"Wrong ABI: {p}")
            files[rel] = digest
    actual = {p.relative_to(site).as_posix() for root in (site / module, info)
              for p in root.rglob("*") if p.is_file() and p.suffix != ".pyc" and p != info / "RECORD"}
    require(actual == set(files) and module + "/__init__.py" in files,
            f"Unmanaged or missing package files: {info} {actual ^ set(files)}")
    payload = {k: v for k, v in files.items() if k.startswith(module + "/")}
    return version(meta["Version"]), info, payload, meta


def contract(meta):
    return meta["Requires-Python"], sorted(meta.get_all("Requires-Dist", []))


def sync_winpy(archive, sources, tmp, previous=None):
    masks = [(SITE / mask).as_posix() for name, module in (CLIENT | SIM).items()
             for mask in (module, name + "-*.dist-info")]
    local = tmp / "local"
    extract(archive, local, masks)
    if previous is not None and previous.exists():
        extract(previous, tmp / "previous", masks)
    remove, add, expected = [], [], {}
    for name, module in (CLIENT | SIM).items():
        old, info, payload, meta = distribution(local / SITE, name, module)
        src = sources[name]
        new, new_info, fresh, new_meta = distribution(src, name, module)
        print(f"{name} local={info.name} official={new_info.name}", flush=True)
        require(old != new or payload == fresh, f"Different payload at the same version: {name}")
        if new >= old:
            require(old[0] == new[0] and contract(meta) == contract(new_meta),
                    f"New dependency contract requires review: {name}")
        if previous is not None and previous.exists():
            prior, _, prior_files, prior_meta = distribution(tmp / "previous" / SITE, name, module)
            final, final_files = (new, fresh) if new > old else (old, payload)
            final_meta = new_meta if new > old else meta
            require(final[0] == prior[0] and contract(prior_meta) == contract(final_meta),
                    f"Rebuilt dependency contract requires review: {name}")
            require(final > prior or (final == prior and final_files == prior_files),
                    f"Rebuilt WinPy would downgrade or replace the same version of {name}")
        if new <= old:
            continue
        expected[name] = (new, fresh)
        remove.extend([SITE / module, SITE / info.name])
        for folder in (module, new_info.name):
            add.append(SITE / folder)
            shutil.copytree(src / folder, tmp / "new" / SITE / folder,
                            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    if not add:
        return None
    staged = tmp / archive.name
    shutil.copyfile(archive, staged)
    seven("d", staged, *remove)
    seven("a", "-mx=5", "-ms=64m", staged, *add, cwd=tmp / "new")
    seven("t", staged)
    extract(staged, tmp / "check", masks)
    for name, module in (CLIENT | SIM).items():
        check = distribution(tmp / "check" / SITE, name, module)
        original = distribution(local / SITE, name, module)
        require((check[0], check[2]) == expected.get(name, (original[0], original[2])),
                f"Archive verification failed: {name}")
    return staged


# The integrated client is a vendor unit. Never overlay it with standalone files or MPC scripts.
CLIENT_FILES = ("DataCollector.exe", "DataCollector.py", "DataViewer.exe", "DataViewer.py",
                "tsdbAdmin.exe", "tsdbAdmin.py", "bin/nssm.exe", "config.ini", "DemoTags.csv",
                *(action + "_TaijiDataCollector.bat" for action in ("install", "start", "stop", "uninstall")),
                "concrt140.dll", "msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll",
                "vcruntime140.dll", "vcruntime140_1.dll")
LEGACY_CLIENT = "2a91ae7f842d0183d62ab607fa8ea028df70a02890bdfbef62a999b3813eb355"
LAUNCHERS = {
    "TaiJiDataClient": (CLIENT_FILES, "20261125",
                        "f8b46d261e0956c33a16543c8feb1be6c36c4c9de6cd9422dfccbd8d47722314"),
    "TaiJiPYSim": (("pySim.exe", "pySim.py", "opcserver_win_i386/gbda3.dll",
                    "opcserver_win_i386/gbdaflat.dll", "opcserver_win_i386/hasp_windows_68851.dll",
                    "opcserver_win_i386/procdump.exe", "opcserver_win_i386/taiji-opcsim-server.exe"),
                   "2.2.0", "56087ead281f1d0ac971a677216cd837fb7764820ad6114a795ae79097335a91"),
}


def client_files(root):
    files = set()
    for path in root.rglob("*"):
        require(not path.is_symlink() and not path.is_junction(), f"Unexpected link: {path}")
        if path.is_file():
            files.add(path.relative_to(root).as_posix())
    return files


def verify_client(res, archive, cache):
    integrated, _ = latest(catalog("Tai-Ji Data"))
    with tempfile.TemporaryDirectory(dir=res) as directory:
        vendor, packed = Path(directory) / "vendor", Path(directory) / "packed"
        extract(fetch("Tai-Ji Data", integrated, cache), vendor, [])
        extract(res / archive, packed, ["TaiJiDataClient"])
        actual = packed / "TaiJiDataClient"
        require(client_files(actual) == client_files(vendor) == set(CLIENT_FILES),
                "Unexpected integrated DataClient manifest")
        for name in CLIENT_FILES:
            require(sha(actual / name) == sha(vendor / name), f"DataClient archive mismatch: {name}")
        print(f"Verified {len(CLIENT_FILES)} DataClient files against {integrated}")


def launchers(stage, folder, archive, tag, tmp):
    paths, baseline, known = LAUNCHERS[folder]
    src = tmp / folder
    client = folder == "TaiJiDataClient"
    extract(archive, src, [] if client else paths)
    dest = stage / folder
    if client:
        require(client_files(src) == set(paths), "Review changed integrated DataClient manifest")
        require(tag >= baseline, "DataClient downgrade")
        require(not dest.is_symlink() and not dest.is_junction(), f"Unexpected link: {dest}")
    for rel in paths:
        if rel.endswith((".exe", ".dll")):
            machine(src / rel, 0x14c if rel.startswith("opcserver_win_i386/") else 0x8664)
        require((dest / rel).resolve().is_relative_to(stage.resolve()), f"External path: {rel}")

    def fingerprint(root, paths=paths):
        return hashlib.sha256(b"".join(bytes.fromhex(sha(root / f)) for f in sorted(paths))).hexdigest()

    official = fingerprint(src)
    if client:
        present = client_files(dest)
        legacy = set(paths[:13])
        require(present in (legacy, set(paths)), "Unknown local DataClient manifest")
        current = fingerprint(dest, present)
        if tag == baseline:
            require(official == known, "Changed integrated payload at the same version")
        if present == legacy:
            require(current == LEGACY_CLIENT, "Unknown legacy DataClient inputs")
            return [(src / f, dest / f) for f in paths if f not in present or sha(src / f) != sha(dest / f)]
    else:
        current = fingerprint(dest)
    print(f"{folder} {tag} local SHA256={current} official SHA256={official}", flush=True)
    if current == official:
        return []
    newer = tag > baseline if folder == "TaiJiDataClient" else version(tag) > version(baseline)
    require(current == known and newer, f"Cannot prove launcher upgrade: {folder} {tag}")
    return [(src / f, dest / f) for f in paths]


def apply_changes(changes, tmp):
    backups = []
    try:
        for index, (source, dest) in enumerate(changes):
            backup = tmp / f"backup-{index}"
            if dest.exists():
                shutil.copy2(dest, backup)
            else:
                backup = None
            with tempfile.TemporaryDirectory(dir=dest.parent) as work:
                candidate = Path(work) / dest.name
                shutil.copyfile(source, candidate)
                require(sha(candidate) == sha(source), f"Copy failed: {dest}")
                os.replace(candidate, dest)
                backups.append((backup, dest))
            print(f"Updated {dest} SHA256={sha(dest)}", flush=True)
    except Exception:
        for backup, dest in reversed(backups):
            if backup is None:
                dest.unlink(missing_ok=True)
            else:
                shutil.copy2(backup, dest)
        raise



def hasp_changes(stage, res, cache):
    names = catalog("HASP Tools")
    available = [n for n in names if re.fullmatch(r"Sentinel_LDK_Run-time_cmd_line_\d+\.zip", n)]
    require(available and max(available, key=lambda n: int(n.split("_")[-1][:-4])) ==
            "Sentinel_LDK_Run-time_cmd_line_831.zip", "Review new Sentinel command-line package")
    archive = fetch("HASP Tools", "Sentinel_LDK_Run-time_cmd_line_831.zip", cache)
    require(sha(archive) == "12a88a25e74386e3557d55fa2175e03034e82eee066e281cbe3b8af066761130",
            "Sentinel 8.31 archive changed")
    # The server only has 8.31. Use the signed 10.33 checked into the MPC5 repository,
    # as required by both install scripts. Never overwrite an unknown or newer file.
    require('local HASP_RUNTIME_VERSION = "10.33"' in
            (res.parent / "Install.lua").read_text(encoding="utf-8-sig"), "Review HASP version")
    rel = Path("Common/hasp/haspdinst.exe")
    target = stage / rel
    known = "224143faa91939c39118c9a260d343cf44773acbbddccb93e5936c280e4e9b30"
    machine(target, 0x14c)
    digest = sha(target)
    if digest == known:
        print("HASP local=10.33 official=8.31 (keep)")
        return []
    source = Path(__file__).resolve().parents[2] / "TaiJiMPC5/bin/Win32" / rel
    require(target.resolve().is_relative_to(stage.resolve()) and
            digest == "c058e09c86ccdd6d46b714cd4803841bea5067182a2c631b2fba2acb22d18f73"
            and sha(source) == known, "Expected the qualified Thales 10.33 binary in TaiJiMPC5")
    print("HASP local=8.41 official=8.31 -> qualified MPC5 10.33")
    return [(source, target)]

def sync(stage, res, cache, before_rebuild=False, after_rebuild=False):
    data = catalog("Tai-Ji Data")
    sim = catalog("pySimulator")
    client_pair = latest(data)
    sim_pair = latest(sim, True)
    snapshots = [n for n in data if n.startswith("TaiJiDataSvc_") and n.endswith(".zip")]
    require(SERVICE in snapshots and all(n == SERVICE or n.split("_")[-1] < SERVICE.split("_")[-1]
                                         for n in snapshots),
            "DataSvc snapshot changed. Verify PostgreSQL/TimescaleDB migration before packaging.")
    require(sha(res / "TaiJiDataSvc.7z") == SERVICE_LOCAL and
            sha(fetch("Tai-Ji Data", SERVICE, cache)) == SERVICE_SHA, "Unknown DataSvc snapshot")
    rus = fetch("HASP Tools", "RUS_TJC.zip", cache)
    require(sha(rus) == RUS_SHA, "RUS_TJC update requires licensing compatibility review")
    with zipfile.ZipFile(rus) as z:
        require(hashlib.sha256(z.read("RUS_TJC.exe")).hexdigest() == sha(stage / "Tools/RUS_TJC.exe"),
                "RUS_TJC does not match the official tool")
    machine(stage / "Tools/RUS_TJC.exe", 0x14c)
    with tempfile.TemporaryDirectory(dir=res) as directory:
        tmp = Path(directory)
        changes, sources = hasp_changes(stage, res, cache), {}
        for folder, channel, pair, packages in (
                ("TaiJiDataClient", "Tai-Ji Data", client_pair, CLIENT),
                ("TaiJiPYSim", "pySimulator", sim_pair, SIM)):
            tag = re.search(r"(\d{8}|\d+\.\d+\.\d+)", pair[0])[1]
            changes += launchers(stage, folder, fetch(channel, pair[0], cache), tag, tmp)
            deps = tmp / (folder + "-deps")
            masks = ["site-packages/" + mask for name, mod in packages.items()
                     for mask in (mod, name + "-*.dist-info")]
            extract(fetch(channel, pair[1], cache), deps, masks)
            site = deps / "site-packages"
            if packages is SIM:
                require(distribution(site, "taiji_pysimulator", "pySimulator")[0] == version(tag),
                        "PYSim version mismatch")
            sources.update(dict.fromkeys(packages, site))
        previous = res / "WinPy313.7z" if after_rebuild else None
        archive = (stage if after_rebuild else res) / "WinPy313.7z"
        require(not after_rebuild or not changes,
                "Native components changed during --rebuildAll. Restart the build.")
        staged = None if before_rebuild else sync_winpy(archive, sources, tmp, previous)
        if staged:
            changes.append((staged, archive))
        apply_changes(changes, tmp)
        print(f"Tai-Ji preflight OK: {len(changes)} updated inputs")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", type=Path)
    parser.add_argument("res", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--before-rebuild", action="store_true")
    mode.add_argument("--rebuilt-candidate", dest="after_rebuild", action="store_true")
    mode.add_argument("--verify-client", choices=("Win32.7z", "TaiJiDataClient.7z"))
    args = parser.parse_args()
    cache = Path(os.environ["LOCALAPPDATA"]) / "TaiJiMPC" / "component-cache"
    cache.mkdir(parents=True, exist_ok=True)
    try:
        if args.verify_client:
            verify_client(args.res.resolve(), args.verify_client, cache)
        else:
            sync(args.stage.resolve(), args.res.resolve(), cache, args.before_rebuild, args.after_rebuild)
    except (OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as exc:
        parser.exit(1, f"Tai-Ji component check failed: {exc}\n")
