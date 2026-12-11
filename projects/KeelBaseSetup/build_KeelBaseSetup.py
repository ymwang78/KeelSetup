#!/usr/bin/env python3
"""Build the KeelBase Windows installer, KeelBaseSetup_<version>.exe.

Run with Python 3.13 on the build machine, after KeelHost and its KeelBase, KeelSim and KeelTrace
modules (KeelHost.sln, Release) and the KeelBase tools (kbase.sln, Release) have been built:

    python build_KeelBaseSetup.py --version 3.26.11.12 --guard-root-der <local-root.der>

Steps:
  1. MSBuild the uninstaller (UnInstall.exe goes into the required Common.7z).
  2. Stage every component archive under bin/stage/<protected|dev>/<archive>/, with the paths it gets
     under the install path, from the KeelHost and KeelBase build outputs (see collect_components()).
  3. Check the staged binaries and their imports, verify each module.xml, and use
     `KeelHost.exe module check` to load all packaged modules and resolve the KeelBase instance.
  4. Pack each component into Install/res/<archive>.7z and check the archive's members.
  5. Write the version (and the bundled vc_redist's) into Install.lua and the .rc files, MSBuild the
     installer, put the sources back, verify a unique temporary copy, and publish KeelBaseSetup_<version>.exe.

The archives, the staging directory and the installer are build outputs (ignored by git).
"""

import argparse
from contextlib import contextmanager
import hashlib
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
BUILD_LOCK_FILE = SETUP_ROOT / "bin" / ".build_KeelBaseSetup.lock"
OUTPUT_DIR = SETUP_ROOT / "bin" / "x64" / "Release"
SERVER_ARCHIVE_NAME = "KeelBaseServer.7z"
SERVER_RESOURCE_ID = 160
SERVER_RESOURCE_TYPE = "INSTALLSOFT"
SLN_FILE = SETUP_ROOT / "KeelBaseSetup.sln"
INSTALL_LUA = INSTALL_DIR / "Install.lua"
INSTALL_RC = INSTALL_DIR / "Install.rc"
UNINSTALL_RC = UNINSTALL_DIR / "UnInstall.rc"
RESOURCE_H = INSTALL_DIR / "resource.h"
FRAGMENT_TEMPLATE = SETUP_ROOT / "dist" / "020-kbase.xml.template"
KBASE_PORTS_TEMPLATE = SETUP_ROOT / "dist" / "kbase_server.json.template"
HOST_CONFIG_SEED = SETUP_ROOT / "dist" / "keelhost.xml"
DECK_BRANDING = SETUP_ROOT / "dist" / "branding-keelbase.ini"
DECK_PLUGINS = (
    "KeelBasePlugin.dll",
    "KeelSimPlugin.dll",
    "KeelTracePlugin.dll",
    "KeelTrendPlugin.dll",
)

GUARD_PREFIX = "Host/modules/KeelBase/guarded/release/"
GUARD_LAUNCHER = "keelbaseguard.exe"
GUARD_ENGINE = "modules/keelbase/kh_keelbase.dll"
GUARD_CRT_DEPENDENCIES = (
    "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll",
)
GUARD_DEPENDENCIES = (
    "zce.dll", "libidh.dll", "libpq.dll", "libssl-3-x64.dll",
    "libcrypto-3-x64.dll", "libintl-9.dll", "libiconv-2.dll", "libwinpthread-1.dll",
    *GUARD_CRT_DEPENDENCIES,
)

SEVEN_ZIP_ARGS = ["-t7z", "-mx=5", "-m0=LZMA2", "-md=16m", "-mfb=32", "-ms=64m", "-mmt=on"]

# KeelHost and what zce.dll needs (libpq and its OpenSSL / gettext / iconv / winpthread). The
# import check below fails the build when this list misses a DLL. Legacy HostVM binaries/configs
# are strictly forbidden in KeelBaseServer.7z (KeelHost refuses to start with hostvm.xml/hostvm.d).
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
FORBIDDEN_LEGACY_SEGMENT_RE = re.compile(r"(?:py)?hostvm|hostctrl", re.I)
FORBIDDEN_LEGACY_EXACT_SEGMENTS = frozenset({
    "install_python_env.bat",
})

# DLLs the VC++ runtime component (vc_redist.x64.exe) installs into System32.
VC_RUNTIME_DLLS = re.compile(r"^(msvcp140(_\d+|_atomic_wait|_codecvt_ids)?|vcruntime140(_1|_threads)?|concrt140|vccorlib140|vcomp140)\.dll$", re.I)

# Conservative explicit allowlist of standard Windows 10+ system DLLs and baseline UCRT / Win32
# API-set contracts guaranteed on supported Windows targets, used for strict protected-worker
# import verification (never trusts build-machine System32, ext-ms-*, or wildcard API-set patterns).
GUARD_WINDOWS_SYSTEM_DLLS = frozenset({
    "advapi32.dll", "bcrypt.dll", "bcryptprimitives.dll", "cfgmgr32.dll",
    "combase.dll", "crypt32.dll", "dbghelp.dll", "gdi32.dll", "hid.dll",
    "iphlpapi.dll", "kernel32.dll", "kernelbase.dll", "msvcrt.dll", "ncrypt.dll",
    "netapi32.dll", "ntdll.dll", "ole32.dll", "oleaut32.dll", "powrprof.dll",
    "psapi.dll", "rpcrt4.dll", "sechost.dll", "secur32.dll", "setupapi.dll",
    "shell32.dll", "shlwapi.dll", "ucrtbase.dll", "user32.dll", "userenv.dll",
    "version.dll", "winmm.dll", "wldap32.dll", "ws2_32.dll",
})
GUARD_WINDOWS_API_SET_DLLS = frozenset({
    # Standard Universal CRT (UCRT) API-set contracts (Windows 10 1507+ / Server 2016+).
    "api-ms-win-crt-conio-l1-1-0.dll",
    "api-ms-win-crt-convert-l1-1-0.dll",
    "api-ms-win-crt-environment-l1-1-0.dll",
    "api-ms-win-crt-filesystem-l1-1-0.dll",
    "api-ms-win-crt-heap-l1-1-0.dll",
    "api-ms-win-crt-locale-l1-1-0.dll",
    "api-ms-win-crt-math-l1-1-0.dll",
    "api-ms-win-crt-multibyte-l1-1-0.dll",
    "api-ms-win-crt-private-l1-1-0.dll",
    "api-ms-win-crt-process-l1-1-0.dll",
    "api-ms-win-crt-runtime-l1-1-0.dll",
    "api-ms-win-crt-stdio-l1-1-0.dll",
    "api-ms-win-crt-string-l1-1-0.dll",
    "api-ms-win-crt-time-l1-1-0.dll",
    "api-ms-win-crt-utility-l1-1-0.dll",
    # Baseline Windows 10 (1507+) / UCRT core API-set contracts.
    "api-ms-win-core-console-l1-1-0.dll",
    "api-ms-win-core-datetime-l1-1-0.dll",
    "api-ms-win-core-debug-l1-1-0.dll",
    "api-ms-win-core-errorhandling-l1-1-0.dll",
    "api-ms-win-core-file-l1-1-0.dll",
    "api-ms-win-core-file-l1-2-0.dll",
    "api-ms-win-core-file-l2-1-0.dll",
    "api-ms-win-core-handle-l1-1-0.dll",
    "api-ms-win-core-heap-l1-1-0.dll",
    "api-ms-win-core-interlocked-l1-1-0.dll",
    "api-ms-win-core-libraryloader-l1-1-0.dll",
    "api-ms-win-core-localization-l1-2-0.dll",
    "api-ms-win-core-memory-l1-1-0.dll",
    "api-ms-win-core-namedpipe-l1-1-0.dll",
    "api-ms-win-core-processenvironment-l1-1-0.dll",
    "api-ms-win-core-processthreads-l1-1-0.dll",
    "api-ms-win-core-processthreads-l1-1-1.dll",
    "api-ms-win-core-profile-l1-1-0.dll",
    "api-ms-win-core-rtlsupport-l1-1-0.dll",
    "api-ms-win-core-string-l1-1-0.dll",
    "api-ms-win-core-synch-l1-1-0.dll",
    "api-ms-win-core-synch-l1-2-0.dll",
    "api-ms-win-core-sysinfo-l1-1-0.dll",
    "api-ms-win-core-timezone-l1-1-0.dll",
    "api-ms-win-core-util-l1-1-0.dll",
})
GUARD_VCPKG_TRIPLET = "x64-windows-static-md"


def find_workspace(start):
    """The cxxproj workspace: the first parent with hosts/KeelHost and modules/KeelBase."""
    for parent in [start, *start.parents]:
        if (parent / "hosts" / "KeelHost").is_dir() and (parent / "modules" / "KeelBase").is_dir():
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


class Component:
    def __init__(self, archive, res_id, files):
        self.archive = archive        # Install/res/<archive>
        self.res_id = res_id          # INSTALLSOFT resource ID, as in resource.h and Install.lua
        self.files = files            # {path under the install path: source file}


def collect_module_files(module_dir, name, *extra_files):
    return {f"Host/modules/{name}/{file}": module_dir / file
            for file in (f"kh_{name.lower()}.dll", "module.xml", *extra_files)}


def collect_python_files(python_dir):
    # The pyhost executable loads python313.dll from beside itself. Its default Python home
    # lookup also recognizes ../WinPy313/python relative to the executable before site-wide Python.
    # Use the stock standard library and never copy the build machine's Python packages.
    module_path = "Host/modules/KeelSim"
    home_path = "Host/modules/WinPy313/python"
    files = {
        f"{module_path}/python313.dll": python_dir / "python313.dll",
        f"{module_path}/python3.dll": python_dir / "python3.dll",
        f"{home_path}/LICENSE.txt": python_dir / "LICENSE.txt",
    }
    if not (python_dir / "Lib" / "encodings" / "__init__.py").is_file() or not (python_dir / "DLLs").is_dir():
        raise SystemExit(f"{python_dir} is not a complete Windows Python 3.13 installation; pass --python-dir")
    excluded = {"__pycache__", "site-packages", "ensurepip"}
    for directory in ("Lib", "DLLs"):
        for path in sorted((python_dir / directory).rglob("*")):
            relative = path.relative_to(python_dir)
            if excluded.isdisjoint(relative.parts) and path.is_file() and path.suffix not in (".pyc", ".pyo"):
                files[f"{home_path}/{relative.as_posix()}"] = path
    return files


def collect_deck_files(deck_dir):
    """Stage the KeelDeck deployment prepared by tools/package_windows.ps1."""
    required = ("KeelDeck.exe", "keeldeck_core.dll", "libQWT.dll", "Qt6Core.dll", "qt.conf",
                "platforms/qwindows.dll", "license/README.md",
                *(f"plugins/{name}" for name in DECK_PLUGINS))
    files = {f"Deck/{member}": deck_dir / member for member in required}
    files["Deck/branding.ini"] = DECK_BRANDING
    for path in sorted(deck_dir.rglob("*")):
        if not path.is_file() or path.name.startswith("."):
            continue
        relative = path.relative_to(deck_dir)
        if len(relative.parts) == 2 and relative.parts[0] == "plugins" and path.name not in DECK_PLUGINS:
            raise SystemExit(f"{deck_dir}: unexpected KeelDeck plugin {path.name}")
        if relative.parts[0] == "license" or path.suffix.lower() in (".dll", ".qm"):
            files[f"Deck/{relative.as_posix()}"] = path
    return files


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
                    f"Another KeelBaseSetup build is already running (lock held: {lock_path}): {exc}"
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


def find_guard_crt_dir(vc_redist):
    crt_parent = Path(vc_redist).parent / "x64"
    crt_dirs = sorted(crt_parent.glob("Microsoft.VC*.CRT"))
    if not crt_dirs:
        raise SystemExit(
            f"Cannot find x64/Microsoft.VC*.CRT beside vc_redist.x64.exe: {Path(vc_redist).parent}"
        )
    return crt_dirs[-1]


def collect_crt_dll_names(crt_dir):
    return frozenset(p.name.lower() for p in Path(crt_dir).glob("*.dll") if p.is_file())


def guard_import_is_available(name, search_dirs, crt_dlls=frozenset()):
    """Strict import availability check for protected-worker binaries.

    Allows only DLLs physically carried in the guarded search directories, concrete CRT DLLs
    present in the selected VC++ redistributable's CRT directory, and the explicit conservative
    allowlists of standard Windows 10+ system DLLs and baseline UCRT/Win32 API-set contracts.
    """
    lower = name.lower()
    if any((Path(directory) / name).is_file() for directory in search_dirs):
        return True
    if lower in crt_dlls:
        return True
    if lower in GUARD_WINDOWS_SYSTEM_DLLS:
        return True
    return lower in GUARD_WINDOWS_API_SET_DLLS


def check_protected_engine_imports(engine_path, guard_root_dir, crt_dlls=frozenset()):
    """Verify the plaintext KeelBase engine's normal and delay-loaded imports against the
    actual DLL search locations available to the protected worker (guarded/release/, selected
    redist CRT DLLs, and standard Windows system DLLs)."""
    if not Path(engine_path).is_file():
        raise SystemExit(f"KeelBase engine DLL does not exist: {engine_path}")
    search = [Path(guard_root_dir)]
    problems = [
        f"{Path(engine_path).name} imports {name}, which the protected guard payload does not carry"
        for name in pe_imports(engine_path)
        if not guard_import_is_available(name, search, crt_dlls)
    ]
    if problems:
        raise SystemExit("Unresolved protected KeelBase engine imports:\n  " + "\n  ".join(problems))
    print("Protected KeelBase engine pre-pack import check passed")


def validate_guard_inputs(args):
    """Preflight all Guard MSBuild project, library, vcpkg triplet, and app-local CRT inputs."""
    tools = (args.workspace / "modules" / "KeelBase" / "tools" / "keelbase_guard").resolve()
    project = tools / "KeelBaseGuard.vcxproj"
    pack_script = tools / "pack-online.cjs"
    if not project.is_file():
        raise SystemExit(f"Guard MSBuild project does not exist: {project}")
    if not pack_script.is_file():
        raise SystemExit(f"Guard packaging script does not exist: {pack_script}")

    host_libs = (args.guard_host_lib_dir or (args.host_dir.parent / "Release")).resolve()
    if not host_libs.is_dir():
        raise SystemExit(f"KeelHost Release library directory does not exist: {host_libs}")
    zce_lib = host_libs / "zce.lib"
    if not zce_lib.is_file():
        raise SystemExit(f"Required KeelHost import library not found: {zce_lib}")

    lock_build = (args.guard_lock_build or (args.workspace / "libsrc" / "liblock" / "build")).resolve()
    if not lock_build.is_dir():
        raise SystemExit(f"liblock build directory does not exist: {lock_build}")
    for lib_name in ("guardpack_commands.lib", "klock.lib"):
        lib_path = lock_build / lib_name
        if not lib_path.is_file():
            raise SystemExit(f"Required liblock library not found: {lib_path}")

    vcpkg_root = args.guard_vcpkg_root
    if vcpkg_root is None:
        env_vcpkg = os.environ.get("VCPKG_ROOT") or os.environ.get("VcpkgRoot")
        if env_vcpkg:
            vcpkg_root = Path(env_vcpkg).resolve()
    if vcpkg_root is None:
        raise SystemExit(
            "vcpkg root is required for protected KeelBase packaging "
            "(set VCPKG_ROOT or pass --guard-vcpkg-root)"
        )
    if not vcpkg_root.is_dir():
        raise SystemExit(f"vcpkg root directory does not exist: {vcpkg_root}")
    triplet_dir = vcpkg_root / "installed" / GUARD_VCPKG_TRIPLET
    if not triplet_dir.is_dir():
        raise SystemExit(f"Required vcpkg triplet directory not found: {triplet_dir}")

    crt_dir = find_guard_crt_dir(args.vc_redist)
    for crt_name in GUARD_CRT_DEPENDENCIES:
        crt_path = crt_dir / crt_name
        if not crt_path.is_file():
            raise SystemExit(f"Required app-local VC CRT DLL not found: {crt_path}")

    return project, pack_script, host_libs, lock_build, vcpkg_root, crt_dir


def check_forbidden_host_members(members, context="KeelBaseServer.7z"):
    """Fail closed if any path segment anywhere in the archive matches legacy HostVM/hostctrl/
    pyhostvm naming (case-insensitive) or carries install_python_env.bat."""
    leaked = []
    for member in members:
        parts = PureWindowsPath(member.replace("/", "\\")).parts
        for part in parts:
            if FORBIDDEN_LEGACY_SEGMENT_RE.search(part) or part.lower() in FORBIDDEN_LEGACY_EXACT_SEGMENTS:
                leaked.append(member)
                break
    if leaked:
        raise SystemExit(f"{context}: forbidden legacy HostVM entries present: {sorted(set(leaked))}")


def verify_server_archive(archive_path, seven_zip, protected, members=None):
    """Verify KeelBaseServer.7z contains no forbidden legacy HostVM files and has the expected
    module.xml and payload structure for the mode."""
    if members is not None:
        check_forbidden_host_members(members, context=str(archive_path))
    try:
        result = subprocess.run(
            [str(seven_zip), "e", "-so", str(archive_path), "Host/modules/KeelBase/module.xml"],
            capture_output=True, encoding="utf-8", errors="replace", timeout=30,
        )
    except subprocess.TimeoutExpired as exc:
        raise SystemExit(
            f"Extracting Host/modules/KeelBase/module.xml from {archive_path} timed out "
            f"after {exc.timeout}s:\n{format_subprocess_output(exc.stdout, exc.stderr)}"
        ) from exc
    if result.returncode != 0:
        raise SystemExit(
            f"Cannot extract Host/modules/KeelBase/module.xml from {archive_path} "
            f"(exit {result.returncode}):\n{format_subprocess_output(result.stdout, result.stderr)}"
        )
    module = ElementTree.fromstring(result.stdout)
    launcher = module.find("./worker_launcher")
    expected_launcher = f"guarded/release/{GUARD_LAUNCHER}"
    if protected:
        if launcher is None or launcher.get("windows") != expected_launcher:
            raise SystemExit(
                f"{archive_path}: Host/modules/KeelBase/module.xml does not declare "
                f'<worker_launcher windows="{expected_launcher}" />'
            )
    else:
        if launcher is not None:
            raise SystemExit(
                f"{archive_path}: development archive unexpectedly declares <worker_launcher>"
            )


def verify_embedded_server_archive(installer_path, expected_sha256,
                                   res_type=SERVER_RESOURCE_TYPE, res_id=SERVER_RESOURCE_ID):
    """Verify the INSTALLSOFT server archive embedded in Install.exe matches the verified 7z."""
    embedded = read_pe_resource(installer_path, res_type, res_id)
    actual_sha256 = hashlib.sha256(embedded).hexdigest()
    if actual_sha256 != expected_sha256:
        raise SystemExit(
            f"{installer_path} embedded {res_type}/{res_id} ({SERVER_ARCHIVE_NAME}) digest "
            f"{actual_sha256} does not match this build's verified archive {expected_sha256}"
        )
    print(f"Verified embedded {SERVER_ARCHIVE_NAME} in {Path(installer_path).name} "
          f"(sha256={actual_sha256[:16]}...)")


def publish_installer(installer_path, target_path, expected_version, expected_server_sha256,
                      res_type=SERVER_RESOURCE_TYPE, res_id=SERVER_RESOURCE_ID):
    """Copy Install.exe into an exclusively created unique temp file in target_path's directory,
    verify its version and embedded server archive directly on that temp file, and atomically publish."""
    target_path = Path(target_path)
    target_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        dir=target_path.parent,
        prefix=f".{target_path.stem}-",
        suffix=".exe.tmp",
    )
    os.close(fd)
    tmp_path = Path(tmp_name)
    published = False
    try:
        shutil.copy2(installer_path, tmp_path)
        actual_version = file_version(tmp_path)
        if actual_version != expected_version:
            raise SystemExit(
                f"{tmp_path} has version {actual_version}, expected {expected_version}"
            )
        verify_embedded_server_archive(
            tmp_path, expected_server_sha256, res_type=res_type, res_id=res_id
        )
        os.replace(tmp_path, target_path)
        published = True
    finally:
        if not published and tmp_path.exists():
            try:
                tmp_path.unlink()
            except OSError:
                pass
    return target_path


def protect_keelbase(args, msbuild_exe, build_dir):
    """Build the online launcher and activation module and stage just the runtime payload."""
    project, pack_script, host_libs, lock_build, vcpkg_root, crt_dir = validate_guard_inputs(args)
    module_xml = args.module_dir / "module.xml"
    module = ElementTree.parse(module_xml).getroot()
    installed_library = module.find("./library")
    if installed_library is None or module.find("./worker_launcher") is not None:
        raise SystemExit("Expected the original KeelBase module manifest")
    version = module.get("version") or ""
    if not re.fullmatch(r"\d+(?:\.\d+){2,3}", version):
        raise SystemExit("KeelBase module manifest has an invalid version")

    node = shutil.which("node")
    if node is None:
        raise SystemExit("Node.js is required for protected KeelBase packaging")
    key_tool = [node, str(pack_script), str(args.guard_root_der)]
    try:
        pub_res = subprocess.run([*key_tool, "--print-release-public"], capture_output=True,
                                 encoding="utf-8", errors="replace", timeout=30)
    except subprocess.TimeoutExpired as exc:
        raise SystemExit(
            f"pack-online.cjs --print-release-public timed out after {exc.timeout}s:\n"
            f"{format_subprocess_output(exc.stdout, exc.stderr)}"
        ) from exc
    if pub_res.returncode != 0:
        raise SystemExit(
            f"pack-online.cjs --print-release-public failed (exit {pub_res.returncode}):\n"
            f"{format_subprocess_output(pub_res.stdout, pub_res.stderr)}"
        )
    publisher = pub_res.stdout.strip()
    if not re.fullmatch(r"04[0-9a-f]{128}", publisher):
        raise SystemExit("Invalid public key for the protected release publisher")
    tool_dir = (build_dir / "tools").resolve()
    for kind in ("Launcher", "Activation"):
        command = [
            str(msbuild_exe), str(project), "/p:Configuration=Release", "/p:Platform=x64",
            f"/p:GuardTarget={kind}", f"/p:KeelBaseGuardVersion={version}",
            f"/p:KeelHostBuild={host_libs}", f"/p:LibLockBuild={lock_build}",
            f"/p:GuardVcpkgRoot={vcpkg_root}", f"/p:OutDir={tool_dir}/",
            f"/p:IntDir={(build_dir / kind).resolve()}/", "/m", "/nologo", "/v:minimal",
        ]
        if kind == "Launcher":
            command.append(f"/p:KeelBaseGuardPublisherPublic={publisher}")
        if args.platform_toolset:
            command.append(f"/p:PlatformToolset={args.platform_toolset}")
        subprocess.run(command, check=True)

    crt_dlls = collect_crt_dll_names(crt_dir)
    host_input = build_dir / "host-input"
    (host_input / "modules/KeelBase").mkdir(parents=True)
    shutil.copy2(module_xml, host_input / "modules/KeelBase/module.xml")
    for name in ("KeelHost.exe", *GUARD_DEPENDENCIES):
        source = (crt_dir if name in GUARD_CRT_DEPENDENCIES else args.host_dir) / name
        if not source.is_file():
            raise SystemExit(f"Missing protected worker dependency: {source}")
        shutil.copy2(source, host_input / name)

    protected = build_dir / "protected"
    launcher = tool_dir / GUARD_LAUNCHER
    engine = args.module_dir / "kh_keelbase.dll"
    check_protected_engine_imports(engine, host_input, crt_dlls=crt_dlls)
    subprocess.run([
        *key_tool, str(launcher),
        "pack-release-worker", str(host_input), str(protected), str(engine),
    ], check=True)

    payload = protected / "release"
    expected = (
        GUARD_LAUNCHER, "KeelHost.exe", "keelbase.lgrun", "crl.bin", "keelhost.xml",
        "modules/keelbase/module.xml", GUARD_ENGINE, *GUARD_DEPENDENCIES,
    )
    # The manifest at the normal module directory loads the activation RPC module.
    # Using the same installed name overwrites the previous version's plain DLL.
    ElementTree.SubElement(module, "worker_launcher",
                           windows=f"guarded/release/{GUARD_LAUNCHER}")
    activation_xml = build_dir / "module.xml"
    ElementTree.ElementTree(module).write(activation_xml, encoding="utf-8")
    files = {GUARD_PREFIX + name: payload / name for name in expected}
    files["Host/modules/KeelBase/module.xml"] = activation_xml
    files["Host/modules/KeelBase/kh_keelbase.dll"] = tool_dir / "kh_keelbase_activation.dll"
    return files, crt_dlls


def check_guard_gate(stage_root=STAGE_ROOT):
    with tempfile.TemporaryDirectory(prefix="keelbase-unlicensed-") as empty:
        launcher = Path(stage_root) / "KeelBaseServer" / GUARD_PREFIX / GUARD_LAUNCHER
        try:
            result = subprocess.run([str(launcher), "check", empty], capture_output=True,
                                    encoding="utf-8", errors="replace", timeout=45)
        except subprocess.TimeoutExpired as exc:
            raise SystemExit(
                f"Protected KeelBase gate check timed out after {exc.timeout}s:\n"
                f"{format_subprocess_output(exc.stdout, exc.stderr)}"
            ) from exc
        if (result.returncode != 3 or "Worker created: 0" not in result.stderr
                or "cannot read kbase.dongle" not in result.stderr):
            raise SystemExit(
                f"Protected KeelBase gate check failed (exit {result.returncode}, expected 3 with "
                f"'Worker created: 0' and 'cannot read kbase.dongle'):\n"
                f"{format_subprocess_output(result.stdout, result.stderr)}"
            )
        print("Protected KeelBase launch denied before worker creation without a license")


def collect_components(args, guarded_files=None):
    """The archives and what goes into each, with the paths they get under the install path
    (default C:\\KeelCon\\KeelBase): Host\\ is KeelBase's own KeelHost, Tools\\ the command-line
    tools, Redist\\ the runtime installers, Uninstall\\ the uninstaller."""
    host_dir, module_dir, kbase_bin = args.host_dir, args.module_dir, args.kbase_bin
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
        # The data-plane client other modules (SoftSensor, KeelTrace) load from the KeelBase module.
        "Host/modules/KeelBase/kbase_client.dll": kbase_bin / "kbase_client.dll",
        "Host/keelhost.d/020-kbase.xml.template": FRAGMENT_TEMPLATE,
        "Host/kbase_server.json.template": KBASE_PORTS_TEMPLATE,
    })
    if guarded_files is None:
        server.update(collect_module_files(module_dir, "KeelBase"))
    else:
        server.update(guarded_files)
    check_forbidden_host_members(server.keys(), context=SERVER_ARCHIVE_NAME)
    tools = {"Tools/kbased.exe": kbase_bin / "kbased.exe"}
    kbasecli = args.kbasecli or kbase_bin / "kbasecli.exe"
    if kbasecli.is_file():
        tools["Tools/kbasecli.exe"] = kbasecli
    else:
        print(f"Note: {kbasecli} not found, KeelBaseTools.7z carries kbased.exe only "
              "(pass --kbasecli, or build kbasecli in kbase.sln, to add it)")
    # kh_keelsim.dll imports zlib1.dll (vcpkg, dynamic); the KeelSim module build puts it in
    # modules\KeelSim\ (KeelHostModuleFiles), and the import check below needs it there.
    sim = collect_module_files(args.keelsim_dir, "KeelSim", "keelsim_pyhost.exe", "zlib1.dll")
    sim.update(collect_python_files(args.python_dir))
    return [
        Component("Common.7z", 150, common),
        Component("OpcCore.7z", 151, opc),
        Component("KeelBaseServer.7z", 160, server),
        Component("KeelBaseTools.7z", 161, tools),
        Component("KeelSim.7z", 162, sim),
        Component("KeelTrace.7z", 163, collect_module_files(args.keeltrace_dir, "KeelTrace")),
        Component("KeelDeck.7z", 164, collect_deck_files(args.deck_dir)),
    ]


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


def check_imports(components, stage_root=STAGE_ROOT, guard_crt_dlls=frozenset()):
    """Every DLL a staged binary imports must be found where Windows will look at run time: the
    binary's own directory, Host/ (the KeelHost process loads the module), Windows, or the VC++
    runtime that Common.7z installs. Binaries inside Host/modules/KeelBase/guarded/release/ are
    verified strictly against the guarded payload directory, the selected redist CRT DLLs, and
    the conservative Windows system DLL allowlist without falling back to outer Host/."""
    stage_root = Path(stage_root)
    system_dir = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32"
    host_dir = stage_root / "KeelBaseServer" / "Host"
    guard_release_dir = stage_root / "KeelBaseServer" / PureWindowsPath(GUARD_PREFIX)
    deck_dir = stage_root / "KeelDeck" / "Deck"
    problems = []
    for component in components:
        root = stage_root / Path(component.archive).stem
        for member in component.files:
            path = root / PureWindowsPath(member)
            if member == GUARD_PREFIX + GUARD_ENGINE:
                # Encrypted payload: plaintext imports were verified by check_protected_engine_imports().
                continue
            if path.suffix.lower() not in (".exe", ".dll", ".pyd"):
                continue
            is_guarded_member = member.lower().startswith(GUARD_PREFIX.lower())
            if is_guarded_member:
                search = [path.parent]
                if guard_release_dir != path.parent:
                    search.append(guard_release_dir)
                for name in pe_imports(path):
                    if not guard_import_is_available(name, search, guard_crt_dlls):
                        problems.append(
                            f"{member} imports {name}, which the protected guard payload does not carry"
                        )
                continue
            search = [path.parent]
            if member.lower().startswith("host/"):
                search.append(host_dir)
            if member.startswith("Deck/"):
                search.append(deck_dir)
            if member.startswith("Host/modules/WinPy313/python/"):
                # The pyhost already imports python313.dll before loading the Python extensions.
                search.append(root / "Host" / "modules" / "KeelSim")
            for name in pe_imports(path):
                if not import_is_available(name, search, system_dir):
                    problems.append(f"{member} imports {name}, which the package does not carry")
    if problems:
        raise SystemExit("Unresolved imports:\n  " + "\n  ".join(problems))
    print("Import check passed")


def check_module_loads(protected=False, stage_root=STAGE_ROOT, verify_dir=None):
    """Load the packaged modules and resolve kbase01 without starting the service.

    The guarded KeelBase worker refuses a module directory that it, or any ancestor directory,
    lets a non-trusted principal write to. In protected mode `verify_dir` moves the check out of
    a build tree that carries such ACEs (sandbox users, for example).
    """
    stage_root = Path(stage_root)
    check_root = (Path(verify_dir) if protected and verify_dir else stage_root) / "_check"
    if check_root.exists():
        shutil.rmtree(check_root)
    shutil.copytree(stage_root / "KeelBaseServer", check_root)
    for name in ("KeelSim", "KeelTrace"):
        shutil.copytree(stage_root / name, check_root, dirs_exist_ok=True)
    host = check_root / "Host"
    shutil.copy2(host / "keelhost.default.xml", host / "keelhost.xml")
    shutil.copy2(host / "keelhost.d" / "020-kbase.xml.template", host / "keelhost.d" / "020-kbase.xml")
    try:
        try:
            result = subprocess.run([str(host / "KeelHost.exe"), "module", "check"], cwd=host,
                                    capture_output=True, encoding="utf-8", errors="replace", timeout=120)
        except subprocess.TimeoutExpired as exc:
            raise SystemExit(
                f"KeelHost.exe module check timed out after {exc.timeout}s:\n"
                f"{format_subprocess_output(exc.stdout, exc.stderr)}"
            ) from exc
        print(result.stdout.strip())
        modules = ("KeelBase", "KeelSim", "KeelTrace")
        if (result.returncode != 0
                or not all(re.search(rf"^ok\s+{name} ", result.stdout, re.M) for name in modules)
                or not re.search(r"^ok\s+instance kbase01 \(KeelBase\)", result.stdout, re.M)):
            raise SystemExit(
                f"KeelHost.exe module check failed (exit {result.returncode}):\n"
                f"{format_subprocess_output(result.stdout, result.stderr)}"
            )
        if protected:
            try:
                result = subprocess.run([str(host / "KeelHost.exe"), "module", "info", "KeelBase"],
                                        cwd=host, capture_output=True, encoding="utf-8",
                                        errors="replace", timeout=30)
            except subprocess.TimeoutExpired as exc:
                raise SystemExit(
                    f"KeelHost.exe module info KeelBase timed out after {exc.timeout}s:\n"
                    f"{format_subprocess_output(exc.stdout, exc.stderr)}"
                ) from exc
            if result.returncode != 0:
                raise SystemExit(
                    f"KeelHost.exe module info KeelBase failed (exit {result.returncode}):\n"
                    f"{format_subprocess_output(result.stdout, result.stderr)}"
                )
            selector = f"worker_launcher: guarded/release/{GUARD_LAUNCHER}"
            if selector not in result.stdout.splitlines():
                raise SystemExit(
                    f"KeelHost.exe module info KeelBase succeeded (exit 0) but did not report "
                    f"'{selector}' (KeelHost built without guarded worker_launcher support?):\n"
                    f"{format_subprocess_output(result.stdout, result.stderr)}"
                )
    finally:
        if check_root.exists():
            shutil.rmtree(check_root)


def pack(components, seven_zip, stage_root=STAGE_ROOT, protected=False):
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
        if component.archive == SERVER_ARCHIVE_NAME:
            all_entries = {path.replace("\\", "/").lower() for path, _ in entries
                           if path != str(temporary)}
            try:
                verify_server_archive(temporary, seven_zip, protected, members=all_entries)
            except BaseException:
                if temporary.exists():
                    temporary.unlink()
                raise
        os.replace(temporary, target)
        archive_hashes[component.archive] = hashlib.sha256(target.read_bytes()).hexdigest()
        print(f"Packed {target.name}: {len(files)} files, {target.stat().st_size // 1024} KiB")
    return archive_hashes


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


def parse_args(argv=None):
    workspace = find_workspace(SETUP_ROOT)
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", help="release version a.b.c.d (default: the one in Install.lua)")
    parser.add_argument("--workspace", type=Path, default=workspace, help="the cxxproj workspace (default: found above this script)")
    parser.add_argument("--host-dir", type=Path, help="KeelHost Release output (default: <workspace>/hosts/KeelHost/bin/x64/KeelHost)")
    parser.add_argument("--module-dir", type=Path, help="the KeelBase module (default: <host-dir>/modules/KeelBase)")
    parser.add_argument("--keelsim-dir", type=Path, help="the KeelSim module (default: <host-dir>/modules/KeelSim)")
    parser.add_argument("--keeltrace-dir", type=Path, help="the KeelTrace module (default: <host-dir>/modules/KeelTrace)")
    parser.add_argument("--python-dir", type=Path, default=Path(sys.base_prefix),
                        help="Windows Python 3.13 installation to bundle for KeelSim (default: running Python)")
    parser.add_argument("--kbase-bin", type=Path, help="KeelBase Release output (default: <workspace>/modules/KeelBase/bin/x64/Release)")
    parser.add_argument("--kbasecli", type=Path, help="kbasecli.exe to ship (default: <kbase-bin>/kbasecli.exe when it exists)")
    parser.add_argument("--deck-dir", type=Path,
                        help="deployed KeelDeck client (default: <workspace>/apps/KeelDeck/dist/package/KeelBase)")
    parser.add_argument("--host-config", type=Path, default=HOST_CONFIG_SEED,
                        help="KeelHost config seed, shipped as Host/keelhost.default.xml (default: dist/keelhost.xml next to this script)")
    parser.add_argument("--opc-dir", type=Path, help="GBDA_Install_Prereq_x64/x86.msi (default: <workspace>/apps/KeelDeck/bin/x64/Common/opc)")
    parser.add_argument("--vc-redist", type=Path, help="vc_redist.x64.exe (default: the newest MSVC toolset's in Visual Studio)")
    parser.add_argument("--output-dir", type=Path, default=OUTPUT_DIR, help="where KeelBaseSetup_<version>.exe goes")
    parser.add_argument("--platform-toolset", help="override the Visual C++ toolset when building setup")
    parser.add_argument("--stage-only", action="store_true", help="stop after staging, checking and packing the archives")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--guard-root-der", type=Path,
                      help="authorized local P-256 SEC1 DER input for the protected release")
    mode.add_argument("--development-no-guard", action="store_true",
                      help="build a clearly named unprotected development installer")
    parser.add_argument("--guard-host-lib-dir", type=Path,
                        help="KeelHost Release import and static library directory")
    parser.add_argument("--guard-lock-build", type=Path,
                        help="liblock build directory containing guardpack_commands.lib")
    parser.add_argument("--guard-vcpkg-root", type=Path,
                        help="vcpkg root directory with x64-windows-static-md (default: VCPKG_ROOT)")
    parser.add_argument("--guard-verify-dir", type=Path,
                        help="protected mode: directory to run KeelHost.exe module check in, outside a "
                             "build tree that grants untrusted principals write access (default: "
                             "KEELBASE_PACKAGE_VERIFY_DIR, else the stage directory)")
    args = parser.parse_args(argv)

    def resolve_opt(path):
        return path.resolve() if path is not None else None

    args.workspace = resolve_opt(args.workspace)
    args.host_dir = resolve_opt(args.host_dir)
    args.module_dir = resolve_opt(args.module_dir)
    args.keelsim_dir = resolve_opt(args.keelsim_dir)
    args.keeltrace_dir = resolve_opt(args.keeltrace_dir)
    args.python_dir = resolve_opt(args.python_dir)
    args.kbase_bin = resolve_opt(args.kbase_bin)
    args.kbasecli = resolve_opt(args.kbasecli)
    args.deck_dir = resolve_opt(args.deck_dir)
    args.host_config = resolve_opt(args.host_config)
    args.opc_dir = resolve_opt(args.opc_dir)
    args.vc_redist = resolve_opt(args.vc_redist)
    args.output_dir = resolve_opt(args.output_dir)
    args.guard_root_der = resolve_opt(args.guard_root_der)
    args.guard_host_lib_dir = resolve_opt(args.guard_host_lib_dir)
    args.guard_lock_build = resolve_opt(args.guard_lock_build)
    args.guard_vcpkg_root = resolve_opt(args.guard_vcpkg_root)
    if args.guard_verify_dir is None and os.environ.get("KEELBASE_PACKAGE_VERIFY_DIR"):
        args.guard_verify_dir = Path(os.environ["KEELBASE_PACKAGE_VERIFY_DIR"])
    args.guard_verify_dir = resolve_opt(args.guard_verify_dir)

    if args.guard_root_der is not None:
        if args.workspace is None:
            parser.error("protected packaging requires --workspace")
        if not args.guard_root_der.is_file():
            parser.error(f"the authorized --guard-root-der input does not exist: {args.guard_root_der}")
        if args.guard_host_lib_dir is not None and not args.guard_host_lib_dir.is_dir():
            parser.error(f"--guard-host-lib-dir does not exist: {args.guard_host_lib_dir}")
        if args.guard_lock_build is not None and not args.guard_lock_build.is_dir():
            parser.error(f"--guard-lock-build does not exist: {args.guard_lock_build}")
        if args.guard_verify_dir is not None and not args.guard_verify_dir.is_dir():
            parser.error(f"--guard-verify-dir does not exist: {args.guard_verify_dir}")
        if args.guard_vcpkg_root is None:
            env_vcpkg = os.environ.get("VCPKG_ROOT") or os.environ.get("VcpkgRoot")
            if env_vcpkg:
                args.guard_vcpkg_root = Path(env_vcpkg).resolve()
        if args.guard_vcpkg_root is not None and not args.guard_vcpkg_root.is_dir():
            parser.error(f"--guard-vcpkg-root does not exist: {args.guard_vcpkg_root}")

    if args.workspace is None and not all((args.host_dir, args.kbase_bin, args.opc_dir, args.deck_dir)):
        parser.error("cannot find the cxxproj workspace above this script; pass --workspace")
    ws = args.workspace
    args.host_dir = (args.host_dir or ws / "hosts" / "KeelHost" / "bin" / "x64" / "KeelHost").resolve()
    args.module_dir = (args.module_dir or args.host_dir / "modules" / "KeelBase").resolve()
    args.keelsim_dir = (args.keelsim_dir or args.host_dir / "modules" / "KeelSim").resolve()
    args.keeltrace_dir = (args.keeltrace_dir or args.host_dir / "modules" / "KeelTrace").resolve()
    args.kbase_bin = (args.kbase_bin or ws / "modules" / "KeelBase" / "bin" / "x64" / "Release").resolve()
    args.deck_dir = (args.deck_dir or ws / "apps" / "KeelDeck" / "dist" / "package" / "KeelBase").resolve()
    args.opc_dir = (args.opc_dir or ws / "apps" / "KeelDeck" / "bin" / "x64" / "Common" / "opc").resolve()
    args.vc_redist = resolve_opt(args.vc_redist or find_vc_redist())
    if args.vc_redist is None:
        parser.error("cannot find vc_redist.x64.exe in Visual Studio; pass --vc-redist")
    if not args.vc_redist.is_file():
        parser.error(f"--vc-redist does not exist: {args.vc_redist}")
    if args.version is not None and not is_valid_version(args.version):
        parser.error("--version must be a.b.c.d with each field 0..65535")
    return args


def main():
    # Keep this script's lines in order with MSBuild's output.
    sys.stdout.reconfigure(line_buffering=True)
    args = parse_args()
    msbuild_exe = find_msbuild()
    seven_zip = find_seven_zip()
    if msbuild_exe is None or seven_zip is None:
        raise SystemExit("MSBuild and 7-Zip are required (MSBuild from Visual Studio, 7z on PATH)")
    vc_redist_version = file_version(args.vc_redist)

    protected = args.guard_root_der is not None
    stage_root = STAGE_ROOT / ("protected" if protected else "dev")
    with build_lock(BUILD_LOCK_FILE):
        version = resolve_version(args.version)
        print(f"KeelBaseSetup {version}: KeelHost {args.host_dir}, KeelBase {args.kbase_bin}, "
              f"vc_redist {vc_redist_version}")

        print("\n== 1. Uninstaller")
        originals = write_versions(version, vc_redist_version)
        try:
            msbuild(msbuild_exe, r"src\UnInstall", args.platform_toolset)

            print("\n== 2. Stage")
            check_module_xml(args.module_dir / "module.xml", "KeelBase")
            check_module_xml(args.keelsim_dir / "module.xml", "KeelSim")
            check_module_xml(args.keeltrace_dir / "module.xml", "KeelTrace")
            with tempfile.TemporaryDirectory(prefix="keelbase-guard-") as work:
                if protected:
                    files, guard_crt_dlls = protect_keelbase(args, msbuild_exe, Path(work))
                else:
                    files, guard_crt_dlls = None, frozenset()
                components = collect_components(args, files)
                check_package_definitions(components)
                check_sources(components)
                stage(components, stage_root)

            print("\n== 3. Check")
            check_imports(components, stage_root, guard_crt_dlls=guard_crt_dlls)
            check_module_loads(protected, stage_root, args.guard_verify_dir)
            if protected:
                check_guard_gate(stage_root)

            print("\n== 4. Pack")
            archive_hashes = pack(components, seven_zip, stage_root, protected=protected)
            if args.stage_only:
                return

            print("\n== 5. Installer")
            msbuild(msbuild_exe, "Build", args.platform_toolset)
        finally:
            restore_sources(originals)

        installer = OUTPUT_DIR / "Install.exe"
        suffix = "-dev" if args.development_no_guard else ""
        target = args.output_dir / f"KeelBaseSetup_{version}{suffix}.exe"
        publish_installer(installer, target, version, archive_hashes[SERVER_ARCHIVE_NAME])
        print(f"\n=> {target} ({target.stat().st_size // (1024 * 1024)} MiB)")


if __name__ == "__main__":
    main()
