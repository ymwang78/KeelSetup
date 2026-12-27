#!/usr/bin/env python3
"""Build the FrontAPC Windows installer, FrontAPCSetup_<version>.exe.

FrontAPC is the FrontSensor soft-sensor product: its own KeelHost service with the FrontSensor
module (instance fs01, fixed RPC port 7845), KeelDeck with SoftSensorPlugin only (no KeelCon
sign-in), and the offline modeler FrontSensor.exe. KeelBase is installed separately by the user;
Host/kbase_client.dll is kept beside KeelHost.exe so kh_frontsensor.dll can connect to an external
KeelBase instance over kbase:// for data sources and archiving.

Run with Python 3.13 on the build machine, after these have been built (x64 Release):
  - KeelHost (hosts/KeelHost/KeelHost.sln) and the FrontSensor module, kh_frontsensor.dll and
    frontsensor_scripthost.exe (modules/FrontSensor/backend/libsoftsensor_module.vcxproj), plus
    frontsensorctrl.exe and frontsensor_paracmp.exe;
  - kbase_client.dll (from KeelHost/KeelBase build) for external kbase:// datasource/archive access;
  - the KeelDeck client with SoftSensorPlugin only and keeldeck_core.dll built without KeelCon
    sign-in (/p:KeelDeckEnableKeelConSignIn=false or -DKEELDECK_ENABLE_KEELCON_SIGNIN=OFF),
    deployed by apps/KeelDeck/tools/package_windows.ps1 with dist/branding-frontapc.ini;
  - the offline modeler FrontSensor.exe (cmake -S modules/FrontSensor/modeler).

    python build_FrontAPCSetup.py --version 1.26.12.41 --module-dir <...> --fs-bin <...> ^
        --deck-dir <...> --modeler-exe <...>

Steps:
  1. MSBuild the uninstaller (UnInstall.exe goes into the required Common.7z).
  2. Stage every component archive under bin/stage/<archive>/, with the paths it gets under the
     install path (see collect_components()); the modeler is deployed there with windeployqt.
  3. Check the staged binaries and their imports, verify module.xml, check that the server carries
     the FrontSensor module only, and use `KeelHost.exe module check` to load it and resolve fs01.
  4. Pack each component into Install/res/<archive>.7z and check the archive's members.
  5. Write the version (and the bundled vc_redist's) and staged Deck file fingerprints into
     Install.lua and the .rc files, MSBuild the installer, put the sources back, verify a unique
     temporary copy, and move it to bin/x64/Release/FrontAPCSetup_<version>.exe (or --output-dir).
     Nothing is uploaded: FrontAPC is an OEM product and does not go through the KeelCon release
     channels or download site.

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
HOST_CONFIG_SEED = SETUP_ROOT / "dist" / "keelhost.xml"
DECK_BRANDING = SETUP_ROOT / "dist" / "branding-frontapc.ini"
# The KeelDeck executable name and plugins FrontAPC ships (branding-frontapc.ini [Branding] ExeName / [Plugins] Enabled).
DECK_EXE_NAME = "FrontAPC.exe"
DECK_PLUGINS = ("SoftSensorPlugin.dll",)
MODULE_NAME = "FrontSensor"
INSTANCE_NAME = "fs01"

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
    """Checks the staged Deck/keeldeck_core.dll and Deck/branding.ini, the very copies pack() puts
    into KeelDeck.7z, and writes their fingerprints into Install.lua for CheckDeckFiles(), which
    only warns. Run after write_versions(), whose originals restore Install.lua."""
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
        raise SystemExit(
            f"Invalid version {version!r} (expected a.b.c.d with each field 0..65535)"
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
    """Stage the KeelDeck deployment prepared by tools/package_windows.ps1, renamed to FrontAPC.exe
    with SoftSensorPlugin only (no KeelBasePlugin, no Deck/kbase_client.dll, no KeelDeck.exe)."""
    required = (DECK_EXE_NAME, "keeldeck_core.dll", "libQWT.dll", "Qt6Core.dll", "qt.conf",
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
        if path.suffix.lower() == ".exe" and relative.as_posix() != DECK_EXE_NAME:
            raise SystemExit(f"{deck_dir}: unexpected executable {relative.as_posix()} in Deck "
                             f"(FrontAPC ships {DECK_EXE_NAME} only; "
                             "re-run package_windows.ps1 with dist/branding-frontapc.ini)")
        if len(relative.parts) == 2 and relative.parts[0] == "plugins" and path.name not in DECK_PLUGINS:
            raise SystemExit(f"{deck_dir}: unexpected KeelDeck plugin {path.name} (FrontAPC ships {', '.join(DECK_PLUGINS)} only)")
        if len(relative.parts) == 1 and path.name.lower() == "kbase_client.dll":
            raise SystemExit(f"{deck_dir}: unexpected kbase_client.dll in Deck (SoftSensorPlugin does not use it; "
                             "re-run package_windows.ps1 with dist/branding-frontapc.ini)")
        if relative.parts[0] == "license" and not deck_license_file_allowed(relative):
            raise SystemExit(f"{deck_dir}: {relative.as_posix()} is not a third-party notice "
                             f"({', '.join(sorted(DECK_LICENSE_SUFFIXES))}, or sources/*.zip with its .sha256)")
        if relative.parts[0] == "license" or path.suffix.lower() in (".dll", ".qm"):
            files[f"Deck/{relative.as_posix()}"] = path
    # Ours, not the one package_windows.ps1 copied: the setup owns the product's branding.
    files["Deck/branding.ini"] = DECK_BRANDING
    check_deck_keelcon_signin(deck_dir / "keeldeck_core.dll", DECK_BRANDING)
    return files


# KeelCon sign-in. FrontAPC ships SoftSensorPlugin only (no KeelBasePlugin), so KeelCon sign-in is
# compiled out of keeldeck_core.dll (/p:KeelDeckEnableKeelConSignIn=false /
# -DKEELDECK_ENABLE_KEELCON_SIGNIN=OFF). That build removes KeelConAuthService and
# KeelConSignInDialog completely (zero KeelCon UI, zero credential access, zero KeelCon network
# requests) and carries this UTF-16 literal only in the unused ABI-v12 stub so packagers can verify
# the build flag. branding-frontapc.ini also keeps [KeelCon] AccountButton=false as an extra guard.
KEELCON_SIGNIN_DISABLED_MARKER = "KeelCon sign-in is disabled in this build.".encode("utf-16-le")
BRANDING_FALSE = ("false", "0", "no", "off")  # what KeelDeck's readIniSettingBool() takes as false


def ini_keelcon_account_button(data):
    """The value QSettings (IniFormat) gives KeelCon/AccountButton in this branding.ini (bytes), or
    None when it gives none. Only a canonical form is accepted, one in which QSettings has nothing to
    unescape or join, so it reads every line as written. Every line except comments (';' in the first
    column) must be printable ASCII without leading or trailing blanks and without '%', '\\' or '"'.
    The key must be exactly one line "AccountButton=<word>" in exactly one [KeelCon] section; any
    other line that mentions AccountButton, in any case and in any section, is refused (SystemExit)."""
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
    if KEELCON_SIGNIN_DISABLED_MARKER not in data:
        raise SystemExit(
            f"{core_dll} still has KeelCon sign-in compiled in: rebuild keeldeck_core.dll with "
            "/p:KeelDeckEnableKeelConSignIn=false (or -DKEELDECK_ENABLE_KEELCON_SIGNIN=OFF)"
        )
    value = ini_keelcon_account_button(Path(branding_ini).read_bytes())
    if value is None or value.lower() not in BRANDING_FALSE:
        raise SystemExit(
            f"{Path(branding_ini).name}: [KeelCon] AccountButton must be false"
        )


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


# FrontAPC's TCP ports (README "目录与端口"), inside 7840-7849 and apart from HostVM/TaijiMPC6
# (22500/22501 and the instances' automatic range beside them), KeelBaseSetup (7820-7829) and
# KeelDeck/KeelCon (7830/7831). Install.lua's messages name the same ports.
PORT_PLAN = {
    "control": 7840,        # keelhost.xml hostvm_info vmport (zmis; KeelDeck's DefaultLinkPort)
    "events": 7841,         # keelhost.xml hostvm_info stormport
    "fs01 RPC": 7845,       # 020-frontsensor.xml vmport
}


def port_plan(host_config, fs_fragment=FRAGMENT_TEMPLATE):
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
    return {
        "control": number(info.get("vmport")) if info is not None else None,
        "events": number(info.get("stormport")) if info is not None else None,
        "fs01 RPC": subvm_port(fs_fragment, INSTANCE_NAME),
    }


def check_port_plan(plan):
    """The shipped seeds must give FrontAPC exactly PORT_PLAN: Install.lua, the README and the
    installer's messages promise those ports (fs01 on 7845, not KeelHost's automatic range)."""
    wrong = [f"{name}: {plan.get(name)} (expected {port})" for name, port in PORT_PLAN.items() if plan.get(name) != port]
    if wrong:
        raise SystemExit("The shipped configuration seeds do not give FrontAPC its ports:\n  " + "\n  ".join(wrong))


def collect_components(args, modeler_files):
    """The archives and what goes into each, with the paths they get under the install path
    (default C:\\FrontAPC): Host\\ is FrontAPC's own KeelHost with the FrontSensor module (and
    kbase_client.dll beside KeelHost.exe so FrontSensor can reach an external KeelBase over kbase://),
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
        # Dynamically loaded by kh_frontsensor.dll (zssm_dynlib.cpp: beside KeelHost.exe) so
        # FrontSensor instances can connect to an external, separately installed KeelBase over kbase://.
        "Host/kbase_client.dll": args.kbase_client,
        "Host/keelhost.default.xml": args.host_config,
        "Host/keelhost.d/020-frontsensor.xml.template": FRAGMENT_TEMPLATE,
    })
    # The module and its script host: zssm_script_proc.cpp looks for frontsensor_scripthost.exe
    # beside the module (the KeelHostModuleFiles of libsoftsensor_module.vcxproj puts it there).
    server.update({f"Host/modules/{MODULE_NAME}/{name}": module_dir / name
                   for name in ("kh_frontsensor.dll", "module.xml", "frontsensor_scripthost.exe")})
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
    """FrontAPC's KeelHost carries the FrontSensor module only (and the script host's Python)."""
    for component in components:
        for member in component.files:
            parts = PureWindowsPath(member).parts
            if len(parts) > 3 and parts[0] == "Host" and parts[1] == "modules" \
                    and parts[2] not in (MODULE_NAME, "WinPy313"):
                raise SystemExit(f"{component.archive}: {member} is not part of FrontAPC (module: {MODULE_NAME} only)")


def check_no_secret_inputs(components):
    """No packed file is a key, certificate or license (by suffix)."""
    for component in components:
        for member, source in component.files.items():
            if PureWindowsPath(member).suffix.lower() in SENSITIVE_SUFFIXES or Path(source).suffix.lower() in SENSITIVE_SUFFIXES:
                raise SystemExit(f"{component.archive}: {member} looks like a key, certificate or license; not packed")


def check_imports(components, stage_root=STAGE_ROOT):
    """Every DLL a staged binary imports must be found where Windows will look at run time: the
    binary's own directory, Host/ (the KeelHost process loads the module and starts the script host),
    Windows, or the VC++ runtime that Common.7z installs."""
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


def check_module_loads(stage_root=STAGE_ROOT):
    """Load the packaged FrontSensor module and resolve fs01 without starting the service."""
    stage_root = Path(stage_root)
    check_root = stage_root / "_check"
    if check_root.exists():
        shutil.rmtree(check_root)
    try:
        shutil.copytree(stage_root / Path(SERVER_ARCHIVE_NAME).stem, check_root)
        shutil.copytree(stage_root / "FrontAPCPython", check_root, dirs_exist_ok=True)
        host = check_root / "Host"
        shutil.copy2(host / "keelhost.default.xml", host / "keelhost.xml")
        shutil.copy2(host / "keelhost.d" / "020-frontsensor.xml.template", host / "keelhost.d" / "020-frontsensor.xml")
        try:
            result = subprocess.run([str(host / "KeelHost.exe"), "module", "check"], cwd=host,
                                    capture_output=True, encoding="utf-8", errors="replace", timeout=120)
        except subprocess.TimeoutExpired as exc:
            raise SystemExit(
                f"KeelHost.exe module check timed out after {exc.timeout}s:\n"
                f"{format_subprocess_output(exc.stdout, exc.stderr)}"
            ) from exc
        print(result.stdout.strip())
        if (result.returncode != 0
                or not re.search(rf"^ok\s+{MODULE_NAME} ", result.stdout, re.M)
                or not re.search(rf"^ok\s+instance {INSTANCE_NAME} \({MODULE_NAME}\)", result.stdout, re.M)):
            raise SystemExit(
                f"KeelHost.exe module check failed (exit {result.returncode}):\n"
                f"{format_subprocess_output(result.stdout, result.stderr)}"
            )
    finally:
        if check_root.exists():
            shutil.rmtree(check_root)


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


def write_build_manifest(target, version, args, archive_hashes, installer_path, foreign_pdb_paths):
    """FrontAPCSetup_<version>.manifest.json next to the installer: the inputs this build used (path,
    file version, SHA-256), the archives' and the installer's digests, and the binaries whose debug
    record names a build directory. It records what the build machine provided; it is not shipped."""
    def describe(path):
        path = Path(path)
        try:
            ver = file_version(path)  # KeelHost.exe, for one, carries no version resource
        except (ValueError, OSError):
            ver = None
        return {"path": str(path), "version": ver, "sha256": hashlib.sha256(path.read_bytes()).hexdigest()}
    inputs = {
        "KeelHost.exe": args.host_dir / "KeelHost.exe",
        "zce.dll": args.host_dir / "zce.dll",
        "kbase_client.dll (Host)": args.kbase_client,
        "kh_frontsensor.dll": args.module_dir / "kh_frontsensor.dll",
        "frontsensor_scripthost.exe": args.module_dir / "frontsensor_scripthost.exe",
        "frontsensorctrl.exe": args.fs_bin / "frontsensorctrl.exe",
        "frontsensor_paracmp.exe": args.fs_bin / "frontsensor_paracmp.exe",
        "python313.dll": args.python_dir / "python313.dll",
        DECK_EXE_NAME: args.deck_dir / DECK_EXE_NAME,
        "keeldeck_core.dll": args.deck_dir / "keeldeck_core.dll",
        "SoftSensorPlugin.dll": args.deck_dir / "plugins" / "SoftSensorPlugin.dll",
        "FrontSensor.exe": args.modeler_exe,
        "Qt6Core.dll (modeler)": args.qt_dir / "bin" / "Qt6Core.dll",
        "vc_redist.x64.exe": args.vc_redist,
    }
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
        "inputs": {name: describe(path) for name, path in inputs.items()},
        "archives": archive_hashes,
        "installer": {"name": Path(target).name, "sha256": hashlib.sha256(Path(installer_path).read_bytes()).hexdigest()},
        "binaries_with_build_paths": foreign_pdb_paths,
        # The TCP ports the shipped seeds give FrontAPC (checked against PORT_PLAN before staging).
        "ports": port_plan(args.host_config),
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


def parse_args(argv=None):
    workspace = find_workspace(SETUP_ROOT)
    argv = sys.argv[1:] if argv is None else list(argv)
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", help="release version a.b.c.d (default: the one in Install.lua)")
    parser.add_argument("--workspace", type=Path, default=workspace, help="the cxxproj workspace (default: found above this script)")
    parser.add_argument("--host-dir", type=Path, help="KeelHost Release output with zce.dll and its DLLs (default: <workspace>/hosts/KeelHost/bin/x64/Release)")
    parser.add_argument("--module-dir", type=Path, help="kh_frontsensor.dll, module.xml, frontsensor_scripthost.exe (default: <workspace>/hosts/KeelHost/bin/x64/KeelHost/modules/FrontSensor)")
    parser.add_argument("--kbase-client", type=Path, help="kbase_client.dll placed beside KeelHost.exe for external kbase:// datasource/archive access (default: <host-dir>/modules/KeelBase/kbase_client.dll or <host-dir>/kbase_client.dll)")
    parser.add_argument("--fs-bin", type=Path, help="frontsensorctrl.exe and frontsensor_paracmp.exe (default: <host-dir>)")
    parser.add_argument("--python-dir", type=Path, default=Path(sys.base_prefix),
                        help="Windows x64 Python 3.13 whose standard library the script host gets (default: this Python)")
    parser.add_argument("--deck-dir", type=Path,
                        help="KeelDeck deployed by package_windows.ps1 with dist/branding-frontapc.ini (default: <workspace>/apps/KeelDeck/dist/package/FrontAPC)")
    parser.add_argument("--modeler-exe", type=Path, help="the Release FrontSensor.exe of the offline modeler")
    parser.add_argument("--modeler-ts", type=Path, help="the modeler's translations/FrontSensor_zh_CN.ts (default: <workspace>/modules/FrontSensor/modeler/translations/FrontSensor_zh_CN.ts)")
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

    if args.workspace is None:
        parser.error("cannot find the cxxproj workspace; pass --workspace")
    ws = args.workspace
    args.host_dir = args.host_dir or ws / "hosts" / "KeelHost" / "bin" / "x64" / "Release"
    args.module_dir = args.module_dir or ws / "hosts" / "KeelHost" / "bin" / "x64" / "KeelHost" / "modules" / MODULE_NAME
    args.fs_bin = args.fs_bin or args.host_dir
    if args.kbase_client is None:
        candidate = args.host_dir / "modules" / "KeelBase" / "kbase_client.dll"
        args.kbase_client = candidate if candidate.is_file() else args.host_dir / "kbase_client.dll"
    args.deck_dir = args.deck_dir or ws / "apps" / "KeelDeck" / "dist" / "package" / "FrontAPC"
    args.modeler_ts = args.modeler_ts or ws / "modules" / "FrontSensor" / "modeler" / "translations" / "FrontSensor_zh_CN.ts"
    args.qwt_dll = args.qwt_dll or args.deck_dir / "libQWT.dll"
    args.opc_dir = args.opc_dir or ws / "apps" / "KeelDeck" / "bin" / "x64" / "Common" / "opc"
    args.vc_redist = args.vc_redist or find_vc_redist()
    if args.modeler_exe is None:
        parser.error("--modeler-exe is required (the Release FrontSensor.exe of modules/FrontSensor/modeler)")
    if args.vc_redist is None:
        parser.error("cannot find vc_redist.x64.exe in Visual Studio; pass --vc-redist")
    for name in ("host_dir", "module_dir", "fs_bin", "deck_dir", "opc_dir", "qt_dir", "python_dir"):
        if not getattr(args, name).is_dir():
            parser.error(f"--{name.replace('_', '-')} {getattr(args, name)} is not a directory")
    for name in ("kbase_client", "modeler_exe", "modeler_ts", "qwt_dll", "vc_redist", "host_config"):
        if not getattr(args, name).is_file():
            parser.error(f"--{name.replace('_', '-')} {getattr(args, name)} does not exist")
    return args


def main(argv=None):
    # Keep this script's lines in order with MSBuild's output.
    sys.stdout.reconfigure(line_buffering=True)
    args = parse_args(argv)
    msbuild_exe = find_msbuild()
    seven_zip = find_seven_zip()
    if msbuild_exe is None or seven_zip is None:
        raise SystemExit("MSBuild and 7-Zip are required (MSBuild from Visual Studio, 7z on PATH)")
    vc_redist_version = file_version(args.vc_redist)

    with build_lock(BUILD_LOCK_FILE):
        version = resolve_version(args.version)
        print(f"FrontAPCSetup {version}: KeelHost {args.host_dir}, FrontSensor {args.module_dir}, "
              f"kbase_client {args.kbase_client}, KeelDeck {args.deck_dir}, modeler {args.modeler_exe}, "
              f"vc_redist {vc_redist_version}")
        check_openssl(args.host_dir)

        print("\n== 1. Uninstaller")
        originals = write_versions(version, vc_redist_version)
        try:
            msbuild(msbuild_exe, r"src\UnInstall", args.platform_toolset)
            check_own_pdb_paths([OUTPUT_DIR / "UnInstall.exe"])

            print("\n== 2. Stage")
            check_module_xml(args.module_dir / "module.xml", MODULE_NAME)
            with tempfile.TemporaryDirectory(prefix="frontapc-modeler-") as work:
                modeler_files = deploy_modeler(args.modeler_exe, args.qwt_dll, args.modeler_ts,
                                               args.qt_dir / "bin", Path(work) / "Modeler")
                components = collect_components(args, modeler_files)
                check_no_secret_inputs(components)
                check_package_definitions(components)
                check_sources(components)
                check_server_modules(components)
                check_port_plan(port_plan(args.host_config))
                stage(components, STAGE_ROOT)

            print("\n== 3. Check")
            check_imports(components, STAGE_ROOT)
            check_module_loads(STAGE_ROOT)

            deck_fingerprints = write_deck_fingerprints(STAGE_ROOT)
            print("Staged Deck files checked; Install.lua compares the installed ones (a warning only): "
                  + ", ".join(f"{name} {value}" for name, value in deck_fingerprints.items()))

            print("\n== 4. Pack")
            archive_hashes = pack(components, seven_zip, STAGE_ROOT)
            archive_ids = {c.archive: c.res_id for c in components}
            foreign_pdb_paths = staged_pdb_paths(STAGE_ROOT)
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
        target = args.output_dir / f"FrontAPCSetup_{version}.exe"
        publish_installer(installer, target, version, archive_ids, archive_hashes)
        write_build_manifest(target, version, args, archive_hashes, target, foreign_pdb_paths)
        print(f"\n=> {target} ({target.stat().st_size // (1024 * 1024)} MiB)")


if __name__ == "__main__":
    main()
