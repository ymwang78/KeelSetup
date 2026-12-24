#!/usr/bin/env python3
"""Build the FrontAPC Windows installer, FrontAPCSetup_<version>.exe.

FrontAPC is the FrontSensor soft-sensor product: its own KeelHost service with the FrontSensor module
and FrontAPC's own KeelBase historian (the KeelBase module, instance kbase01), KeelDeck with
SoftSensorPlugin and KeelBasePlugin only, and the offline modeler FrontSensor.exe. The layout and the
checks follow projects/KeelBaseSetup/build_KeelBaseSetup.py, whose protected KeelBase packaging this
script reuses (see README.md for the inputs).

Run with Python 3.13 on the build machine, after these have been built (x64 Release):
  - KeelHost (hosts/KeelHost/KeelHost.sln) and the FrontSensor module, kh_frontsensor.dll and
    frontsensor_scripthost.exe (modules/FrontSensor/backend/libsoftsensor_module.vcxproj), plus
    frontsensorctrl.exe and frontsensor_paracmp.exe;
  - the KeelBase module (kh_keelbase.dll, module.xml, kbase_client.dll; KeelHost.sln builds it into
    <host-dir>/modules/KeelBase);
  - the KeelDeck client with SoftSensorPlugin and KeelBasePlugin, keeldeck_core.dll a default build (with
    the KeelCon sign-in) that knows branding.ini [KeelCon] AccountButton, deployed by
    apps/KeelDeck/tools/package_windows.ps1 with dist/branding-frontapc.ini;
  - the offline modeler FrontSensor.exe (cmake -S modules/FrontSensor/modeler).

    python build_FrontAPCSetup.py --version 1.26.12.24 --module-dir <...> --deck-dir <...> --modeler-exe <...> \
        --guard-root-der <the authorized KeelBase root key>   (or KEELBASE_BUILD_ROOT_DER; a release)
        --development-no-guard                                (a local test build, FrontAPCSetup_<v>-dev.exe)

The release carries the protected KeelBase engine: the plain kh_keelbase.dll is encrypted into
Host/modules/KeelBase/guarded/release/ by the KeelBase Guard tools, with the same steps and checks as
KeelBaseSetup (protect_keelbase() there). The root key is only read: by the KeelBase packer, and by
this script, which compares the files it packs with it (same file or same bytes, so a copy of it is
never packed); it is never copied, logged or packed. A protected build names the key's path in no
message at all: see "Error output" above parse_args() for how (run() is the entry point).

Steps:
  1. MSBuild the uninstaller (UnInstall.exe goes into the required Common.7z).
  2. Stage every component archive under bin/stage/<archive>/, with the paths it gets under the
     install path (see collect_components()); the modeler is deployed there with windeployqt.
  3. Check the staged binaries and their imports, verify module.xml, check that the server carries
     the FrontSensor and KeelBase modules only, and use `KeelHost.exe module check` to load them and
     resolve fs01 and kbase01; a protected build also checks that the guarded worker refuses to start
     without a license.
  4. Pack each component into Install/res/<archive>.7z and check the archive's members.
  5. Write the version (and the bundled vc_redist's) into Install.lua and the .rc files, MSBuild the
     installer, put the sources back, verify a unique temporary copy, and move it to
     bin/x64/Release/FrontAPCSetup_<version>.exe (or --output-dir). Nothing is uploaded: FrontAPC is an
     OEM product and does not go through the KeelCon release channels or download site.

The archives, the staging directory and the installer are build outputs (ignored by git).
"""

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path, PureWindowsPath
from xml.etree import ElementTree

if os.name == "nt":
    import msvcrt

SETUP_ROOT = Path(__file__).resolve().parent
INSTALL_DIR = SETUP_ROOT / "Install"
UNINSTALL_DIR = SETUP_ROOT / "UnInstall"
RES_DIR = INSTALL_DIR / "res"
STAGE_ROOT = SETUP_ROOT / "bin" / "stage"
BUILD_LOCK_FILE = SETUP_ROOT / "bin" / ".build_FrontAPCSetup.lock"
OUTPUT_DIR = SETUP_ROOT / "bin" / "x64" / "Release"
SERVER_ARCHIVE_NAME = "FrontAPCServer.7z"
SERVER_RESOURCE_ID = 160
SERVER_RESOURCE_TYPE = "INSTALLSOFT"
SLN_FILE = SETUP_ROOT / "FrontAPCSetup.sln"
INSTALL_LUA = INSTALL_DIR / "Install.lua"
INSTALL_RC = INSTALL_DIR / "Install.rc"
UNINSTALL_RC = UNINSTALL_DIR / "UnInstall.rc"
RESOURCE_H = INSTALL_DIR / "resource.h"
FRAGMENT_TEMPLATE = SETUP_ROOT / "dist" / "020-frontsensor.xml.template"
KB_FRAGMENT_TEMPLATE = SETUP_ROOT / "dist" / "030-kbase.xml.template"
KB_PORTS_TEMPLATE = SETUP_ROOT / "dist" / "kbase_server.json.template"
KEELBASE_BUILD = SETUP_ROOT.parent / "KeelBaseSetup" / "build_KeelBaseSetup.py"
HOST_CONFIG_SEED = SETUP_ROOT / "dist" / "keelhost.xml"
DECK_BRANDING = SETUP_ROOT / "dist" / "branding-frontapc.ini"
# The KeelDeck plugins FrontAPC ships and loads (branding-frontapc.ini [Plugins] Enabled).
DECK_PLUGINS = ("SoftSensorPlugin.dll", "KeelBasePlugin.dll")
MODULE_NAME = "FrontSensor"
INSTANCE_NAME = "fs01"
KB_MODULE_NAME = "KeelBase"
KB_INSTANCE_NAME = "kbase01"
# The protected KeelBase worker's directory (build_KeelBaseSetup.GUARD_PREFIX).
GUARD_PREFIX = "Host/modules/KeelBase/guarded/release/"

SEVEN_ZIP_ARGS = ["-t7z", "-mx=5", "-m0=LZMA2", "-md=16m", "-mfb=32", "-ms=64m", "-mmt=on"]

# KeelHost and what zce.dll and kh_frontsensor.dll need (libidh, libpq and its OpenSSL / gettext /
# iconv / winpthread). The import check below fails the build when this list misses a DLL. Legacy
# HostVM binaries and configs never go in: KeelHost refuses to start with hostvm.xml/hostvm.d.
HOST_FILES = (
    "KeelHost.exe",
    "zce.dll",
    "libidh.dll",
    "libpq.dll",
    "libssl-3-x64.dll",
    "libcrypto-3-x64.dll",
    "libintl-9.dll",
    "libiconv-2.dll",
    "libwinpthread-1.dll",
)
OPENSSL_DLLS = ("libssl-3-x64.dll", "libcrypto-3-x64.dll")
MIN_OPENSSL_VERSION = (3, 5, 6)
# The tools run on their own, from Tools\: they get their own copy of the libzce runtime.
TOOL_EXES = ("frontsensorctrl.exe", "frontsensor_paracmp.exe")
TOOL_RUNTIME = ("zce.dll", "libpq.dll", "libssl-3-x64.dll", "libcrypto-3-x64.dll",
                "libintl-9.dll", "libiconv-2.dll", "libwinpthread-1.dll")
FORBIDDEN_LEGACY = re.compile(r"(^|/)(hostvm\.xml|hostvm\.d|hostvm\.exe|hostctrl\.exe|hostvm\.default\.xml)(/|$)", re.I)
VC_RUNTIME_DLLS = re.compile(r"^(msvcp140(_\d+|_atomic_wait|_codecvt_ids)?|vcruntime140(_1|_threads)?|concrt140|vccorlib140|vcomp140)\.dll$", re.I)


def find_workspace(start):
    """The cxxproj workspace: the first parent with hosts/KeelHost and apps/KeelDeck."""
    for parent in [start, *start.parents]:
        if (parent / "hosts" / "KeelHost").is_dir() and (parent / "apps" / "KeelDeck").is_dir():
            return parent
    return None


def find_vswhere_install():
    vswhere = Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")) / "Microsoft Visual Studio" / "Installer" / "vswhere.exe"
    if not vswhere.exists():
        return None
    result = subprocess.run([str(vswhere), "-utf8", "-latest", "-products", "*",
                             "-requires", "Microsoft.Component.MSBuild",
                             "-property", "installationPath"], capture_output=True,
                            encoding="utf-8", errors="replace")
    path = result.stdout.strip().splitlines()
    return Path(path[0]) if path else None


def find_msbuild():
    install = find_vswhere_install()
    if install:
        for candidate in sorted(install.glob("MSBuild/*/Bin/amd64/MSBuild.exe")) + sorted(install.glob("MSBuild/*/Bin/MSBuild.exe")):
            return candidate
    found = shutil.which("msbuild")
    return Path(found) if found else None


def find_vc_redist():
    """vc_redist.x64.exe of the newest MSVC toolset in Visual Studio: the binaries need at least the
    runtime of the toolset that built them."""
    install = find_vswhere_install()
    if not install:
        return None
    candidates = []
    for directory in (install / "VC" / "Redist" / "MSVC").glob("*"):
        if re.fullmatch(r"\d+\.\d+\.\d+", directory.name) and (directory / "vc_redist.x64.exe").is_file():
            candidates.append((tuple(int(x) for x in directory.name.split(".")), directory / "vc_redist.x64.exe"))
    return max(candidates)[1] if candidates else None


def find_seven_zip():
    for candidate in (shutil.which("7z"), r"C:\Program Files\7-Zip\7z.exe"):
        if candidate and Path(candidate).is_file():
            return Path(candidate)
    return None


def file_version(path):
    """FileVersion of a PE file, "a.b.c.d", from its VS_FIXEDFILEINFO as Windows reads it (a byte
    search could hit a signature inside an embedded archive)."""
    import ctypes
    from ctypes import wintypes
    version = ctypes.WinDLL("version")
    size = version.GetFileVersionInfoSizeW(str(path), None)
    if not size:
        raise ValueError(f"{path} has no version resource")
    buffer = ctypes.create_string_buffer(size)
    if not version.GetFileVersionInfoW(str(path), 0, size, buffer):
        raise ValueError(f"cannot read the version resource of {path}")
    info, length = ctypes.c_void_p(), wintypes.UINT()
    if not version.VerQueryValueW(buffer, "\\", ctypes.byref(info), ctypes.byref(length)):
        raise ValueError(f"{path} has no fixed file info")
    _signature, _struct, ms, ls = struct.unpack_from("<IIII", ctypes.string_at(info.value, length.value))
    return f"{ms >> 16}.{ms & 0xFFFF}.{ls >> 16}.{ls & 0xFFFF}"


def pe_imports(path):
    """Names of the DLLs a PE file imports, normal and delay-loaded."""
    data = Path(path).read_bytes()
    if data[:2] != b"MZ":
        raise ValueError(f"{path} is not a PE file")
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[pe:pe + 4] != b"PE\0\0":
        raise ValueError(f"{path} is not a PE file")
    sections_count = struct.unpack_from("<H", data, pe + 6)[0]
    optional_size = struct.unpack_from("<H", data, pe + 20)[0]
    optional = pe + 24
    magic = struct.unpack_from("<H", data, optional)[0]
    directories = optional + (112 if magic == 0x20B else 96)
    sections = []
    for i in range(sections_count):
        base = optional + optional_size + 40 * i
        vsize, va, rawsize, rawptr = struct.unpack_from("<IIII", data, base + 8)
        sections.append((va, max(vsize, rawsize), rawptr))

    def offset(rva):
        for va, size, rawptr in sections:
            if va <= rva < va + size:
                return rawptr + rva - va
        raise ValueError(f"{path}: RVA {rva:#x} is outside every section")

    def name_at(rva):
        start = offset(rva)
        return data[start:data.index(b"\0", start)].decode("ascii")

    names = []
    import_rva, _ = struct.unpack_from("<II", data, directories + 8 * 1)
    if import_rva:
        entry = offset(import_rva)
        while True:
            name_rva = struct.unpack_from("<I", data, entry + 12)[0]
            if name_rva == 0:
                break
            names.append(name_at(name_rva))
            entry += 20
    delay_rva, _ = struct.unpack_from("<II", data, directories + 8 * 13)
    if delay_rva:
        entry = offset(delay_rva)
        while True:
            name_rva = struct.unpack_from("<I", data, entry + 4)[0]
            if name_rva == 0:
                break
            names.append(name_at(name_rva))
            entry += 32
    return names


def import_is_available(name, search_dirs, system_dir):
    lower = name.lower()
    if lower.startswith(("api-ms-win-", "ext-ms-")) or VC_RUNTIME_DLLS.match(lower):
        return True
    if any((directory / name).is_file() for directory in search_dirs):
        return True
    return (system_dir / name).is_file()


def decode_output(value):
    if value is None:
        return ""
    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace")
    return value


def format_subprocess_output(stdout, stderr):
    out = decode_output(stdout).strip()
    err = decode_output(stderr).strip()
    return f"stdout:\n{out or '<empty>'}\nstderr:\n{err or '<empty>'}"


@contextmanager
def build_lock(lock_path=BUILD_LOCK_FILE):
    """Acquire an exclusive cross-process lock covering staging, packing, and installer build."""
    lock_path = Path(lock_path)
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR)
    locked = False
    try:
        os.lseek(fd, 0, os.SEEK_SET)
        if os.name == "nt":
            try:
                msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
                locked = True
            except OSError as exc:
                raise SystemExit(
                    f"Another FrontAPCSetup build is already running (lock held: {lock_path}): {exc}"
                ) from exc
        os.lseek(fd, 1, os.SEEK_SET)
        os.ftruncate(fd, 1)
        os.write(fd, f"pid={os.getpid()}\n".encode("ascii"))
        yield lock_path
    finally:
        if locked and os.name == "nt":
            try:
                os.lseek(fd, 0, os.SEEK_SET)
                msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
            except OSError:
                pass
        os.close(fd)


def read_pe_resource(pe_path, res_type, res_id):
    """Read an embedded Win32 resource payload directly from a PE binary."""
    import ctypes
    from ctypes import wintypes

    LOAD_LIBRARY_AS_DATAFILE = 0x00000002
    LOAD_LIBRARY_AS_IMAGE_RESOURCE = 0x00000020
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.LoadLibraryExW.argtypes = [wintypes.LPCWSTR, wintypes.HANDLE, wintypes.DWORD]
    kernel32.LoadLibraryExW.restype = wintypes.HMODULE
    kernel32.FindResourceW.argtypes = [wintypes.HMODULE, ctypes.c_void_p, wintypes.LPCWSTR]
    kernel32.FindResourceW.restype = wintypes.HRSRC
    kernel32.SizeofResource.argtypes = [wintypes.HMODULE, wintypes.HRSRC]
    kernel32.SizeofResource.restype = wintypes.DWORD
    kernel32.LoadResource.argtypes = [wintypes.HMODULE, wintypes.HRSRC]
    kernel32.LoadResource.restype = wintypes.HGLOBAL
    kernel32.LockResource.argtypes = [wintypes.HGLOBAL]
    kernel32.LockResource.restype = ctypes.c_void_p
    kernel32.FreeLibrary.argtypes = [wintypes.HMODULE]
    kernel32.FreeLibrary.restype = wintypes.BOOL

    hmod = kernel32.LoadLibraryExW(str(pe_path), None,
                                   LOAD_LIBRARY_AS_DATAFILE | LOAD_LIBRARY_AS_IMAGE_RESOURCE)
    if not hmod:
        raise OSError(ctypes.get_last_error(), f"LoadLibraryExW failed for {pe_path}")
    try:
        res_info = kernel32.FindResourceW(hmod, ctypes.c_void_p(int(res_id)), str(res_type))
        if not res_info:
            raise ValueError(f"{pe_path} does not contain resource {res_type}/{res_id}")
        size = kernel32.SizeofResource(hmod, res_info)
        if not size:
            raise ValueError(f"{pe_path} resource {res_type}/{res_id} is empty")
        res_handle = kernel32.LoadResource(hmod, res_info)
        if not res_handle:
            raise OSError(ctypes.get_last_error(), f"LoadResource failed for {pe_path}")
        ptr = kernel32.LockResource(res_handle)
        if not ptr:
            raise OSError(ctypes.get_last_error(), f"LockResource failed for {pe_path}")
        return ctypes.string_at(ptr, size)
    finally:
        kernel32.FreeLibrary(hmod)


def check_sources(components):
    missing = [f"{source} (for {member})" for c in components for member, source in c.files.items()
               if not Path(source).is_file()]
    if missing:
        raise SystemExit("Missing build outputs:\n  " + "\n  ".join(missing))


def check_package_definitions(components):
    """Install.rc, resource.h and Install.lua must agree with the archives built here."""
    rc = INSTALL_RC.read_text(encoding="utf-8", errors="replace")
    header = RESOURCE_H.read_text(encoding="utf-8-sig")
    lua = INSTALL_LUA.read_text(encoding="utf-8")
    defines = {name: int(value) for name, value in re.findall(r"#define\s+(IDR_PKG_\w+)\s+(\d+)", header)}
    rc_archives = {}
    for name, file in re.findall(r"^(IDR_PKG_\w+)\s+INSTALLSOFT\s+\"res\\\\([^\"]+)\"", rc, re.M):
        if name not in defines:
            raise SystemExit(f"Install.rc uses {name}, which resource.h does not define")
        rc_archives[file] = defines[name]
    built = {c.archive: c.res_id for c in components}
    if rc_archives != built:
        raise SystemExit(f"Install.rc INSTALLSOFT {rc_archives} does not match the archives {built}")
    lua_ids = sorted(int(x) for x in re.findall(r"\bres\s*=\s*(\d+)", lua))
    if lua_ids != sorted(built.values()):
        raise SystemExit(f"Install.lua COMPONENTS res IDs {lua_ids} do not match the archives {sorted(built.values())}")


def check_module_xml(path, name):
    module = ElementTree.parse(path).getroot()
    dll = f"kh_{name.lower()}.dll"
    if module.tag != "module" or module.get("name") != name or module.find(f"library[@windows='{dll}']") is None:
        raise SystemExit(f"{path} does not describe module {name} with {dll}")
    if module.find(f"vmtype[@name='{name}']") is None:
        raise SystemExit(f"{path} does not provide vmtype {name}")


def stage(components, stage_root=STAGE_ROOT):
    stage_root = Path(stage_root)
    if stage_root.exists():
        shutil.rmtree(stage_root)
    for component in components:
        root = stage_root / Path(component.archive).stem
        for member, source in component.files.items():
            target = root / PureWindowsPath(member)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
    print(f"Staged {sum(len(c.files) for c in components)} files under {stage_root}")


def msbuild(msbuild_exe, target, platform_toolset):
    command = [str(msbuild_exe), str(SLN_FILE), "/p:Configuration=Release", "/p:Platform=x64",
               f"/t:{target}", "/m", "/nologo", "/v:minimal"]
    if platform_toolset:
        command.append(f"/p:PlatformToolset={platform_toolset}")
    subprocess.run(command, check=True)


def write_versions(version, vc_redist_version):
    """Writes the release version and the bundled vc_redist's into the sources; returns their
    original bytes for restore_sources()."""
    numbers = version.split(".")
    comma = ",".join(numbers)
    originals = {}

    def rewrite(path, substitutions):
        raw = path.read_bytes()
        originals[path] = raw
        text = raw.decode("utf-8")
        for pattern, replacement in substitutions:
            text, count = re.subn(pattern, replacement, text, flags=re.M)
            if count == 0:
                raise SystemExit(f"{path}: no match for {pattern}")
        path.write_bytes(text.encode("utf-8"))

    rewrite(INSTALL_LUA, [
        (r'^local _VERSION = "[^"]*"', f'local _VERSION = "{version}"'),
        (r'^local VC_REDIST_VERSION = "[^"]*"', f'local VC_REDIST_VERSION = "{vc_redist_version}"'),
    ])
    for rc in (INSTALL_RC, UNINSTALL_RC):
        rewrite(rc, [
            (r"^ FILEVERSION [\d,]+", f" FILEVERSION {comma}"),
            (r"^ PRODUCTVERSION [\d,]+", f" PRODUCTVERSION {comma}"),
            (r'VALUE "FileVersion", "[^"]*"', f'VALUE "FileVersion", "{version}"'),
            (r'VALUE "ProductVersion", "[^"]*"', f'VALUE "ProductVersion", "{version}"'),
        ])
    return originals


def file_fingerprint(path):
    """"<size>:<FNV-1a 32-bit, 8 hex digits>" of a file, as Install.lua's FileFingerprint() computes it."""
    data = Path(path).read_bytes()
    value = 0x811C9DC5
    for byte in data:
        value = ((value ^ byte) * 0x01000193) & 0xFFFFFFFF
    return f"{len(data)}:{value:08x}"


def write_deck_fingerprints(stage_root=STAGE_ROOT, install_lua=INSTALL_LUA):
    """Checks the staged Deck/keeldeck_core.dll and Deck/branding.ini, the very copies pack() puts into
    KeelDeck.7z (review round 2 of #43: not the deploy directory or dist/, which may have changed since
    stage()), and writes their fingerprints into Install.lua for CheckDeckFiles(), which only warns.
    Run after write_versions(), whose originals restore Install.lua."""
    deck = Path(stage_root) / "KeelDeck" / "Deck"
    core, branding = deck / "keeldeck_core.dll", deck / "branding.ini"
    check_deck_keelcon_signin(core, branding)
    fingerprints = {"branding.ini": file_fingerprint(branding), "keeldeck_core.dll": file_fingerprint(core)}
    text = install_lua.read_bytes().decode("utf-8")
    for constant, name in (("DECK_BRANDING_FINGERPRINT", "branding.ini"), ("DECK_CORE_FINGERPRINT", "keeldeck_core.dll")):
        text, count = re.subn(rf'^local {constant} = "[0-9a-f:]*"', f'local {constant} = "{fingerprints[name]}"',
                              text, flags=re.M)
        if count != 1:
            raise SystemExit(f"{install_lua}: no single 'local {constant} = ...' line")
    install_lua.write_bytes(text.encode("utf-8"))
    return fingerprints


def restore_sources(originals):
    for path, raw in originals.items():
        path.write_bytes(raw)


def current_version(install_lua=INSTALL_LUA):
    match = re.search(r'^local _VERSION = "([^"]*)"', Path(install_lua).read_text(encoding="utf-8"), re.M)
    return match.group(1) if match else None


def is_valid_version(version):
    return bool(
        re.fullmatch(r"\d+\.\d+\.\d+\.\d+", version or "")
        and all(int(x) <= 65535 for x in version.split("."))
    )


def resolve_version(explicit_version, install_lua=INSTALL_LUA):
    version = explicit_version if explicit_version is not None else current_version(install_lua)
    if not is_valid_version(version):
        # The value is shown only when it is made of digits and dots: a mistyped argument could be
        # anything, the key's path among them.
        shown = f" {version!r}" if re.fullmatch(r"[0-9.]{1,40}", version or "") else ""
        raise SystemExit(
            f"Invalid version{shown} (expected a.b.c.d with each field 0..65535)"
        )
    return version


class Component:
    def __init__(self, archive, res_id, files):
        self.archive = archive        # Install/res/<archive>
        self.res_id = res_id          # INSTALLSOFT resource ID, as in resource.h and Install.lua
        self.files = files            # {path under the install path: source file}



def collect_python_files(python_dir):
    """The script host (Host/modules/FrontSensor/frontsensor_scripthost.exe) loads python313.dll from
    beside itself, and its default Python home is ../WinPy313/python relative to the executable:
    Host/modules/WinPy313/python, the same place KeelBaseSetup uses for KeelSim. The scripts may only
    import standard modules (math, statistics, datetime, ...), so the stock standard library goes in
    and never the build machine's packages."""
    module_path = f"Host/modules/{MODULE_NAME}"
    home_path = "Host/modules/WinPy313/python"
    files = {
        f"{module_path}/python313.dll": python_dir / "python313.dll",
        f"{module_path}/python3.dll": python_dir / "python3.dll",
        f"{home_path}/LICENSE.txt": python_dir / "LICENSE.txt",
    }
    if not (python_dir / "Lib" / "encodings" / "__init__.py").is_file() or not (python_dir / "DLLs").is_dir():
        raise SystemExit(f"{python_dir} is not a complete Windows Python 3.13 installation; pass --python-dir")
    excluded = {"__pycache__", "site-packages", "ensurepip", "test", "idlelib", "tkinter", "turtledemo"}
    for directory in ("Lib", "DLLs"):
        for path in sorted((python_dir / directory).rglob("*")):
            relative = path.relative_to(python_dir)
            if excluded.isdisjoint(relative.parts) and path.is_file() and path.suffix not in (".pyc", ".pyo"):
                files[f"{home_path}/{relative.as_posix()}"] = path
    return files


# What Deck/license/ may hold: third-party notices and license texts (package_windows.ps1 collects
# them), and the LGPL source offer for Qwt (sources/<name>.zip with its .sha256). Anything else there
# (a certificate, a key, a license file of ours) fails the build instead of being packed.
DECK_LICENSE_SUFFIXES = {".txt", ".md", ".html", ".json"}
DECK_LICENSE_SOURCE_SUFFIXES = {".zip", ".sha256"}

# Files that are keys, certificates or licenses: never packed, wherever they come from.
SENSITIVE_SUFFIXES = {".key", ".der", ".pem", ".pfx", ".p12", ".dek", ".dongle", ".lic", ".kbas", ".crt", ".cer"}


def deck_license_file_allowed(relative):
    """relative: the path under the deck directory, license/... ."""
    suffix = relative.suffix.lower()
    if suffix in DECK_LICENSE_SUFFIXES:
        return True
    return len(relative.parts) == 3 and relative.parts[1] == "sources" and suffix in DECK_LICENSE_SOURCE_SUFFIXES


# The directories of a package_windows.ps1 deployment: Qt plugin folders, translations, licenses and
# KeelDeck's plugins. Anything else in --deck-dir (a stray build tree, a second plugin folder) fails
# the build instead of being packed.
DECK_SUBDIRS = {"plugins", "platforms", "styles", "imageformats", "iconengines", "tls", "generic",
                "networkinformation", "translations", "license"}


def collect_deck_files(deck_dir):
    """Stage the KeelDeck deployment prepared by tools/package_windows.ps1, with SoftSensorPlugin and
    KeelBasePlugin only."""
    required = ("KeelDeck.exe", "keeldeck_core.dll", "libQWT.dll", "Qt6Core.dll", "qt.conf",
                "kbase_client.dll",  # KeelBasePlugin's data-plane client, beside KeelDeck.exe
                "platforms/qwindows.dll", "license/README.md",
                *(f"plugins/{name}" for name in DECK_PLUGINS))
    files = {f"Deck/{member}": deck_dir / member for member in required}
    for path in sorted(deck_dir.rglob("*")):
        if not path.is_file() or path.name.startswith("."):
            continue
        relative = path.relative_to(deck_dir)
        # Only license/ nests (per-component license folders); the Qt plugin folders are flat.
        if len(relative.parts) > 1 and (relative.parts[0] not in DECK_SUBDIRS
                                        or (len(relative.parts) > 2 and relative.parts[0] != "license")):
            raise SystemExit(f"{deck_dir}: unexpected {relative.as_posix()} (not part of a package_windows.ps1 deployment)")
        if len(relative.parts) == 2 and relative.parts[0] == "plugins" and path.name not in DECK_PLUGINS:
            raise SystemExit(f"{deck_dir}: unexpected KeelDeck plugin {path.name} (FrontAPC ships {', '.join(DECK_PLUGINS)} only)")
        if relative.parts[0] == "license" and not deck_license_file_allowed(relative):
            raise SystemExit(f"{deck_dir}: {relative.as_posix()} is not a third-party notice "
                             f"({', '.join(sorted(DECK_LICENSE_SUFFIXES))}, or sources/*.zip with its .sha256)")
        if relative.parts[0] == "license" or path.suffix.lower() in (".dll", ".qm"):
            files[f"Deck/{relative.as_posix()}"] = path
    # Ours, not the one package_windows.ps1 copied: the setup owns the product's branding.
    files["Deck/branding.ini"] = DECK_BRANDING
    check_deck_keelcon_signin(deck_dir / "keeldeck_core.dll", DECK_BRANDING)
    return files


# KeelCon sign-in. FrontAPC ships KeelBasePlugin, whose license page (inside a KBase project:
# Settings -> License) signs in to KeelCon for online activation through keeldeck_core's sign-in.
# So keeldeck_core.dll must keep the sign-in: a build with /p:KeelDeckEnableKeelConSignIn=false
# (CMake: -DKEELDECK_ENABLE_KEELCON_SIGNIN=OFF) carries this message and answers every sign-in with
# it, leaving only offline activation. What FrontAPC does not show is the framework's own
# "KeelCon: Sign In" button on the main toolbar, there with or without a KBase project:
# branding-frontapc.ini turns it off with [KeelCon] AccountButton=false. Only a keeldeck_core.dll
# that reads that key (it carries the key's UTF-16 name) honours it; an older one would show the
# button on every window, so the build refuses it.
# With the key false, the same core also leaves the shared KeelCon session alone until the user acts
# in a plugin (no startup restore, verify or refresh: keelcontrol/KeelDeck#519, review round 1); a
# core with that mode carries the log line it prints instead (8-bit, a qInfo() format string).
KEELCON_SIGNIN_DISABLED_MARKER = "KeelCon sign-in is disabled in this build.".encode("utf-16-le")
KEELCON_ACCOUNT_BUTTON_KEY = "KeelCon/AccountButton".encode("utf-16-le")
KEELCON_ON_DEMAND_MARKER = b"KeelCon: sessions on demand, startup restore skipped"
BRANDING_FALSE = ("false", "0", "no", "off")  # what KeelDeck's readIniSettingBool() takes as false


def ini_keelcon_account_button(data):
    """The value QSettings (IniFormat) gives KeelCon/AccountButton in this branding.ini (bytes), or
    None when it gives none. Rather than re-implement QSettings' INI reader (key escapes such as %XX
    and %UXXXX, '\\' as '/', quoting, line continuation, which whitespace it trims), only a canonical
    form is accepted, one in which QSettings has nothing to unescape or join, so it reads every line
    as written (review round 2 of #43). Every line except comments (';' in the first column) must be
    printable ASCII without leading or trailing blanks and without '%', '\\' or '"'. The key must be
    exactly one line "AccountButton=<word>" in exactly one [KeelCon] section; any other line that
    mentions AccountButton, in any case and in any section (QSettings reads "KeelCon/AccountButton="
    under [General] as the same key), is refused (SystemExit)."""
    def refuse(why):
        raise SystemExit(f"branding.ini: {why}; write exactly one 'AccountButton=false' in one [KeelCon] section")
    if isinstance(data, str):
        data = data.encode("utf-8")
    if data.startswith(b"\xef\xbb\xbf"):
        refuse("it starts with a byte order mark")
    section, seen_section, value = b"General", False, None
    for number, line in enumerate(data.splitlines(), 1):  # \r, \n or \r\n, as QSettings splits them
        if not line or line.startswith(b";"):
            continue
        if any(c < 0x20 or c > 0x7e for c in line):
            refuse(f"line {number} has a byte that is not printable ASCII (a tab, a no-break space, ...)")
        if line != line.strip(b" "):
            refuse(f"line {number} starts or ends with a blank")
        for c in (b"%", b"\\", b'"'):
            if c in line:
                refuse(f"line {number} has {c.decode()!r}, which QSettings unescapes, joins or unquotes")
        if line.startswith(b"["):
            if not line.endswith(b"]"):
                refuse(f"line {number} is a malformed section header")
            section = line[1:-1]
            if section.lower() == b"keelcon":
                if section != b"KeelCon":
                    refuse(f"section [{section.decode()}] is not [KeelCon]")
                if seen_section:
                    refuse("[KeelCon] appears twice")
                seen_section = True
            if b"accountbutton" in section.lower():
                refuse(f"section [{section.decode()}]")
            continue
        if section == b"KeelCon" and b"=" not in line:
            refuse(f"line {number} in [KeelCon] has no '='")
        if b"accountbutton" not in line.lower():
            continue
        match = re.fullmatch(rb"AccountButton=([A-Za-z0-9]+)", line)
        if section != b"KeelCon" or not match:
            refuse(f"line {number} ({line.decode()!r} in [{section.decode()}])")
        if value is not None:
            refuse("AccountButton appears twice")
        value = match.group(1).decode()
    return value


def check_deck_keelcon_signin(core_dll, branding_ini):
    data = core_dll.read_bytes()
    if KEELCON_SIGNIN_DISABLED_MARKER in data:
        raise SystemExit(f"{core_dll} is built without the KeelCon sign-in, so KBase online activation "
                         "would fail: rebuild keeldeck_core.dll without /p:KeelDeckEnableKeelConSignIn=false")
    if KEELCON_ACCOUNT_BUTTON_KEY not in data or KEELCON_ON_DEMAND_MARKER not in data:
        raise SystemExit(f"{core_dll} does not keep the KeelCon sign-in to the KBase project (branding.ini "
                         "[KeelCon] AccountButton with on-demand sessions), so the \"KeelCon: Sign In\" "
                         "button or a startup session check would come without a KBase project: rebuild "
                         "keeldeck_core.dll from a KeelDeck that has keelcontrol/KeelDeck#519")
    value = ini_keelcon_account_button(Path(branding_ini).read_bytes())
    if value is None or value.lower() not in BRANDING_FALSE:
        raise SystemExit(f"{Path(branding_ini).name}: [KeelCon] AccountButton must be false "
                         "(the KeelCon sign-in belongs on the KBase license page only)")


def deploy_modeler(modeler_exe, qwt_dll, translations_ts, qt_bin, work_dir):
    """Deploy FrontSensor.exe with windeployqt into work_dir: the Qt runtime, libQWT.dll (the
    modeler links KeelDeck's shared Qwt) and translations/FrontSensor_zh_CN.qm next to it, where
    main.cpp loads it from. The VC++ runtime comes from Common.7z."""
    work_dir = Path(work_dir)
    if work_dir.exists():
        shutil.rmtree(work_dir)
    work_dir.mkdir(parents=True)
    shutil.copy2(modeler_exe, work_dir / "FrontSensor.exe")
    shutil.copy2(qwt_dll, work_dir / "libQWT.dll")
    windeployqt = Path(qt_bin) / "windeployqt.exe"
    lrelease = Path(qt_bin) / "lrelease.exe"
    subprocess.run([str(windeployqt), "--release", "--no-compiler-runtime", "--no-opengl-sw",
                    "--no-system-d3d-compiler", "--translations", "zh_CN,en",
                    str(work_dir / "FrontSensor.exe")], check=True, stdout=subprocess.DEVNULL)
    (work_dir / "translations").mkdir(exist_ok=True)
    subprocess.run([str(lrelease), str(translations_ts), "-qm",
                    str(work_dir / "translations" / "FrontSensor_zh_CN.qm")], check=True,
                   stdout=subprocess.DEVNULL)
    return {f"Modeler/{path.relative_to(work_dir).as_posix()}": path
            for path in sorted(work_dir.rglob("*")) if path.is_file()}


def check_openssl(host_dir):
    """libssl and libcrypto come as a pair from one directory, both new enough."""
    versions = set()
    for name in OPENSSL_DLLS:
        path = host_dir / name
        if not path.is_file() or path.is_symlink():
            raise SystemExit(f"{path} is missing or a link")
        version = tuple(int(x) for x in file_version(path).split("."))
        if version[:3] < MIN_OPENSSL_VERSION:
            raise SystemExit(f"{path} is OpenSSL {version}, older than {MIN_OPENSSL_VERSION}")
        versions.add(version)
    if len(versions) != 1:
        raise SystemExit(f"{host_dir}: {OPENSSL_DLLS} have different versions {sorted(versions)}")


def collect_keelbase_files(args, guarded_files=None):
    """FrontAPC's own KeelBase in the server archive: the module (the plain engine of a development
    build, or the activation module plus the guarded payload of a release), kbase_client.dll, which
    FrontSensor loads from this module directory for kbase://, and the templates Install.lua turns
    into the instance kbase01 (keelhost.d/030-kbase.xml) and its database ports."""
    module_dir = args.keelbase_module_dir
    files = {
        f"Host/modules/{KB_MODULE_NAME}/kbase_client.dll": module_dir / "kbase_client.dll",
        "Host/keelhost.d/030-kbase.xml.template": KB_FRAGMENT_TEMPLATE,
        "Host/kbase_server.json.template": KB_PORTS_TEMPLATE,
    }
    if guarded_files is None:
        files.update({f"Host/modules/{KB_MODULE_NAME}/{name}": module_dir / name
                      for name in ("kh_keelbase.dll", "module.xml")})
    else:
        files.update(guarded_files)
    return files


# FrontAPC's TCP ports (README "端口"), inside 7840-7849 and apart from HostVM/TaijiMPC6 (22500/22501
# and the instances' automatic range beside them), KeelBaseSetup (7820-7829) and KeelDeck/KeelCon
# (7830/7831). Install.lua's messages name the same ports.
PORT_PLAN = {
    "control": 7840,        # keelhost.xml hostvm_info vmport (zmis; KeelDeck's DefaultLinkPort)
    "events": 7841,         # keelhost.xml hostvm_info stormport
    "kbase01 REST": 7842,   # kbase_server.json rest_port
    "kbase01 data": 7843,   # kbase_server.json data_port
    "kbase01 RPC": 7844,    # 030-kbase.xml vmport
    "fs01 RPC": 7845,       # 020-frontsensor.xml vmport
}


def port_plan(host_config, fs_fragment=FRAGMENT_TEMPLATE, kb_fragment=KB_FRAGMENT_TEMPLATE,
              kb_ports=KB_PORTS_TEMPLATE):
    """The ports the seeds this build ships give FrontAPC, by PORT_PLAN's names (None where a seed
    does not say, or not as a number)."""
    def number(value):
        return int(value) if isinstance(value, str) and value.isdigit() else (
            value if isinstance(value, int) and not isinstance(value, bool) else None)

    def subvm_port(path, name):
        # As KeelHost reads a fragment: the root <hostvm_fragment> and its direct <subvm_info>
        # children only (a nested or CDATA sample declares nothing).
        root = ElementTree.parse(path).getroot()
        if root.tag != "hostvm_fragment":
            return None
        ports = [e.get("vmport") for e in root.findall("subvm_info") if e.get("vmname") == name]
        return number(ports[0]) if len(ports) == 1 else None

    host_root = ElementTree.parse(host_config).getroot()
    info = host_root.find("hostvm_info") if host_root.tag == "hostvm_server" else None
    kb = json.loads(Path(kb_ports).read_text(encoding="utf-8-sig"))
    return {
        "control": number(info.get("vmport")) if info is not None else None,
        "events": number(info.get("stormport")) if info is not None else None,
        "kbase01 REST": number(kb.get("rest_port")),
        "kbase01 data": number(kb.get("data_port")),
        "kbase01 RPC": subvm_port(kb_fragment, KB_INSTANCE_NAME),
        "fs01 RPC": subvm_port(fs_fragment, INSTANCE_NAME),
    }


def check_port_plan(plan):
    """The shipped seeds must give FrontAPC exactly PORT_PLAN: Install.lua, the README and the
    installer's messages promise those ports (fs01 on 7845, not KeelHost's automatic range)."""
    wrong = [f"{name}: {plan.get(name)} (expected {port})" for name, port in PORT_PLAN.items() if plan.get(name) != port]
    if wrong:
        raise SystemExit("The shipped configuration seeds do not give FrontAPC its ports:\n  " + "\n  ".join(wrong))


def collect_components(args, modeler_files, guarded_files=None):
    """The archives and what goes into each, with the paths they get under the install path
    (default C:\\FrontAPC): Host\\ is FrontAPC's own KeelHost with the FrontSensor and KeelBase modules,
    Deck\\ the client, Modeler\\ the offline modeler, Tools\\ the command-line tools, Redist\\ the
    runtime installers, Uninstall\\ the uninstaller."""
    host_dir, module_dir, fs_bin = args.host_dir, args.module_dir, args.fs_bin
    common = {
        "Redist/vc_redist.x64.exe": args.vc_redist,
        "Uninstall/UnInstall.exe": OUTPUT_DIR / "UnInstall.exe",
    }
    opc = {
        "Redist/opc/GBDA_Install_Prereq_x64.msi": args.opc_dir / "GBDA_Install_Prereq_x64.msi",
        "Redist/opc/GBDA_Install_Prereq_x86.msi": args.opc_dir / "GBDA_Install_Prereq_x86.msi",
    }
    server = {f"Host/{name}": host_dir / name for name in HOST_FILES}
    server.update({
        "Host/keelhost.default.xml": args.host_config,
        "Host/keelhost.d/020-frontsensor.xml.template": FRAGMENT_TEMPLATE,
    })
    # The module and its script host: zssm_script_proc.cpp looks for frontsensor_scripthost.exe
    # beside the module (the KeelHostModuleFiles of libsoftsensor_module.vcxproj puts it there).
    server.update({f"Host/modules/{MODULE_NAME}/{name}": module_dir / name
                   for name in ("kh_frontsensor.dll", "module.xml", "frontsensor_scripthost.exe")})
    server.update(collect_keelbase_files(args, guarded_files))
    tools = {f"Tools/{name}": fs_bin / name for name in TOOL_EXES}
    tools.update({f"Tools/{name}": host_dir / name for name in TOOL_RUNTIME})
    components = [
        Component("Common.7z", 150, common),
        Component("OpcCore.7z", 151, opc),
        Component(SERVER_ARCHIVE_NAME, 160, server),
        Component("FrontAPCPython.7z", 161, collect_python_files(args.python_dir)),
        Component("KeelDeck.7z", 162, collect_deck_files(args.deck_dir)),
        Component("Modeler.7z", 163, modeler_files),
        Component("FrontAPCTools.7z", 164, tools),
    ]
    for component in components:
        for member in component.files:
            if FORBIDDEN_LEGACY.search(member):
                raise SystemExit(f"{component.archive}: legacy HostVM file {member} must not be packaged")
    return components


def check_server_modules(components):
    """FrontAPC's KeelHost carries the FrontSensor and KeelBase modules only (and the script host's Python)."""
    for component in components:
        for member in component.files:
            parts = PureWindowsPath(member).parts
            if len(parts) > 3 and parts[0] == "Host" and parts[1] == "modules" \
                    and parts[2] not in (MODULE_NAME, KB_MODULE_NAME, "WinPy313"):
                raise SystemExit(f"{component.archive}: {member} is not part of FrontAPC (modules: {MODULE_NAME} and {KB_MODULE_NAME} only)")


def check_imports(components, stage_root=STAGE_ROOT, kb=None, guard_crt_dlls=frozenset()):
    """Every DLL a staged binary imports must be found where Windows will look at run time: the
    binary's own directory, Host/ (the KeelHost process loads the module and starts the script host),
    Windows, or the VC++ runtime that Common.7z installs. The protected KeelBase worker's binaries
    (GUARD_PREFIX) are checked as KeelBaseSetup checks them: against their own directory, the CRT
    DLLs bundled there and the Windows system DLLs only, never Host/; its encrypted engine was
    checked in plain text before it was packed."""
    stage_root = Path(stage_root)
    system_dir = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32"
    host_dir = stage_root / Path(SERVER_ARCHIVE_NAME).stem / "Host"
    problems = []
    for component in components:
        root = stage_root / Path(component.archive).stem
        for member in component.files:
            path = root / PureWindowsPath(member)
            if path.suffix.lower() not in (".exe", ".dll", ".pyd"):
                continue
            if kb is not None and member.lower().startswith(GUARD_PREFIX.lower()):
                if member == GUARD_PREFIX + kb.GUARD_ENGINE:
                    continue
                guard_dir = root / PureWindowsPath(GUARD_PREFIX)
                for name in pe_imports(path):
                    if not kb.guard_import_is_available(name, [path.parent, guard_dir], guard_crt_dlls):
                        problems.append(f"{member} imports {name}, which the protected KeelBase payload does not carry")
                continue
            search = [path.parent]
            top = PureWindowsPath(member).parts[0]
            if top == "Host":
                search.append(host_dir)
            if top in ("Deck", "Modeler", "Tools"):
                search.append(root / top)
            if member.startswith("Host/modules/WinPy313/python/"):
                # The script host has python313.dll loaded before it imports an extension module.
                search.append(stage_root / "FrontAPCPython" / "Host" / "modules" / MODULE_NAME)
            if member == f"Host/modules/{MODULE_NAME}/frontsensor_scripthost.exe":
                search.append(stage_root / "FrontAPCPython" / "Host" / "modules" / MODULE_NAME)
            for name in pe_imports(path):
                if not import_is_available(name, search, system_dir):
                    problems.append(f"{member} imports {name}, which the package does not carry")
    if problems:
        raise SystemExit("Unresolved imports:\n  " + "\n  ".join(problems))
    print("Import check passed")


@contextmanager
def module_check_dir(stage_root=STAGE_ROOT, verify_dir=None):
    """Where the module check runs: stage_root/_check (the stage is this build's own), or, with
    verify_dir, a directory of this run's own made inside it (frontapc-check-*), so that nothing
    already in verify_dir is touched, whoever put it there (another build, KeelBaseSetup's _check).
    Only that directory is removed afterwards."""
    if verify_dir is None:
        check_root = Path(stage_root) / "_check"
        if check_root.exists():
            shutil.rmtree(check_root)
        try:
            yield check_root
        finally:
            if check_root.exists():
                shutil.rmtree(check_root)
        return
    own = Path(tempfile.mkdtemp(prefix="frontapc-check-", dir=verify_dir))
    try:
        yield own / "_check"
    finally:
        shutil.rmtree(own, ignore_errors=True)


def check_module_loads(stage_root=STAGE_ROOT, protected=False, verify_dir=None):
    """Load the packaged modules and resolve fs01 and kbase01 without starting the service. The
    guarded KeelBase worker refuses a module directory that it, or any ancestor, lets a non-trusted
    principal write to: a protected build can run the check in verify_dir instead (see
    projects/KeelBaseSetup/README.md, --guard-verify-dir)."""
    stage_root = Path(stage_root)
    with module_check_dir(stage_root, verify_dir if protected else None) as check_root:
        run_module_check(stage_root, check_root, protected)


def run_module_check(stage_root, check_root, protected):
    shutil.copytree(stage_root / Path(SERVER_ARCHIVE_NAME).stem, check_root)
    shutil.copytree(stage_root / "FrontAPCPython", check_root, dirs_exist_ok=True)
    host = check_root / "Host"
    shutil.copy2(host / "keelhost.default.xml", host / "keelhost.xml")
    shutil.copy2(host / "keelhost.d" / "020-frontsensor.xml.template", host / "keelhost.d" / "020-frontsensor.xml")
    shutil.copy2(host / "keelhost.d" / "030-kbase.xml.template", host / "keelhost.d" / "030-kbase.xml")
    try:
        result = subprocess.run([str(host / "KeelHost.exe"), "module", "check"], cwd=host,
                                capture_output=True, encoding="utf-8", errors="replace", timeout=120)
    except subprocess.TimeoutExpired as exc:
        raise SystemExit(
            f"KeelHost.exe module check timed out after {exc.timeout}s:\n"
            f"{format_subprocess_output(exc.stdout, exc.stderr)}"
        ) from exc
    print(result.stdout.strip())
    expected = ((MODULE_NAME, INSTANCE_NAME), (KB_MODULE_NAME, KB_INSTANCE_NAME))
    if (result.returncode != 0
            or not all(re.search(rf"^ok\s+{module} ", result.stdout, re.M) for module, _ in expected)
            or not all(re.search(rf"^ok\s+instance {instance} \({module}\)", result.stdout, re.M)
                       for module, instance in expected)):
        raise SystemExit(
            f"KeelHost.exe module check failed (exit {result.returncode}):\n"
            f"{format_subprocess_output(result.stdout, result.stderr)}"
        )
    if protected:
        try:
            info = subprocess.run([str(host / "KeelHost.exe"), "module", "info", KB_MODULE_NAME], cwd=host,
                                  capture_output=True, encoding="utf-8", errors="replace", timeout=30)
        except subprocess.TimeoutExpired as exc:
            raise SystemExit(f"KeelHost.exe module info {KB_MODULE_NAME} timed out after {exc.timeout}s") from exc
        selector = "worker_launcher: guarded/release/keelbaseguard.exe"
        if info.returncode != 0 or selector not in info.stdout.splitlines():
            raise SystemExit(
                f"KeelHost.exe module info {KB_MODULE_NAME} did not report '{selector}' (exit {info.returncode}; "
                f"KeelHost built without guarded worker_launcher support?):\n"
                f"{format_subprocess_output(info.stdout, info.stderr)}"
            )


def load_keelbase_build():
    """projects/KeelBaseSetup/build_KeelBaseSetup.py as a module: its protected KeelBase packaging
    (protect_keelbase and its checks) is used as is, so that FrontAPC's guarded payload is made and
    checked the same way as KeelBaseSetup's."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("build_KeelBaseSetup", KEELBASE_BUILD)
    module = importlib.util.module_from_spec(spec)
    # No __pycache__ in the source tree: the manifest records whether the tree was clean.
    dont_write = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = dont_write
    return module


# A P-256 public key in hex (the release publisher's, which pack-online.cjs derives from the root key
# and MSBuild gets on its command line): not printed either.
PUBLIC_KEY_HEX = re.compile(r"04[0-9a-fA-F]{128}")


def secret_redactor(*secret_paths):
    """A function that blanks out the given paths (as written, resolved, with either slash, escaped,
    any case) and P-256 public keys in a text."""
    variants = set()
    for secret in secret_paths:
        if not secret:
            continue
        for form in (str(secret), str(Path(secret).resolve(strict=False))):
            back = form.replace("/", "\\")
            # As written, with either slash, and escaped (repr(), JSON: doubled backslashes).
            variants.update({form, form.replace("\\", "/"), back, back.replace("\\", "\\\\")})
    patterns = [re.compile(re.escape(v), re.I) for v in sorted(variants, key=len, reverse=True) if v]
    def redact(text):
        text = "" if text is None else str(text)
        for pattern in patterns:
            text = pattern.sub("<KeelBase root key>", text)
        return PUBLIC_KEY_HEX.sub("<public key>", text)
    return redact


@contextmanager
def redacted_child_output(redact):
    """Runs the block with file descriptors 1 and 2 (this process's and every child's stdout and
    stderr) going to a temporary file, then prints what was written through redact. The KeelBase
    packing steps run MSBuild and pack-online.cjs with the root key's path and a public key on their
    command lines; their output goes through here, so a tool that echoes one does not put it in the
    build log."""
    sys.stdout.flush()
    sys.stderr.flush()
    saved = [os.dup(1), os.dup(2)]
    with tempfile.TemporaryFile() as capture:
        os.dup2(capture.fileno(), 1)
        os.dup2(capture.fileno(), 2)
        try:
            yield
        finally:
            sys.stdout.flush()
            sys.stderr.flush()
            os.dup2(saved[0], 1)
            os.dup2(saved[1], 2)
            for fd in saved:
                os.close(fd)
            capture.seek(0)
            text = capture.read().decode("utf-8", errors="replace")
            if text:
                sys.stdout.write(redact(text))
                sys.stdout.flush()


def describe_failed_step(command):
    """A failed packing command by its step, without its arguments (they name the root key)."""
    parts = [str(part) for part in (command if isinstance(command, (list, tuple)) else [command])]
    tool = Path(parts[0]).name if parts else "?"
    if tool.lower().startswith("msbuild"):
        target = next((p.split("=", 1)[1] for p in parts if p.startswith("/p:GuardTarget=")), "?")
        return f"MSBuild of KeelBaseGuard ({target})"
    step = next((p for p in parts if p in ("pack-release-worker", "--print-release-public")), "packing")
    return f"KeelBase Guard {step}"


# Link options for the Guard tools built here: their debug record names only the PDB file, not the
# build directory (link.exe reads extra options from the LINK environment variable).
GUARD_LINK_OPTIONS = "/PDBALTPATH:%_PDB%"


def protect_keelbase(kb, args, msbuild_exe, work_dir):
    """The guarded KeelBase payload: {member: file} for Host/modules/KeelBase/ and the CRT DLL names
    bundled into it. build_KeelBaseSetup.protect_keelbase() takes its own argument names. The root
    key's path is kept out of the log: the steps' output goes through redacted_child_output, and a
    failure is reported by its step and exit code only."""
    from types import SimpleNamespace
    kb_args = SimpleNamespace(
        workspace=args.workspace, host_dir=args.host_dir, module_dir=args.keelbase_module_dir,
        guard_root_der=args.guard_root_der, guard_host_lib_dir=args.guard_host_lib_dir,
        guard_lock_build=args.guard_lock_build, guard_vcpkg_root=args.guard_vcpkg_root,
        vc_redist=args.vc_redist, platform_toolset=args.platform_toolset,
    )
    redact = secret_redactor(args.guard_root_der, getattr(args, "guard_root_der_given", None))
    link = os.environ.get("LINK")
    os.environ["LINK"] = f"{link} {GUARD_LINK_OPTIONS}" if link else GUARD_LINK_OPTIONS
    failure = None
    try:
        with redacted_child_output(redact):
            try:
                files, crt_dlls = kb.protect_keelbase(kb_args, msbuild_exe, Path(work_dir))
            except subprocess.CalledProcessError as exc:
                failure = f"{describe_failed_step(exc.cmd)} failed (exit {exc.returncode})"
            except subprocess.TimeoutExpired as exc:
                failure = f"{describe_failed_step(exc.cmd)} timed out after {exc.timeout}s"
            except SystemExit as exc:
                failure = redact(exc.code)
            except Exception as exc:  # an OSError names files, the key among them
                failure = redact(f"{type(exc).__name__}: {exc}")
    finally:
        if link is None:
            os.environ.pop("LINK", None)
        else:
            os.environ["LINK"] = link
    if failure is not None:
        raise SystemExit(f"Protected KeelBase packaging: {failure}") from None
    unexpected = [m for m in files if not m.startswith(f"Host/modules/{KB_MODULE_NAME}/")]
    if unexpected:
        raise SystemExit(f"protected KeelBase payload outside Host/modules/{KB_MODULE_NAME}/: {unexpected}")
    # Built here: their debug records name no directory of this machine.
    check_own_pdb_paths([files[GUARD_PREFIX + "keelbaseguard.exe"], files[f"Host/modules/{KB_MODULE_NAME}/kh_keelbase.dll"]])
    return files, crt_dlls


def check_secret_input_location(secret, places):
    """The KeelBase root key must not lie in a directory this build reads files from, writes or
    cleans (it could be packed, or deleted with the stage), nor in the repository or the workspace;
    and none of these directories may lie under the key's path (a mistyped --output-dir, say).
    places: {description: directory}. Raises SystemExit naming neither the key nor the directory."""
    try:
        secret = os.path.normcase(str(Path(secret).resolve()))
    except (OSError, ValueError):
        raise SystemExit(ROOT_KEY_UNREADABLE) from None
    for what, directory in places.items():
        if directory is None:
            continue
        directory = os.path.normcase(str(Path(directory).resolve(strict=False)))
        try:
            common = os.path.commonpath([secret, directory])
        except ValueError:  # another drive
            continue
        # Either way round: the key inside the directory (packed, or deleted with it), or the
        # directory under the key's path (creating it fails with an error naming the key's path).
        if common == directory:
            raise SystemExit(f"The KeelBase root key lies inside {what}: keep it outside the "
                             "repository, the workspace and every build input and output directory")
        if common == secret:
            raise SystemExit(f"{what} lies under the KeelBase root key's path: choose a directory "
                             "that has nothing to do with the key")


ROOT_KEY_UNREADABLE = "the KeelBase root key (--guard-root-der or KEELBASE_BUILD_ROOT_DER) cannot be read"


class SecretIdentity:
    """What tells a file apart as the KeelBase root key: its file id and its bytes. Reading the key
    fails with a fixed message (SystemExit, the OSError and so the path not chained)."""

    def __init__(self, secret):
        try:
            info = os.stat(secret)
            self.content = Path(secret).read_bytes()
        except (OSError, ValueError):
            raise SystemExit(ROOT_KEY_UNREADABLE) from None
        self.file_id = (info.st_dev, info.st_ino)

    def matches(self, path):
        """Whether path is the key: the same file (a hard link, say) or the same bytes."""
        info = os.stat(path)
        return (info.st_dev, info.st_ino) == self.file_id or (
            info.st_size == len(self.content) and Path(path).read_bytes() == self.content)


def check_secret_file_inputs(secret, inputs):
    """Files given one by one (--modeler-exe, --qwt-dll, ...; inputs: {option: path}) are checked
    before anything is copied: none may be the root key (SecretIdentity) or look like a key,
    certificate or license. Raises SystemExit without naming the key's path."""
    identity = SecretIdentity(secret) if secret is not None else None
    for option, path in inputs.items():
        if path is None:
            continue
        # The option only: the path may be the key's.
        if identity is not None and identity.matches(path):
            raise SystemExit(f"{option} names the KeelBase root key")
        if Path(path).suffix.lower() in SENSITIVE_SUFFIXES:
            raise SystemExit(f"{option} names a file with a key, certificate or license suffix "
                             f"({Path(path).suffix.lower()}); it is not a build input")


def check_no_secret_inputs(components, secret=None):
    """No packed file is a key, certificate or license (by suffix), and none is the root key itself
    (same file, whatever its name or path: a hard link, a copy under another name is caught by
    content). Raises SystemExit without naming the key's path."""
    identity = SecretIdentity(secret) if secret is not None else None
    for component in components:
        for member, source in component.files.items():
            if PureWindowsPath(member).suffix.lower() in SENSITIVE_SUFFIXES or Path(source).suffix.lower() in SENSITIVE_SUFFIXES:
                raise SystemExit(f"{component.archive}: {member} looks like a key, certificate or license; not packed")
            if identity is not None and identity.matches(source):
                raise SystemExit(f"{component.archive}: {member} is the KeelBase root key; not packed")


def check_guard_gate(stage_root=STAGE_ROOT):
    """The packaged guarded worker refuses to start without a license: with an empty license
    directory keelbaseguard.exe exits 3 before it creates the worker (as KeelBaseSetup checks)."""
    launcher = Path(stage_root) / Path(SERVER_ARCHIVE_NAME).stem / PureWindowsPath(GUARD_PREFIX) / "keelbaseguard.exe"
    with tempfile.TemporaryDirectory(prefix="frontapc-unlicensed-") as empty:
        try:
            result = subprocess.run([str(launcher), "check", empty], capture_output=True,
                                    encoding="utf-8", errors="replace", timeout=45)
        except subprocess.TimeoutExpired as exc:
            raise SystemExit(f"Protected KeelBase gate check timed out after {exc.timeout}s") from exc
    if (result.returncode != 3 or "Worker created: 0" not in result.stderr
            or "cannot read kbase.dongle" not in result.stderr):
        raise SystemExit(
            f"Protected KeelBase gate check failed (exit {result.returncode}, expected 3 with "
            f"'Worker created: 0' and 'cannot read kbase.dongle'):\n"
            f"{format_subprocess_output(result.stdout, result.stderr)}"
        )
    print("Protected KeelBase launch denied before worker creation without a license")


def pack(components, seven_zip, stage_root=STAGE_ROOT):
    stage_root = Path(stage_root)
    RES_DIR.mkdir(parents=True, exist_ok=True)
    archive_hashes = {}
    for component in components:
        root = stage_root / Path(component.archive).stem
        target = RES_DIR / component.archive
        temporary = target.with_suffix(".7z.tmp")
        if temporary.exists():
            temporary.unlink()
        members = sorted({PureWindowsPath(m).parts[0] for m in component.files})
        subprocess.run([str(seven_zip), "a", *SEVEN_ZIP_ARGS, str(temporary), *members],
                       cwd=root, check=True, stdout=subprocess.DEVNULL)
        listing = subprocess.run([str(seven_zip), "l", "-slt", "-sccUTF-8", str(temporary)],
                                 capture_output=True, encoding="utf-8", errors="replace",
                                 check=True).stdout
        entries = re.findall(r"^Path = (.+)$\n(?:.+\n)*?^Attributes = (\S*)", listing, re.M)
        files = {path.replace("\\", "/").lower() for path, attributes in entries
                 if path != str(temporary) and not attributes.startswith("D")}
        expected = {m.lower() for m in component.files}
        if files != expected:
            temporary.unlink()
            raise SystemExit(f"{component.archive}: members {sorted(files)} differ from {sorted(expected)}")
        os.replace(temporary, target)
        archive_hashes[component.archive] = hashlib.sha256(target.read_bytes()).hexdigest()
        print(f"Packed {target.name}: {len(files)} files, {target.stat().st_size // 1024} KiB")
    return archive_hashes


def verify_embedded_archive(installer_path, archive, res_id, expected_sha256, res_type=SERVER_RESOURCE_TYPE):
    """The INSTALLSOFT archive embedded in Install.exe is the verified 7z of this build."""
    embedded = read_pe_resource(installer_path, res_type, res_id)
    actual_sha256 = hashlib.sha256(embedded).hexdigest()
    if actual_sha256 != expected_sha256:
        raise SystemExit(
            f"{installer_path} embedded {res_type}/{res_id} ({archive}) digest "
            f"{actual_sha256} does not match this build's verified archive {expected_sha256}"
        )
    print(f"Verified embedded {archive} in {Path(installer_path).name} (sha256={actual_sha256[:16]}...)")


def verify_embedded_archives(installer_path, archive_ids, archive_hashes):
    """Every component archive (archive name -> resource ID), not only the server's."""
    for archive, res_id in sorted(archive_ids.items(), key=lambda item: item[1]):
        verify_embedded_archive(installer_path, archive, res_id, archive_hashes[archive])


def verify_embedded_server_archive(installer_path, expected_sha256,
                                   res_type=SERVER_RESOURCE_TYPE, res_id=SERVER_RESOURCE_ID):
    verify_embedded_archive(installer_path, SERVER_ARCHIVE_NAME, res_id, expected_sha256, res_type)


# The CodeView record a linker writes: "RSDS", a 16-byte GUID, a 4-byte age, then the PDB path.
CODEVIEW_RECORD = re.compile(rb"RSDS.{20}([^\x00]{1,512})\x00", re.S)


def pdb_paths(pe_path):
    """The PDB paths recorded in a PE file's debug data."""
    return [m.group(1).decode("utf-8", "replace") for m in CODEVIEW_RECORD.finditer(Path(pe_path).read_bytes())
            if m.group(1).lower().endswith(b".pdb")]


def is_build_machine_path(path):
    return re.match(r"^([A-Za-z]:)?[\\/]", path) is not None


def check_own_pdb_paths(pe_paths):
    """This project's own executables (Install.exe, UnInstall.exe) name only their PDB file, never
    a directory of the build machine (/PDBALTPATH:%_PDB% in the Release link options)."""
    for pe_path in pe_paths:
        leaked = [path for path in pdb_paths(pe_path) if is_build_machine_path(path)]
        if leaked:
            raise SystemExit(f"{pe_path} records the build machine's PDB path {leaked[0]}: link with /PDBALTPATH:%_PDB%")
        print(f"Debug record of {Path(pe_path).name}: {', '.join(pdb_paths(pe_path)) or 'none'}")


def staged_pdb_paths(stage_root=STAGE_ROOT):
    """Staged binaries from other builds (KeelHost, FrontSensor, KeelDeck, Qt) whose debug record
    names a directory: listed in the build manifest, since this setup cannot relink them."""
    found = {}
    for path in sorted(Path(stage_root).rglob("*")):
        if path.suffix.lower() in (".exe", ".dll", ".pyd") and path.is_file():
            leaked = [p for p in pdb_paths(path) if is_build_machine_path(p)]
            if leaked:
                found[path.relative_to(stage_root).as_posix()] = leaked[0]
    return found


def write_build_manifest(target, version, args, archive_hashes, installer_path, foreign_pdb_paths, protected):
    """FrontAPCSetup_<version>.manifest.json next to the installer: the inputs this build used (path,
    file version, SHA-256), the archives' and the installer's digests, and the binaries whose debug
    record names a build directory. It records what the build machine provided; it is not shipped."""
    def describe(path):
        path = Path(path)
        try:
            version = file_version(path)  # KeelHost.exe, for one, carries no version resource
        except (ValueError, OSError):
            version = None
        return {"path": str(path), "version": version, "sha256": hashlib.sha256(path.read_bytes()).hexdigest()}
    inputs = {
        "KeelHost.exe": args.host_dir / "KeelHost.exe",
        "zce.dll": args.host_dir / "zce.dll",
        "kh_frontsensor.dll": args.module_dir / "kh_frontsensor.dll",
        "frontsensor_scripthost.exe": args.module_dir / "frontsensor_scripthost.exe",
        "frontsensorctrl.exe": args.fs_bin / "frontsensorctrl.exe",
        "frontsensor_paracmp.exe": args.fs_bin / "frontsensor_paracmp.exe",
        "python313.dll": args.python_dir / "python313.dll",
        "KeelDeck.exe": args.deck_dir / "KeelDeck.exe",
        "keeldeck_core.dll": args.deck_dir / "keeldeck_core.dll",
        "SoftSensorPlugin.dll": args.deck_dir / "plugins" / "SoftSensorPlugin.dll",
        "KeelBasePlugin.dll": args.deck_dir / "plugins" / "KeelBasePlugin.dll",
        "kbase_client.dll (Deck)": args.deck_dir / "kbase_client.dll",
        "kh_keelbase.dll (plain engine)": args.keelbase_module_dir / "kh_keelbase.dll",
        "module.xml (KeelBase)": args.keelbase_module_dir / "module.xml",
        "kbase_client.dll (Host)": args.keelbase_module_dir / "kbase_client.dll",
        "FrontSensor.exe": args.modeler_exe,
        "Qt6Core.dll (modeler)": args.qt_dir / "bin" / "Qt6Core.dll",
        "vc_redist.x64.exe": args.vc_redist,
    }
    if protected:
        lock_build = args.guard_lock_build or (args.workspace / "libsrc" / "liblock" / "build")
        inputs["guardpack_commands.lib (liblock)"] = lock_build / "guardpack_commands.lib"
        inputs["klock.lib (liblock)"] = lock_build / "klock.lib"
    # The whole repository, not only this project: Install.exe and UnInstall.exe compile libsrc\ too.
    # A release is built from a clean tree, so that setup_commit alone says what went into it.
    commit = subprocess.run(["git", "-C", str(SETUP_ROOT), "rev-parse", "HEAD"], capture_output=True, text=True)
    dirty = subprocess.run(["git", "-C", str(SETUP_ROOT), "status", "--porcelain"], capture_output=True, text=True)
    modified = [line[3:] for line in dirty.stdout.splitlines() if line.strip()]
    manifest = {
        "version": version,
        "setup_commit": commit.stdout.strip() or None,
        "setup_tree_modified": bool(modified) or dirty.returncode != 0,
        "setup_tree_changes": modified,
        # "protected": the KeelBase engine is the guarded one (a release); "development": plain.
        "keelbase_engine": "protected" if protected else "development",
        "inputs": {name: describe(path) for name, path in inputs.items()},
        "archives": archive_hashes,
        "installer": {"name": Path(target).name, "sha256": hashlib.sha256(Path(installer_path).read_bytes()).hexdigest()},
        "binaries_with_build_paths": foreign_pdb_paths,
        # The TCP ports the shipped seeds give FrontAPC (checked against PORT_PLAN before staging).
        "ports": port_plan(args.host_config),
    }
    if protected:
        # What the Guard tools were built from (the root key itself is never recorded).
        def source_state(directory):
            head = subprocess.run(["git", "-C", str(directory), "rev-parse", "HEAD"], capture_output=True, text=True)
            status = subprocess.run(["git", "-C", str(directory), "status", "--porcelain"], capture_output=True, text=True)
            return {"path": str(directory), "commit": head.stdout.strip() or None,
                    "modified": bool(status.stdout.strip()) or status.returncode != 0}
        node = shutil.which("node")
        node_version = subprocess.run([node, "--version"], capture_output=True, text=True).stdout.strip() if node else None
        manifest["guard_sources"] = {
            "KeelBase (tools/keelbase_guard)": source_state(args.workspace / "modules" / "KeelBase"),
            "liblock": source_state(args.workspace / "libsrc" / "liblock"),
            "node": node_version,
            "vcpkg_root": str(args.guard_vcpkg_root) if args.guard_vcpkg_root else os.environ.get("VCPKG_ROOT"),
        }
    path = Path(target).with_suffix(".manifest.json")
    path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Build manifest {path}")
    return path


def publish_installer(installer_path, target_path, expected_version, archive_ids, archive_hashes):
    """Copy Install.exe into a unique temp file next to target_path, verify its version, its debug
    record and every embedded archive on that copy, and atomically publish it."""
    target_path = Path(target_path)
    target_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=target_path.parent, prefix=f".{target_path.stem}-", suffix=".exe.tmp")
    os.close(fd)
    tmp_path = Path(tmp_name)
    published = False
    try:
        shutil.copy2(installer_path, tmp_path)
        actual_version = file_version(tmp_path)
        if actual_version != expected_version:
            raise SystemExit(f"{tmp_path} has version {actual_version}, expected {expected_version}")
        check_own_pdb_paths([tmp_path])
        verify_embedded_archives(tmp_path, archive_ids, archive_hashes)
        os.replace(tmp_path, target_path)
        published = True
    finally:
        if not published and tmp_path.exists():
            try:
                tmp_path.unlink()
            except OSError:
                pass
    return target_path


# Error output. A build is protected (release) unless --development-no-guard is given, which is known
# before the arguments are parsed. In a protected build no message may name the root key's path:
#   * argument syntax errors (SecretSafeArgumentParser) do not repeat any argument value, so a
#     mistyped --guard-root-der <path> is not echoed back;
#   * run() turns every exception main() does not handle into its type and a reason without paths
#     (describe_exception), and passes this script's own SystemExit messages through the redactor;
#   * sys.stdout and sys.stderr go through the redactor (RedactingStream), for every print;
#   * KEELBASE_BUILD_ROOT_DER is removed from the environment once read, so no child process gets it.
# The packing steps that do get the key on their command line run under redacted_child_output.
SECRET_PATHS = []  # the key's path as given and resolved, once known (register_secret)
KEY_OPTION_PREFIX = "--guard-root"  # --guard-root-der, and the mistyped variants of it


def is_protected_run(argv):
    return "--development-no-guard" not in argv


def register_secret(*paths):
    for path in paths:
        if path and str(path) not in SECRET_PATHS:
            SECRET_PATHS.append(str(path))


def early_secret_paths(argv, environ=None):
    """The key's path before parsing: KEELBASE_BUILD_ROOT_DER, and the value of any option that
    starts like --guard-root-der (as "--option value" or "--option=value")."""
    environ = os.environ if environ is None else environ
    paths = [environ["KEELBASE_BUILD_ROOT_DER"]] if environ.get("KEELBASE_BUILD_ROOT_DER") else []
    for i, token in enumerate(argv):
        if token.startswith(KEY_OPTION_PREFIX):
            if "=" in token:
                paths.append(token.split("=", 1)[1])
            elif i + 1 < len(argv):
                paths.append(argv[i + 1])
    return [p for p in paths if p]


class SecretSafeArgumentParser(argparse.ArgumentParser):
    """An ArgumentParser whose errors in a protected run repeat no argument value: argparse would
    echo unrecognized arguments and invalid values as given, and the key's path may be one of them.
    Option names stay (an unrecognized "--option=value" shows as "--option=<value>")."""

    def __init__(self, argv, **kwargs):
        super().__init__(**kwargs)
        self._values = []
        for token in argv:
            if token.startswith("-") and "=" in token:
                self._values.append(token.split("=", 1)[1])
            elif not token.startswith("-"):
                self._values.append(token)
        self._values = sorted({v for v in self._values if v}, key=len, reverse=True)
        self._protected = is_protected_run(argv)

    def error(self, message):
        if self._protected:
            for value in self._values:
                message = message.replace(value, "<value>")
            message += " (argument values are not shown in a protected build)"
        super().error(message)


# Anything that looks like a file system path: a drive or UNC path, or a POSIX one.
PATH_LIKE = re.compile(r"(?:[A-Za-z]:[\\/]|\\\\|(?<![\w.])/)[^\s'\"<>|]*")


def scrub_paths(text):
    return PATH_LIKE.sub("<path>", text)


def describe_exception(exc):
    """An exception main() did not handle, by its type and a reason that names no path: an OSError
    by its error code and description (not its file names), a failed child process by its program's
    name and exit code (not its command line), anything else by its message with paths blanked."""
    kind = type(exc).__name__
    if isinstance(exc, subprocess.CalledProcessError):
        return f"{kind}: {program_name(exc.cmd)} exited with {exc.returncode}"
    if isinstance(exc, subprocess.TimeoutExpired):
        return f"{kind}: {program_name(exc.cmd)} timed out after {exc.timeout}s"
    if isinstance(exc, OSError):
        codes = [c for c in (getattr(exc, "winerror", None), exc.errno) if isinstance(c, int)]
        reason = exc.strerror if isinstance(exc.strerror, str) else "error"
        return f"{kind}: [{codes[0] if codes else '?'}] {scrub_paths(secret_redactor(*SECRET_PATHS)(reason))}"
    redact = secret_redactor(*SECRET_PATHS)
    return f"{kind}: {scrub_paths(redact(str(exc)))}"


def program_name(command):
    """The program a command runs, by its file name; the key's file name is not shown either."""
    parts = command if isinstance(command, (list, tuple)) else str(command).split()
    if not parts:
        return "?"
    program = secret_redactor(*SECRET_PATHS)(str(parts[0]))
    if "<KeelBase root key>" in program:
        return "<KeelBase root key>"
    name = Path(program).name
    return name if all(Path(p).name.lower() != name.lower() for p in SECRET_PATHS) else "<KeelBase root key>"


class RedactingStream:
    """sys.stdout or sys.stderr with the root key's path (SECRET_PATHS, as known when written) and
    public keys blanked out of everything written."""

    def __init__(self, stream):
        self._stream = stream
        self._known, self._redact = None, None

    def write(self, text):
        if self._known != tuple(SECRET_PATHS):
            self._known = tuple(SECRET_PATHS)
            self._redact = secret_redactor(*self._known)
        return self._stream.write(self._redact(text))

    def __getattr__(self, name):
        return getattr(self._stream, name)


def run(argv=None):
    """The entry point: main() under the rules above for a protected run."""
    argv = sys.argv[1:] if argv is None else list(argv)
    if not is_protected_run(argv):
        return main(argv)
    register_secret(*early_secret_paths(argv))
    saved = sys.stdout, sys.stderr
    sys.stdout, sys.stderr = RedactingStream(sys.stdout), RedactingStream(sys.stderr)
    try:
        return main(argv)
    except SystemExit as exc:
        if isinstance(exc.code, str):
            raise SystemExit(secret_redactor(*SECRET_PATHS)(exc.code)) from None
        raise
    except KeyboardInterrupt:
        raise SystemExit("interrupted") from None
    except BaseException as exc:
        raise SystemExit(f"error: {describe_exception(exc)}") from None
    finally:
        sys.stdout, sys.stderr = saved


def parse_args(argv=None):
    workspace = find_workspace(SETUP_ROOT)
    argv = sys.argv[1:] if argv is None else list(argv)
    parser = SecretSafeArgumentParser(argv, description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", help="release version a.b.c.d (default: the one in Install.lua)")
    parser.add_argument("--workspace", type=Path, default=workspace, help="the cxxproj workspace (default: found above this script)")
    parser.add_argument("--host-dir", type=Path, help="KeelHost Release output with zce.dll and its DLLs (default: <workspace>/hosts/KeelHost/bin/x64/Release)")
    parser.add_argument("--module-dir", type=Path, help="kh_frontsensor.dll, module.xml, frontsensor_scripthost.exe (default: <workspace>/hosts/KeelHost/bin/x64/KeelHost/modules/FrontSensor)")
    parser.add_argument("--keelbase-module-dir", type=Path, help="kh_keelbase.dll, module.xml, kbase_client.dll (default: <host-dir>/modules/KeelBase)")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--guard-root-der", type=Path,
                      help="the authorized KeelBase build root key (P-256 SEC1 DER) for the protected engine "
                           "(default: the KEELBASE_BUILD_ROOT_DER environment variable); only read, by the KeelBase packer")
    mode.add_argument("--development-no-guard", action="store_true",
                      help="pack the plain KeelBase engine: a local test build, FrontAPCSetup_<version>-dev.exe")
    parser.add_argument("--guard-host-lib-dir", type=Path, help="KeelHost Release libraries (zce.lib) for the Guard tools (default: <host-dir>)")
    parser.add_argument("--guard-lock-build", type=Path, help="liblock build with guardpack_commands.lib and klock.lib (default: <workspace>/libsrc/liblock/build)")
    parser.add_argument("--guard-vcpkg-root", type=Path, help="vcpkg root with x64-windows-static-md (default: VCPKG_ROOT)")
    parser.add_argument("--guard-verify-dir", type=Path, help="where to run the protected module check when the build tree's ACLs let other users write (see KeelBaseSetup)")
    parser.add_argument("--fs-bin", type=Path, help="frontsensorctrl.exe and frontsensor_paracmp.exe (default: <host-dir>)")
    parser.add_argument("--python-dir", type=Path, default=Path(sys.base_prefix),
                        help="Windows x64 Python 3.13 whose standard library the script host gets (default: this Python)")
    parser.add_argument("--deck-dir", type=Path,
                        help="KeelDeck deployed by package_windows.ps1 with dist/branding-frontapc.ini (default: <workspace>/apps/KeelDeck/dist/package/FrontAPC)")
    parser.add_argument("--modeler-exe", type=Path, help="the Release FrontSensor.exe of the offline modeler")
    parser.add_argument("--modeler-ts", type=Path, help="the modeler's translations/FrontSensor_zh_CN.ts (default: next to --modeler-exe's source tree, <workspace>/modules/FrontSensor/modeler/translations)")
    parser.add_argument("--qwt-dll", type=Path, help="the libQWT.dll the modeler links (default: <deck-dir>/libQWT.dll)")
    parser.add_argument("--qt-dir", type=Path, default=Path(r"C:\Qt\6.10.3\msvc2022_64"), help="the Qt the modeler was built with")
    parser.add_argument("--host-config", type=Path, default=HOST_CONFIG_SEED,
                        help="the keelhost.xml seed shipped as Host/keelhost.default.xml (default: dist/keelhost.xml)")
    parser.add_argument("--opc-dir", type=Path, help="GBDA_Install_Prereq_x64/x86.msi (default: <workspace>/apps/KeelDeck/bin/x64/Common/opc)")
    parser.add_argument("--vc-redist", type=Path, help="vc_redist.x64.exe (default: the newest MSVC toolset's in Visual Studio)")
    parser.add_argument("--output-dir", type=Path, default=OUTPUT_DIR, help="where FrontAPCSetup_<version>.exe goes")
    parser.add_argument("--platform-toolset", help="override the Visual C++ toolset when building setup")
    parser.add_argument("--stage-only", action="store_true", help="stop after staging, checking and packing the archives")
    args = parser.parse_args(argv)

    def path_error(option, path, reason):
        # A protected build names the option only: a path given, or derived from one (the defaults
        # under --workspace), may be or contain the root key's path when an option names it by
        # mistake. Once parse_args returns, every input directory exists as a directory and the key
        # lies in none of them (check_secret_input_location), so later messages cannot name it.
        if args.guard_root_der is not None:
            parser.error(f"{option} {reason} (paths are not shown in a protected build)")
        parser.error(f"{option} {path} {reason}")

    if args.workspace is None:
        parser.error("cannot find the cxxproj workspace; pass --workspace")
    ws = args.workspace
    args.host_dir = args.host_dir or ws / "hosts" / "KeelHost" / "bin" / "x64" / "Release"
    args.module_dir = args.module_dir or ws / "hosts" / "KeelHost" / "bin" / "x64" / "KeelHost" / "modules" / MODULE_NAME
    args.fs_bin = args.fs_bin or args.host_dir
    args.keelbase_module_dir = args.keelbase_module_dir or args.host_dir / "modules" / KB_MODULE_NAME
    if not args.development_no_guard and args.guard_root_der is None and os.environ.get("KEELBASE_BUILD_ROOT_DER"):
        args.guard_root_der = Path(os.environ["KEELBASE_BUILD_ROOT_DER"])
    # As given: redacted from the packing steps' output in this form too (protect_keelbase).
    args.guard_root_der_given = str(args.guard_root_der) if args.guard_root_der is not None else None
    register_secret(args.guard_root_der_given)
    if not args.development_no_guard and args.guard_root_der is None:
        parser.error("a release needs the KeelBase root key for the protected engine: pass --guard-root-der "
                     "(or set KEELBASE_BUILD_ROOT_DER); --development-no-guard builds a local test installer")
    if args.guard_root_der is not None:
        # The key's path is not printed, here or anywhere else in the build.
        try:
            args.guard_root_der = args.guard_root_der.resolve()
            is_file = args.guard_root_der.is_file()
        except (OSError, ValueError):
            is_file = False
        register_secret(args.guard_root_der)
        if not is_file:
            parser.error("the KeelBase root key (--guard-root-der or KEELBASE_BUILD_ROOT_DER) is not a file")
    # VCPKG_ROOT (or VcpkgRoot) is the default the Guard tools' build takes; resolved here, so the key's location
    # check and the manifest see the directory the build uses.
    args.guard_vcpkg_root = default_vcpkg_root(args.guard_vcpkg_root)
    for name in ("guard_host_lib_dir", "guard_lock_build", "guard_vcpkg_root", "guard_verify_dir"):
        if getattr(args, name) is not None:
            setattr(args, name, getattr(args, name).resolve())
    args.deck_dir = args.deck_dir or ws / "apps" / "KeelDeck" / "dist" / "package" / "FrontAPC"
    args.modeler_ts = args.modeler_ts or ws / "modules" / "FrontSensor" / "modeler" / "translations" / "FrontSensor_zh_CN.ts"
    args.qwt_dll = args.qwt_dll or args.deck_dir / "libQWT.dll"
    args.opc_dir = args.opc_dir or ws / "apps" / "KeelDeck" / "bin" / "x64" / "Common" / "opc"
    args.vc_redist = args.vc_redist or find_vc_redist()
    if args.modeler_exe is None:
        parser.error("--modeler-exe is required (the Release FrontSensor.exe of modules/FrontSensor/modeler)")
    if args.vc_redist is None:
        parser.error("cannot find vc_redist.x64.exe in Visual Studio; pass --vc-redist")
    for name in ("host_dir", "module_dir", "keelbase_module_dir", "fs_bin", "deck_dir", "opc_dir", "qt_dir", "python_dir"):
        if not getattr(args, name).is_dir():
            path_error(f"--{name.replace('_', '-')}", getattr(args, name), "is not a directory")
    for name in ("modeler_exe", "modeler_ts", "qwt_dll", "vc_redist", "host_config"):
        if not getattr(args, name).is_file():
            path_error(f"--{name.replace('_', '-')}", getattr(args, name), "does not exist")
    check_secret_file_inputs(args.guard_root_der, secret_file_inputs(args))
    if args.guard_root_der is not None:
        check_secret_input_location(args.guard_root_der, secret_key_excluded_dirs(args))
    return args


def default_vcpkg_root(given):
    """--guard-vcpkg-root, or the VCPKG_ROOT (VcpkgRoot) the Guard tools' build falls back to."""
    if given is not None:
        return given
    env_vcpkg = os.environ.get("VCPKG_ROOT") or os.environ.get("VcpkgRoot")
    return Path(env_vcpkg) if env_vcpkg else None


def secret_file_inputs(args):
    """The files the build takes one by one (check_secret_file_inputs)."""
    return {"--modeler-exe": args.modeler_exe, "--modeler-ts": args.modeler_ts, "--qwt-dll": args.qwt_dll,
            "--vc-redist": args.vc_redist, "--host-config": args.host_config}


def secret_key_excluded_dirs(args):
    """The directories the KeelBase root key must stay out of (check_secret_input_location)."""
    lock_build = args.guard_lock_build or (args.workspace / "libsrc" / "liblock" / "build")
    return {
        "this repository": SETUP_ROOT.parent.parent,
        "the workspace": args.workspace,
        "the stage": STAGE_ROOT,
        "the output directory": args.output_dir,
        "the Release output": OUTPUT_DIR,
        "--guard-verify-dir": args.guard_verify_dir,
        "--host-dir": args.host_dir,
        "--module-dir": args.module_dir,
        "--keelbase-module-dir": args.keelbase_module_dir,
        "--fs-bin": args.fs_bin,
        "--deck-dir": args.deck_dir,
        "--opc-dir": args.opc_dir,
        "--qt-dir": args.qt_dir,
        "--python-dir": args.python_dir,
        "the modeler's directory": Path(args.modeler_exe).parent,
        "the vc_redist directory": Path(args.vc_redist).parent,
        "the --qwt-dll directory": Path(args.qwt_dll).parent,
        "the --modeler-ts directory": Path(args.modeler_ts).parent,
        "the --host-config directory": Path(args.host_config).parent,
        "--guard-lock-build": lock_build,
        "--guard-host-lib-dir": args.guard_host_lib_dir,
        "--guard-vcpkg-root": args.guard_vcpkg_root,
    }


def main(argv=None):
    # Keep this script's lines in order with MSBuild's output.
    sys.stdout.reconfigure(line_buffering=True)
    args = parse_args(argv)
    # Read: no child process (MSBuild, 7-Zip, KeelHost) gets it; the KeelBase packer is given the
    # path on its command line, under redacted_child_output.
    os.environ.pop("KEELBASE_BUILD_ROOT_DER", None)
    msbuild_exe = find_msbuild()
    seven_zip = find_seven_zip()
    if msbuild_exe is None or seven_zip is None:
        raise SystemExit("MSBuild and 7-Zip are required (MSBuild from Visual Studio, 7z on PATH)")
    vc_redist_version = file_version(args.vc_redist)
    protected = args.guard_root_der is not None
    kb = load_keelbase_build() if protected else None

    with build_lock(BUILD_LOCK_FILE):
        version = resolve_version(args.version)
        print(f"FrontAPCSetup {version}: KeelHost {args.host_dir}, FrontSensor {args.module_dir}, "
              f"KeelBase {args.keelbase_module_dir} ({'protected' if protected else 'plain, development build'}), "
              f"KeelDeck {args.deck_dir}, modeler {args.modeler_exe}, vc_redist {vc_redist_version}")
        check_openssl(args.host_dir)

        print("\n== 1. Uninstaller")
        originals = write_versions(version, vc_redist_version)
        try:
            msbuild(msbuild_exe, r"src\UnInstall", args.platform_toolset)
            check_own_pdb_paths([OUTPUT_DIR / "UnInstall.exe"])

            print("\n== 2. Stage")
            check_module_xml(args.module_dir / "module.xml", MODULE_NAME)
            check_module_xml(args.keelbase_module_dir / "module.xml", KB_MODULE_NAME)
            guard_crt_dlls = frozenset()
            with tempfile.TemporaryDirectory(prefix="frontapc-modeler-") as work:
                guarded_files = None
                if protected:
                    guarded_files, guard_crt_dlls = protect_keelbase(kb, args, msbuild_exe, Path(work) / "guard")
                modeler_files = deploy_modeler(args.modeler_exe, args.qwt_dll, args.modeler_ts,
                                               args.qt_dir / "bin", Path(work) / "Modeler")
                components = collect_components(args, modeler_files, guarded_files)
                check_no_secret_inputs(components, args.guard_root_der)
                check_package_definitions(components)
                check_sources(components)
                check_server_modules(components)
                check_port_plan(port_plan(args.host_config))
                stage(components, STAGE_ROOT)

            print("\n== 3. Check")
            check_imports(components, STAGE_ROOT, kb, guard_crt_dlls)
            check_module_loads(STAGE_ROOT, protected, args.guard_verify_dir)
            if protected:
                check_guard_gate(STAGE_ROOT)

            deck_fingerprints = write_deck_fingerprints(STAGE_ROOT)
            print("Staged Deck files checked; Install.lua compares the installed ones (a warning only): "
                  + ", ".join(f"{name} {value}" for name, value in deck_fingerprints.items()))

            print("\n== 4. Pack")
            archive_hashes = pack(components, seven_zip, STAGE_ROOT)
            archive_ids = {c.archive: c.res_id for c in components}
            foreign_pdb_paths = staged_pdb_paths(STAGE_ROOT)
            if protected:
                # The engine is packed encrypted: its debug record, read before packing.
                engine_paths = [p for p in pdb_paths(args.keelbase_module_dir / "kh_keelbase.dll") if is_build_machine_path(p)]
                if engine_paths:
                    foreign_pdb_paths[f"{GUARD_PREFIX}modules/keelbase/kh_keelbase.dll (encrypted)"] = engine_paths[0]
            if foreign_pdb_paths:
                print(f"{len(foreign_pdb_paths)} staged binaries from other builds record a build directory "
                      "in their debug data (listed in the build manifest)")
            if args.stage_only:
                return

            print("\n== 5. Installer")
            msbuild(msbuild_exe, "Build", args.platform_toolset)
        finally:
            restore_sources(originals)

        installer = OUTPUT_DIR / "Install.exe"
        suffix = "" if protected else "-dev"
        target = args.output_dir / f"FrontAPCSetup_{version}{suffix}.exe"
        publish_installer(installer, target, version, archive_ids, archive_hashes)
        write_build_manifest(target, version, args, archive_hashes, target, foreign_pdb_paths, protected)
        print(f"\n=> {target} ({target.stat().st_size // (1024 * 1024)} MiB)")


if __name__ == "__main__":
    run()
