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
import stat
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
PE_MACHINE_AMD64 = 0x8664
PE_MAGIC_PE32_PLUS = 0x20B
PE_SCN_MEM_EXECUTE = 0x20000000
OPENSSL_DLLS = (
    "libcrypto-3-x64.dll",
    "libssl-3-x64.dll",
)
OPENSSL_X64_DLLS = frozenset(dll.lower() for dll in OPENSSL_DLLS)
OPENSSL_STOCK_PYTHON_DLLS = frozenset({"libcrypto-3.dll", "libssl-3.dll"})
MIN_OPENSSL_VERSION = (3, 5, 6)
OPENSSL_ALLOWED_DATA_EXPORTS = frozenset()
# Core OpenSSL 3.5.6+ function exports required by embedded Python 3.13 (_ssl.pyd / _hashlib.pyd)
# and KeelHost (zce.dll / libpq.dll). Enforced alongside all real consumer PE imports.
OPENSSL_REQUIRED_EXPORTS = {
    "libcrypto-3-x64.dll": (
        "EVP_MD_CTX_get_size_ex",
        "X509_STORE_get1_objects",
        "OPENSSL_init_crypto",
        "EVP_DigestInit_ex",
        "EVP_sha256",
    ),
    "libssl-3-x64.dll": (
        "SSL_SESSION_get_time_ex",
        "OPENSSL_init_ssl",
        "SSL_CTX_new",
        "SSL_CTX_load_verify_store",
        "TLS_client_method",
    ),
}
WINPY313_CORE_OPENSSL_PYDS = frozenset({"dlls/_ssl.pyd", "dlls/_hashlib.pyd"})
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


def _read_pe_metadata(path, with_exports=False, with_import_symbols=False, with_version=False):
    """Read PE machine, magic, imports, exports, import symbols and RT_VERSION without loading."""
    return _read_pe_metadata_bytes(
        Path(path).read_bytes(),
        with_exports=with_exports,
        with_import_symbols=with_import_symbols,
        with_version=with_version,
    )


def _read_pe_metadata_bytes(
    data, with_exports=False, with_import_symbols=False, with_version=False
):
    def unpack(fmt, offset, description):
        size = struct.calcsize(fmt)
        if offset < 0 or offset + size > len(data):
            raise ValueError(f"truncated {description}")
        return struct.unpack_from(fmt, data, offset)

    if len(data) < 0x40 or data[:2] != b"MZ":
        raise ValueError("missing or truncated MZ header")
    pe_offset = unpack("<I", 0x3C, "DOS header")[0]
    if pe_offset + 24 > len(data) or data[pe_offset:pe_offset + 4] != b"PE\0\0":
        raise ValueError("missing or truncated PE signature")

    coff_offset = pe_offset + 4
    machine, section_count = unpack("<HH", coff_offset, "COFF header")
    optional_size = unpack("<H", coff_offset + 16, "COFF header")[0]
    optional_offset = coff_offset + 20
    optional_end = optional_offset + optional_size
    if optional_end > len(data):
        raise ValueError("truncated optional header")

    magic = unpack("<H", optional_offset, "optional header")[0]
    if magic == 0x10B:  # PE32
        image_base = unpack("<I", optional_offset + 28, "PE32 image base")[0]
        directory_count_offset = optional_offset + 92
        directory_offset = optional_offset + 96
    elif magic == 0x20B:  # PE32+
        image_base = unpack("<Q", optional_offset + 24, "PE32+ image base")[0]
        directory_count_offset = optional_offset + 108
        directory_offset = optional_offset + 112
    else:
        raise ValueError(f"unsupported optional-header magic 0x{magic:04x}")
    if directory_count_offset + 4 > optional_end or optional_offset + 64 > optional_end:
        raise ValueError("optional header is too small for required PE fields")

    size_of_image = unpack("<I", optional_offset + 56, "optional header SizeOfImage")[0]
    size_of_headers = unpack("<I", optional_offset + 60, "optional header SizeOfHeaders")[0]
    directory_count = unpack("<I", directory_count_offset, "optional header data-directory count")[0]
    section_table = optional_end
    if section_count > 96 or section_table + section_count * 40 > len(data):
        raise ValueError("invalid or truncated PE section table")

    sections = []
    for index in range(section_count):
        section_offset = section_table + index * 40
        virtual_size, virtual_address, raw_size, raw_offset = unpack(
            "<IIII", section_offset + 8, "PE section header"
        )
        characteristics = unpack("<I", section_offset + 36, "PE section characteristics")[0]
        sections.append((virtual_address, virtual_size, raw_offset, raw_size, characteristics))

    def section_rva_to_offset_and_avail(rva, required_size=1):
        if rva < size_of_headers:
            raise ValueError(f"RVA 0x{rva:x} points into PE headers instead of a section")
        if size_of_image and rva + required_size > size_of_image:
            raise ValueError(
                f"RVA range [0x{rva:x}, 0x{rva + required_size:x}) exceeds SizeOfImage 0x{size_of_image:x}"
            )
        for virtual_address, virtual_size, raw_offset, raw_size, _ in sections:
            mapped_size = max(virtual_size, raw_size)
            if mapped_size == 0:
                continue
            sec_end = (
                min(virtual_address + mapped_size, size_of_image)
                if size_of_image
                else virtual_address + mapped_size
            )
            if virtual_address <= rva < sec_end:
                delta = rva - virtual_address
                if delta + required_size > raw_size:
                    raise ValueError(f"RVA 0x{rva:x} points into virtual padding")
                file_offset = raw_offset + delta
                if file_offset + required_size > len(data):
                    raise ValueError(f"RVA 0x{rva:x} is outside the file")
                max_in_image = (sec_end - rva) if size_of_image else (raw_size - delta)
                return file_offset, min(raw_size - delta, max_in_image)
        raise ValueError(f"RVA 0x{rva:x} is not mapped by a PE section")

    def section_rva_to_offset(rva, required_size=1):
        return section_rva_to_offset_and_avail(rva, required_size)[0]

    def classify_direct_export_rva(rva):
        if rva == 0 or rva < size_of_headers or rva >= size_of_image:
            return None
        for virtual_address, virtual_size, raw_offset, raw_size, characteristics in sections:
            mapped_size = max(virtual_size, raw_size)
            if mapped_size == 0:
                continue
            sec_end = min(virtual_address + mapped_size, size_of_image)
            if virtual_address <= rva < sec_end:
                delta = rva - virtual_address
                has_raw_bytes = delta < raw_size
                if has_raw_bytes and raw_offset + delta >= len(data):
                    return None
                return {
                    "rva": rva,
                    "executable": bool(characteristics & PE_SCN_MEM_EXECUTE),
                    "has_raw_bytes": has_raw_bytes,
                }
        return None

    def rva_to_offset(rva, required_size=1):
        if rva < size_of_headers:
            if rva + required_size <= len(data):
                return rva
            raise ValueError(f"header RVA 0x{rva:x} is outside the file")
        return section_rva_to_offset(rva, required_size)

    def data_directory(index):
        entry_offset = directory_offset + index * 8
        if index >= directory_count or entry_offset + 8 > optional_end:
            return (0, 0)
        return unpack("<II", entry_offset, "PE data directory")

    def read_import_name(rva):
        offset = rva_to_offset(rva)
        end = data.find(b"\0", offset, min(len(data), offset + 4096))
        if end < 0:
            raise ValueError(f"unterminated import name at RVA 0x{rva:x}")
        try:
            name = data[offset:end].decode("ascii")
        except UnicodeDecodeError as exc:
            raise ValueError(f"non-ASCII import name at RVA 0x{rva:x}") from exc
        if not name or len(name) > 255 or "/" in name or "\\" in name or ":" in name:
            raise ValueError(f"unsafe import name {name!r}")
        return name.lower()

    def read_descriptors(directory_index, descriptor_size, name_offset, is_delay):
        directory_rva, directory_size = data_directory(directory_index)
        if not directory_rva:
            return []
        descriptor_limit = min(4096, max(1, directory_size // descriptor_size + 1))
        names = []
        for index in range(descriptor_limit):
            descriptor_rva = directory_rva + index * descriptor_size
            descriptor_offset = rva_to_offset(descriptor_rva, descriptor_size)
            descriptor = data[descriptor_offset:descriptor_offset + descriptor_size]
            if not any(descriptor):
                return sorted(set(names))
            name_value = struct.unpack_from("<I", descriptor, name_offset)[0]
            if not name_value:
                raise ValueError("import descriptor has an empty DLL name")
            if is_delay:
                attributes = struct.unpack_from("<I", descriptor, 0)[0]
                if not (attributes & 1):
                    if name_value < image_base:
                        raise ValueError("delay-import VA is below ImageBase")
                    name_value -= image_base
            names.append(read_import_name(name_value))
        raise ValueError("import descriptor table has no terminator")

    def read_ascii(rva, description):
        offset = rva_to_offset(rva)
        end = data.find(b"\0", offset, min(len(data), offset + 4096))
        if end <= offset:
            raise ValueError(f"empty or unterminated {description} at RVA 0x{rva:x}")
        try:
            return data[offset:end].decode("ascii")
        except UnicodeDecodeError as exc:
            raise ValueError(f"non-ASCII {description} at RVA 0x{rva:x}") from exc

    def read_section_ascii(rva, description):
        offset, avail_raw = section_rva_to_offset_and_avail(rva, 1)
        bound = min(avail_raw, len(data) - offset, 4096)
        end = data.find(b"\0", offset, offset + bound)
        if end <= offset:
            raise ValueError(f"empty or unterminated {description} at RVA 0x{rva:x}")
        try:
            return data[offset:end].decode("ascii")
        except UnicodeDecodeError as exc:
            raise ValueError(f"non-ASCII {description} at RVA 0x{rva:x}") from exc

    def read_forwarder(rva, directory_end):
        offset, avail_raw = section_rva_to_offset_and_avail(rva, 1)
        remaining_dir = directory_end - rva
        if remaining_dir <= 0:
            raise ValueError(f"export forwarder RVA 0x{rva:x} is outside export directory")
        bound = min(remaining_dir, avail_raw, len(data) - offset, 4096)
        end = data.find(b"\0", offset, offset + bound)
        if end <= offset:
            raise ValueError(
                f"empty or unterminated export forwarder at RVA 0x{rva:x} within export directory"
            )
        try:
            return data[offset:end].decode("ascii")
        except UnicodeDecodeError as exc:
            raise ValueError(f"non-ASCII export forwarder at RVA 0x{rva:x}") from exc

    def read_exports():
        directory_rva, directory_size = data_directory(0)
        if not directory_rva and not directory_size:
            return {}, {}, 0, {}, {}
        if size_of_image <= size_of_headers:
            raise ValueError(
                f"invalid PE SizeOfImage 0x{size_of_image:x} (SizeOfHeaders=0x{size_of_headers:x})"
            )
        if not directory_rva or directory_size < 40:
            raise ValueError(
                f"invalid export directory (rva=0x{directory_rva:x}, size={directory_size})"
            )
        offset = section_rva_to_offset(directory_rva, directory_size)
        (
            ordinal_base,
            function_count,
            name_count,
            functions_rva,
            names_rva,
            ordinals_rva,
        ) = struct.unpack_from("<6I", data, offset + 16)
        if ordinal_base > 0xFFFF:
            raise ValueError(f"invalid export ordinal base {ordinal_base}")
        if function_count > 65536 or name_count > 65536:
            raise ValueError("invalid export directory counts")
        if function_count > 0 and not functions_rva:
            raise ValueError("export directory has null AddressOfFunctions")
        if name_count > 0 and (not names_rva or not ordinals_rva):
            raise ValueError("export directory has null name or ordinal table")

        directory_end = directory_rva + directory_size
        export_ordinals = {}
        export_targets = {}
        for eat_index in range(function_count):
            function_rva = unpack(
                "<I",
                section_rva_to_offset(functions_rva + eat_index * 4, 4),
                "export address table",
            )[0]
            if function_rva == 0:
                continue
            ordinal = ordinal_base + eat_index
            if ordinal > 0xFFFF:
                raise ValueError(f"export ordinal {ordinal} exceeds 16-bit range")
            if directory_rva <= function_rva < directory_end:
                fwd = read_forwarder(function_rva, directory_end)
                export_ordinals[ordinal] = fwd
                export_targets[ordinal] = {"forwarded": True, "forwarder": fwd}
            else:
                target_info = classify_direct_export_rva(function_rva)
                if target_info is None:
                    raise ValueError(
                        f"export ordinal {ordinal} EAT RVA 0x{function_rva:x} is outside "
                        f"SizeOfImage 0x{size_of_image:x} or not mapped by a valid PE section"
                    )
                export_ordinals[ordinal] = None
                export_targets[ordinal] = {"forwarded": False, **target_info}

        exports = {}
        export_name_to_ordinal = {}
        for index in range(name_count):
            name_rva = unpack(
                "<I", section_rva_to_offset(names_rva + index * 4, 4), "export name table"
            )[0]
            eat_index = unpack(
                "<H",
                section_rva_to_offset(ordinals_rva + index * 2, 2),
                "export ordinal table",
            )[0]
            if eat_index >= function_count:
                raise ValueError(f"export ordinal index {eat_index} is out of range")
            export_name = read_section_ascii(name_rva, "export name")
            ordinal = ordinal_base + eat_index
            if ordinal not in export_ordinals:
                raise ValueError(
                    f"export {export_name!r} (ordinal {ordinal}) has null EAT address"
                )
            if export_name in exports:
                raise ValueError(f"duplicate export name {export_name!r}")
            exports[export_name] = export_ordinals[ordinal]
            export_name_to_ordinal[export_name] = ordinal
        return exports, export_ordinals, ordinal_base, export_name_to_ordinal, export_targets

    def read_import_symbols():
        is_pe64 = magic == 0x20B
        thunk_step = 8 if is_pe64 else 4
        thunk_fmt = "<Q" if is_pe64 else "<I"
        ordinal_flag = (1 << 63) if is_pe64 else (1 << 31)
        by_dll = {}
        ordinals_by_dll = {}
        errors_by_dll = {}

        def parse_thunk_table(dll_name, thunk_rva, is_rva, kind_label):
            sym_set = by_dll.setdefault(dll_name, set())
            ord_set = ordinals_by_dll.setdefault(dll_name, set())
            for thunk_index in range(65536):
                thunk_offset = rva_to_offset(thunk_rva + thunk_index * thunk_step, thunk_step)
                val = unpack(thunk_fmt, thunk_offset, f"{kind_label} thunk")[0]
                if val == 0:
                    return
                if val & ordinal_flag:
                    raw_ord = val & ~ordinal_flag
                    if raw_ord > 0xFFFF:
                        raise ValueError(
                            f"invalid {kind_label} ordinal 0x{raw_ord:x} for {dll_name}"
                        )
                    ord_set.add(raw_ord)
                    continue
                if is_rva:
                    if val >= 0x80000000:
                        raise ValueError(
                            f"invalid {kind_label} hint/name RVA 0x{val:x} for {dll_name}"
                        )
                    hint_rva = val
                else:
                    if val < image_base or (val - image_base) >= 0x80000000:
                        raise ValueError(
                            f"invalid {kind_label} hint/name VA 0x{val:x} for {dll_name}"
                        )
                    hint_rva = val - image_base
                sym_set.add(read_ascii(hint_rva + 2, f"{kind_label} symbol"))
            raise ValueError(f"{kind_label} thunk table for {dll_name} has no terminator")

        imp_rva, imp_size = data_directory(1)
        if not imp_rva and imp_size:
            raise ValueError("import directory has zero RVA with non-zero size")
        if imp_rva:
            descriptor_limit = min(4096, max(1, imp_size // 20 + 1))
            terminated = False
            for index in range(descriptor_limit):
                descriptor_rva = imp_rva + index * 20
                descriptor_offset = rva_to_offset(descriptor_rva, 20)
                descriptor = data[descriptor_offset:descriptor_offset + 20]
                if not any(descriptor):
                    terminated = True
                    break
                oft, time_date_stamp, _, name_rva, ft = struct.unpack_from("<5I", descriptor, 0)
                if not name_rva:
                    raise ValueError("import descriptor has an empty DLL name")
                dll_name = read_import_name(name_rva)
                by_dll.setdefault(dll_name, set())
                ordinals_by_dll.setdefault(dll_name, set())
                if oft:
                    parse_thunk_table(dll_name, oft, True, "import")
                elif ft:
                    if time_date_stamp != 0:
                        errors_by_dll.setdefault(dll_name, []).append(
                            "bound import descriptor lacks OriginalFirstThunk (ILT)"
                        )
                    else:
                        parse_thunk_table(dll_name, ft, True, "import")
                else:
                    errors_by_dll.setdefault(dll_name, []).append(
                        "import descriptor has neither OriginalFirstThunk nor FirstThunk"
                    )
            if not terminated:
                raise ValueError("import descriptor table has no terminator")

        delay_rva, delay_size = data_directory(13)
        if not delay_rva and delay_size:
            raise ValueError("delay-import directory has zero RVA with non-zero size")
        if delay_rva:
            descriptor_limit = min(4096, max(1, delay_size // 32 + 1))
            terminated = False
            for index in range(descriptor_limit):
                descriptor_rva = delay_rva + index * 32
                descriptor_offset = rva_to_offset(descriptor_rva, 32)
                descriptor = data[descriptor_offset:descriptor_offset + 32]
                if not any(descriptor):
                    terminated = True
                    break
                attributes, name_val, _, _, int_val, _, _, _ = struct.unpack_from("<8I", descriptor, 0)
                if not name_val:
                    raise ValueError("delay-import descriptor has an empty DLL name")
                is_rva = bool(attributes & 1)
                if is_rva:
                    name_rva = name_val
                else:
                    if name_val < image_base:
                        raise ValueError("delay-import VA is below ImageBase")
                    name_rva = name_val - image_base
                dll_name = read_import_name(name_rva)
                by_dll.setdefault(dll_name, set())
                ordinals_by_dll.setdefault(dll_name, set())
                if attributes & ~1:
                    errors_by_dll.setdefault(dll_name, []).append(
                        f"unsupported delay-import attributes 0x{attributes:x}"
                    )
                    continue
                if not int_val:
                    errors_by_dll.setdefault(dll_name, []).append(
                        "delay-import descriptor has no Import Name Table (pINT)"
                    )
                    continue
                if is_rva:
                    int_rva = int_val
                else:
                    if int_val < image_base:
                        raise ValueError("delay-import INT VA is below ImageBase")
                    int_rva = int_val - image_base
                parse_thunk_table(dll_name, int_rva, is_rva, "delay-import")
            if not terminated:
                raise ValueError("delay-import descriptor table has no terminator")

        return (
            {dll: sorted(syms) for dll, syms in by_dll.items()},
            {dll: sorted(ords) for dll, ords in ordinals_by_dll.items()},
            errors_by_dll,
        )

    def read_file_version_tuple():
        rsrc_rva, rsrc_size = data_directory(2)
        if not rsrc_rva and not rsrc_size:
            return None
        if size_of_image <= size_of_headers:
            raise ValueError(
                f"invalid PE SizeOfImage 0x{size_of_image:x} (SizeOfHeaders=0x{size_of_headers:x})"
            )
        if not rsrc_rva or rsrc_size < 16:
            raise ValueError(
                f"invalid or truncated resource data directory (rva=0x{rsrc_rva:x}, size={rsrc_size})"
            )
        rsrc_base = section_rva_to_offset(rsrc_rva, rsrc_size)
        rsrc_bytes = data[rsrc_base:rsrc_base + rsrc_size]
        rsrc_end = rsrc_rva + rsrc_size

        def overlaps_any(span, existing_spans):
            s0, s1 = span
            for e0, e1 in existing_spans:
                if s0 < e1 and e0 < s1:
                    return True
            return False

        def read_rsrc_dir(dir_rel, seen_dirs, prior_spans):
            if dir_rel in seen_dirs:
                raise ValueError(f"resource directory cycle detected at +0x{dir_rel:x}")
            if dir_rel < 0 or dir_rel + 16 > rsrc_size:
                raise ValueError(
                    f"resource directory at +0x{dir_rel:x} exceeds declared resource size 0x{rsrc_size:x}"
                )
            _, _, _, _, named_cnt, id_cnt = struct.unpack_from("<IIHHHH", rsrc_bytes, dir_rel)
            total = named_cnt + id_cnt
            dir_len = 16 + total * 8
            if total > 4096 or dir_rel + dir_len > rsrc_size:
                raise ValueError(
                    f"resource directory entries at +0x{dir_rel:x} exceed declared resource size 0x{rsrc_size:x}"
                )
            dir_span = (dir_rel, dir_rel + dir_len)
            if overlaps_any(dir_span, prior_spans):
                raise ValueError(f"overlapping resource directory span at +0x{dir_rel:x}")
            entries = []
            seen_ids = set()
            for idx in range(total):
                name_or_id, sub_off = struct.unpack_from("<II", rsrc_bytes, dir_rel + 16 + idx * 8)
                if name_or_id in seen_ids:
                    raise ValueError(f"duplicate resource directory entry 0x{name_or_id:x} at +0x{dir_rel:x}")
                seen_ids.add(name_or_id)
                entries.append((name_or_id, sub_off))
            return entries, dir_span

        l1_entries, l1_span = read_rsrc_dir(0, set(), ())
        rt_version_sub = None
        for name_or_id, sub_off in l1_entries:
            if not (name_or_id & 0x80000000) and name_or_id == 16:
                if not (sub_off & 0x80000000):
                    raise ValueError("RT_VERSION resource entry does not point to a subdirectory")
                rt_version_sub = sub_off & 0x7FFFFFFF
                break
        if rt_version_sub is None:
            return None

        key_utf16 = "VS_VERSION_INFO\0".encode("utf-16-le")
        fixed_off = (6 + len(key_utf16) + 3) & ~3
        min_version_block = fixed_off + 52

        found_data_entry = False
        seen_l1 = {0}
        l2_entries, l2_span = read_rsrc_dir(rt_version_sub, seen_l1, (l1_span,))
        for _, id_sub in l2_entries:
            if not (id_sub & 0x80000000):
                raise ValueError("RT_VERSION level-2 entry does not point to a subdirectory")
            l3_rel = id_sub & 0x7FFFFFFF
            seen_l2 = seen_l1 | {rt_version_sub}
            l3_entries, l3_span = read_rsrc_dir(l3_rel, seen_l2, (l1_span, l2_span))
            for _, lang_sub in l3_entries:
                if lang_sub & 0x80000000:
                    raise ValueError(
                        "RT_VERSION level-3 entry points to a subdirectory instead of data"
                    )
                if lang_sub + 16 > rsrc_size:
                    raise ValueError(
                        f"RT_VERSION data entry at +0x{lang_sub:x} exceeds resource size 0x{rsrc_size:x}"
                    )
                de_span = (lang_sub, lang_sub + 16)
                if lang_sub in (0, rt_version_sub, l3_rel) or overlaps_any(de_span, (l1_span, l2_span, l3_span)):
                    raise ValueError(f"RT_VERSION data entry at +0x{lang_sub:x} overlaps resource hierarchy")
                found_data_entry = True
                blob_rva, blob_size = struct.unpack_from("<II", rsrc_bytes, lang_sub)
                if blob_size < min_version_block:
                    raise ValueError(
                        f"RT_VERSION data blob size {blob_size} is smaller than minimum {min_version_block}"
                    )
                if blob_rva < rsrc_rva or blob_rva + blob_size > rsrc_end:
                    raise ValueError(
                        f"RT_VERSION data blob [0x{blob_rva:x}, 0x{blob_rva + blob_size:x}) "
                        f"lies outside declared resource directory [0x{rsrc_rva:x}, 0x{rsrc_end:x})"
                    )
                blob_rel = blob_rva - rsrc_rva
                if overlaps_any((blob_rel, blob_rel + blob_size), (l1_span, l2_span, l3_span, de_span)):
                    raise ValueError(f"RT_VERSION data blob at RVA 0x{blob_rva:x} overlaps resource directory")
                if blob_rva % 4 != 0 or (blob_rva + fixed_off) % 4 != 0:
                    raise ValueError(
                        f"RT_VERSION data blob RVA 0x{blob_rva:x} "
                        f"(VS_FIXEDFILEINFO RVA 0x{blob_rva + fixed_off:x}) is not 4-byte aligned"
                    )
                blob_off = section_rva_to_offset(blob_rva, blob_size)
                blob = data[blob_off:blob_off + blob_size]
                w_length, w_value_length, w_type = struct.unpack_from("<HHH", blob, 0)
                if w_type != 0:
                    raise ValueError(f"invalid VS_VERSIONINFO wType {w_type} (expected 0)")
                if w_length < min_version_block or w_length > blob_size:
                    raise ValueError(
                        f"invalid VS_VERSIONINFO wLength {w_length} "
                        f"(blob size {blob_size}, minimum {min_version_block})"
                    )
                if blob[6:6 + len(key_utf16)] != key_utf16:
                    raise ValueError("VS_VERSIONINFO szKey does not match 'VS_VERSION_INFO'")
                if w_value_length < 52 or fixed_off + w_value_length > w_length:
                    raise ValueError(
                        f"invalid VS_VERSIONINFO wValueLength {w_value_length} "
                        f"(requires >= 52 and within wLength {w_length})"
                    )
                fixed_fields = struct.unpack_from("<13I", blob, fixed_off)
                sig, _, ver_ms, ver_ls = fixed_fields[:4]
                if sig != 0xFEEF04BD:
                    raise ValueError(f"invalid VS_FIXEDFILEINFO signature 0x{sig:08x}")
                return (
                    ver_ms >> 16,
                    ver_ms & 0xFFFF,
                    ver_ls >> 16,
                    ver_ls & 0xFFFF,
                )
        if not found_data_entry:
            raise ValueError("RT_VERSION resource directory has no data entry")
        return None

    metadata = {
        "machine": machine,
        "magic": magic,
        "size_of_image": size_of_image,
        "imports": read_descriptors(1, 20, 12, False),
        "delay_imports": read_descriptors(13, 32, 4, True),
    }
    if with_exports:
        (
            exports,
            export_ordinals,
            export_base,
            export_name_to_ordinal,
            export_targets,
        ) = read_exports()
        metadata["exports"] = exports
        metadata["export_ordinals"] = export_ordinals
        metadata["export_base"] = export_base
        metadata["export_name_to_ordinal"] = export_name_to_ordinal
        metadata["export_targets"] = export_targets
    if with_import_symbols:
        imp_syms, imp_ords, imp_errs = read_import_symbols()
        metadata["import_symbols"] = imp_syms
        metadata["import_ordinals"] = imp_ords
        metadata["import_symbol_errors"] = imp_errs
    if with_version:
        metadata["file_version"] = read_file_version_tuple()
    return metadata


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
    _, host_libs = validate_openssl_source_dirs(
        args.host_dir, release_dir=getattr(args, "guard_host_lib_dir", None)
    )
    tools = (args.workspace / "modules" / "KeelBase" / "tools" / "keelbase_guard").resolve()
    project = tools / "KeelBaseGuard.vcxproj"
    pack_script = tools / "pack-online.cjs"
    if not project.is_file():
        raise SystemExit(f"Guard MSBuild project does not exist: {project}")
    if not pack_script.is_file():
        raise SystemExit(f"Guard packaging script does not exist: {pack_script}")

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


def _abspath_no_deref(path):
    """Normalize to an absolute Path without dereferencing symlinks or Windows junctions."""
    return Path(os.path.abspath(os.fspath(path)))


def _is_link_or_junction(path):
    path = Path(path)
    if path.is_symlink():
        return True
    isjunction = getattr(os.path, "isjunction", None)
    if isjunction is not None:
        try:
            if isjunction(path):
                return True
        except OSError:
            pass
    return False


def _is_regular_file(path):
    path = Path(path)
    return not _is_link_or_junction(path) and path.is_file()


def _resolve_regular_case_insensitive_file(directory, filename, context):
    directory = Path(directory)
    if _is_link_or_junction(directory) or not directory.is_dir():
        return None
    matches = [entry for entry in directory.iterdir() if entry.name.lower() == filename.lower()]
    if not matches:
        return None
    if len(matches) > 1:
        raise SystemExit(f"{context}: multiple case-variant entries for {filename}: {[m.name for m in matches]}")
    entry = matches[0]
    if _is_link_or_junction(entry):
        raise SystemExit(f"{context}: symlink/junction is not allowed for {entry}")
    if not entry.is_file():
        raise SystemExit(f"{context}: expected regular file, got non-file entry {entry}")
    return entry


def _walk_directory_fail_closed(root_dir, context):
    """Walk root_dir without following links, rejecting symlinks/junctions and any scan error."""
    root_dir = Path(root_dir)
    try:
        st = os.lstat(root_dir)
    except FileNotFoundError:
        return []
    except OSError as exc:
        raise SystemExit(f"{context}: failed to inspect directory {root_dir}: {exc}") from exc
    if _is_link_or_junction(root_dir):
        raise SystemExit(f"{context}: symlink/junction is not allowed for {root_dir}")
    if not stat.S_ISDIR(st.st_mode):
        raise SystemExit(f"{context}: expected regular directory, got {root_dir}")

    def _raise_walk_error(exc):
        raise SystemExit(f"{context}: failed to scan directory {root_dir}: {exc}") from exc

    entries = []
    try:
        for dirpath, dirnames, filenames in os.walk(
            root_dir, topdown=True, onerror=_raise_walk_error, followlinks=False
        ):
            base = Path(dirpath)
            dirnames.sort()
            for name in dirnames:
                sub = base / name
                if _is_link_or_junction(sub):
                    raise SystemExit(f"{context}: symlink/junction is not allowed for {sub}")
                entries.append(sub)
            for name in sorted(filenames):
                file_path = base / name
                if _is_link_or_junction(file_path):
                    raise SystemExit(f"{context}: symlink/junction is not allowed for {file_path}")
                entries.append(file_path)
    except OSError as exc:
        raise SystemExit(f"{context}: failed to scan directory {root_dir}: {exc}") from exc
    return entries


def _sha256_file(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _format_pe_version(version_tuple):
    if not version_tuple:
        return "missing"
    return ".".join(str(part) for part in version_tuple)


def validate_openssl_source_dirs(host_dir, release_dir=None):
    """Validate raw un-dereferenced host_dir and release_dir (derived sibling Release when
    release_dir is None) for symlinks/junctions BEFORE any dereference, sibling derivation,
    manifest read, or external build tool invocation."""
    host_dir = _abspath_no_deref(host_dir)
    if _is_link_or_junction(host_dir):
        raise SystemExit(
            f"KeelHost stage: symlink/junction is not allowed for OpenSSL lookup: {host_dir}"
        )
    if release_dir is None:
        release_dir = host_dir.parent / "Release"
    else:
        release_dir = _abspath_no_deref(release_dir)
    if _is_link_or_junction(release_dir):
        raise SystemExit(
            f"KeelHost Release: symlink/junction is not allowed for OpenSSL lookup: {release_dir}"
        )
    return host_dir, release_dir


def resolve_openssl_runtime_sources(host_dir, release_dir=None, fallback_dirs=()):
    """Resolve paired libcrypto-3-x64.dll and libssl-3-x64.dll from a single directory.

    Prefers release_dir (default: <host_dir>/../Release) and host_dir. Checks both raw
    un-dereferenced source directories for symlinks/junctions BEFORE deriving sibling
    directories or deduplicating identical targets. When both release_dir and host_dir
    contain OpenSSL DLLs, verifies SHA-256 parity across both to reject stale staging
    copies. Refuses symlinks/junctions, non-files, and partial single-DLL directories so
    paired DLLs are never mixed across directories.
    """
    host_dir, release_dir = validate_openssl_source_dirs(host_dir, release_dir=release_dir)

    def inspect_dir(directory, label):
        if directory is None:
            return None
        directory = _abspath_no_deref(directory)
        if _is_link_or_junction(directory):
            raise SystemExit(f"{label}: symlink/junction is not allowed for OpenSSL lookup: {directory}")
        if not directory.exists():
            return None
        if not directory.is_dir():
            raise SystemExit(f"{label}: expected regular directory for OpenSSL lookup: {directory}")
        found = {}
        for dll in OPENSSL_DLLS:
            resolved = _resolve_regular_case_insensitive_file(directory, dll, label)
            if resolved is not None:
                found[dll.lower()] = resolved
        if not found:
            return None
        if len(found) != len(OPENSSL_DLLS):
            missing = [dll for dll in OPENSSL_DLLS if dll.lower() not in found]
            raise SystemExit(
                f"{label} ({directory}): incomplete OpenSSL DLL pair (missing {', '.join(missing)}; "
                "cross-directory mixing is forbidden)"
            )
        return found

    same_primary = (
        release_dir.exists()
        and host_dir.exists()
        and release_dir.resolve() == host_dir.resolve()
    )
    release_pair = inspect_dir(release_dir, "KeelHost Release")
    host_pair = None if same_primary else inspect_dir(host_dir, "KeelHost stage")

    if release_pair is not None and host_pair is not None:
        for dll in OPENSSL_DLLS:
            key = dll.lower()
            if _sha256_file(release_pair[key]) != _sha256_file(host_pair[key]):
                raise SystemExit(
                    f"OpenSSL DLL mismatch between KeelHost Release ({release_pair[key]}) and "
                    f"KeelHost stage ({host_pair[key]}); rebuild KeelHost Release|x64 to refresh stage"
                )
        return release_pair
    if release_pair is not None:
        return release_pair
    if host_pair is not None:
        return host_pair

    for fb in fallback_dirs:
        fb_pair = inspect_dir(Path(fb), f"fallback OpenSSL dir ({fb})")
        if fb_pair is not None:
            return fb_pair

    raise SystemExit(
        f"Missing paired OpenSSL runtime DLLs ({', '.join(OPENSSL_DLLS)}); "
        f"searched {release_dir} and {host_dir}"
    )


def _parse_pe_forwarder(forwarder):
    """Parse PE export forwarder string `dll.symbol` or `dll.#ordinal`."""
    if not forwarder or "." not in forwarder:
        raise ValueError(f"invalid export forwarder target {forwarder!r}")
    if any(ord(ch) < 0x21 or ord(ch) > 0x7E for ch in forwarder):
        raise ValueError(f"export forwarder contains illegal character {forwarder!r}")
    mod_part, sym_part = forwarder.rsplit(".", 1)
    if (
        not mod_part
        or not sym_part
        or len(mod_part) > 255
        or "/" in mod_part
        or "\\" in mod_part
        or ":" in mod_part
    ):
        raise ValueError(f"invalid export forwarder target {forwarder!r}")
    target_dll = (
        mod_part.lower() if mod_part.lower().endswith(".dll") else f"{mod_part.lower()}.dll"
    )
    if sym_part.startswith("#"):
        ord_str = sym_part[1:]
        if not ord_str or not ord_str.isascii() or not ord_str.isdigit():
            raise ValueError(f"invalid export forwarder ordinal {forwarder!r}")
        ord_num = int(ord_str)
        if ord_num < 0 or ord_num > 0xFFFF:
            raise ValueError(f"export forwarder ordinal out of range {forwarder!r}")
        return target_dll, "ordinal", ord_num
    return target_dll, "name", sym_part


def _load_same_dir_export_dll(directory, dll_cache, dll_name, label):
    dll_key = dll_name.lower()
    if dll_key in dll_cache:
        return dll_cache[dll_key]
    dll_path = _resolve_regular_case_insensitive_file(directory, dll_name, f"{label}/{dll_name}")
    if dll_path is None:
        return None
    meta = _read_pe_metadata(dll_path, with_exports=True)
    if meta["machine"] != PE_MACHINE_AMD64 or meta.get("magic") != PE_MAGIC_PE32_PLUS:
        raise ValueError(
            f"{label}/{dll_path.name} is not AMD64 PE32+ "
            f"(machine=0x{meta['machine']:04x}, magic=0x{meta.get('magic', 0):04x})"
        )
    dll_cache[dll_key] = meta
    return meta


def _verify_pe_export_resolvable(
    directory,
    dll_cache,
    start_dll,
    kind,
    key,
    origin_desc,
    label,
    require_executable=False,
):
    """Verify an export (by name or ordinal) exists and recursively validate forwarder chains
    within the same-directory packaged DLL set with cycle detection. When require_executable=True,
    the final target (including end of any forwarder chain) must lie in an IMAGE_SCN_MEM_EXECUTE
    section backed by real raw file bytes."""
    curr_dll = start_dll.lower()
    curr_kind = kind
    curr_key = key
    visited_ordinals = set()
    trace = []
    max_hops = 32

    for _ in range(max_hops + 1):
        meta = _load_same_dir_export_dll(directory, dll_cache, curr_dll, label)
        if meta is None:
            raise ValueError(
                f"{origin_desc} export forwarder target DLL not packaged in {label}: {curr_dll}"
                + (f" (chain: {' -> '.join(trace)})" if trace else "")
            )
        if curr_kind == "name":
            exports = meta.get("exports") or {}
            if curr_key not in exports:
                if trace:
                    raise ValueError(
                        f"{origin_desc} export forwarder target symbol missing: {curr_dll}!{curr_key}"
                        f" (chain: {' -> '.join(trace)})"
                    )
                raise ValueError(f"{origin_desc} missing export symbol: {curr_dll}!{curr_key}")
            forwarder = exports[curr_key]
            canonical_ord = (meta.get("export_name_to_ordinal") or {}).get(curr_key)
            node_desc = f"{curr_dll}!{curr_key}"
        else:
            ordinals = meta.get("export_ordinals") or {}
            if curr_key not in ordinals:
                if trace:
                    raise ValueError(
                        f"{origin_desc} export forwarder target ordinal missing: {curr_dll}!#{curr_key}"
                        f" (chain: {' -> '.join(trace)})"
                    )
                raise ValueError(f"{origin_desc} missing export ordinal: {curr_dll}!#{curr_key}")
            forwarder = ordinals[curr_key]
            canonical_ord = curr_key
            node_desc = f"{curr_dll}!#{curr_key}"

        node_id = (curr_dll, canonical_ord if canonical_ord is not None else (curr_kind, curr_key))
        if node_id in visited_ordinals:
            raise ValueError(
                f"{origin_desc} export forwarder cycle detected: {' -> '.join(trace + [node_desc])}"
            )
        visited_ordinals.add(node_id)
        trace.append(node_desc)

        if forwarder is None:
            if require_executable:
                target_info = (meta.get("export_targets") or {}).get(canonical_ord)
                if (
                    not target_info
                    or target_info.get("forwarded")
                    or not target_info.get("executable")
                    or not target_info.get("has_raw_bytes")
                ):
                    rva_str = (
                        f"0x{target_info['rva']:x}"
                        if target_info and "rva" in target_info
                        else "unknown"
                    )
                    raise ValueError(
                        f"{origin_desc} required function export {node_desc} (RVA={rva_str}) "
                        "does not point to an executable section backed by raw file bytes"
                        + (f" (chain: {' -> '.join(trace)})" if len(trace) > 1 else "")
                    )
            return
        curr_dll, curr_kind, curr_key = _parse_pe_forwarder(forwarder)

    raise ValueError(
        f"{origin_desc} export forwarder exceeds max hops ({max_hops}): {' -> '.join(trace)}"
    )


def verify_openssl_dir_runtime(
    host_dir,
    label="Host",
    extra_consumers=None,
    consumer_files=None,
):
    """Fail-closed verification of paired OpenSSL 3.5.6+ runtime DLLs in host_dir:
    1. Regular non-symlink files, AMD64 PE32+, strict 4-part RT_VERSION VS_FIXEDFILEINFO;
    2. Exact 4-part equality between libcrypto-3-x64.dll and libssl-3-x64.dll, and >= (3, 5, 6);
    3. All export directory entries valid and forwarder chains acyclic within host_dir;
    4. Required function exports point to IMAGE_SCN_MEM_EXECUTE sections with raw file backing;
    5. All consumer PEs (every root EXE/DLL + optional extra_consumers/consumer_files, covering
       normal, delay-load, and ordinal imports) resolve cleanly against the packaged OpenSSL exports.
    """
    host_dir = Path(host_dir)
    if _is_link_or_junction(host_dir) or not host_dir.is_dir():
        raise SystemExit(f"{label}: OpenSSL target directory is missing or symlink/junction: {host_dir}")

    versions = {}
    openssl_meta = {}
    try:
        for dll_name in OPENSSL_DLLS:
            key = dll_name.lower()
            dll_path = _resolve_regular_case_insensitive_file(host_dir, dll_name, f"{label}/{dll_name}")
            if dll_path is None:
                raise ValueError(
                    f"{label} is missing required OpenSSL runtime DLL {dll_name}"
                )
            meta = _read_pe_metadata(
                dll_path, with_exports=True, with_import_symbols=True, with_version=True
            )
            if meta["machine"] != PE_MACHINE_AMD64 or meta.get("magic") != PE_MAGIC_PE32_PLUS:
                raise ValueError(
                    f"{label}/{dll_name} is not AMD64 PE32+ "
                    f"(machine=0x{meta['machine']:04x}, magic=0x{meta.get('magic', 0):04x})"
                )
            ver = meta.get("file_version")
            if not ver or len(ver) != 4 or all(part == 0 for part in ver):
                raise ValueError(f"{label}/{dll_name} lacks valid PE VersionInfo (fail-closed)")
            openssl_meta[key] = meta
            versions[key] = tuple(ver)

        crypto_key, ssl_key = (name.lower() for name in OPENSSL_DLLS)
        crypto_ver = versions[crypto_key]
        ssl_ver = versions[ssl_key]
        if crypto_ver != ssl_ver:
            raise ValueError(
                f"{label} OpenSSL runtime version mismatch: "
                f"libcrypto-3-x64.dll={_format_pe_version(crypto_ver)} vs "
                f"libssl-3-x64.dll={_format_pe_version(ssl_ver)} (exact 4-part match required)"
            )
        if crypto_ver[:3] < MIN_OPENSSL_VERSION:
            raise ValueError(
                f"{label} OpenSSL runtime version {_format_pe_version(crypto_ver)} is below "
                f"minimum {_format_pe_version(MIN_OPENSSL_VERSION)}"
            )

        dll_cache = dict(openssl_meta)
        for dll_name in OPENSSL_DLLS:
            dll_key = dll_name.lower()
            meta = openssl_meta[dll_key]
            for sym, forwarder in sorted((meta.get("exports") or {}).items()):
                if forwarder is not None:
                    _verify_pe_export_resolvable(
                        host_dir, dll_cache, dll_key, "name", sym, f"{label}/{dll_name}", label
                    )
            for ord_num, forwarder in sorted((meta.get("export_ordinals") or {}).items()):
                if forwarder is not None:
                    _verify_pe_export_resolvable(
                        host_dir, dll_cache, dll_key, "ordinal", ord_num, f"{label}/{dll_name}", label
                    )

        for dll_name, required_syms in OPENSSL_REQUIRED_EXPORTS.items():
            dll_key = dll_name.lower()
            available = openssl_meta[dll_key].get("exports") or {}
            missing_req = [sym for sym in required_syms if sym not in available]
            if missing_req:
                raise ValueError(
                    f"{label}/{dll_name} ({_format_pe_version(versions[dll_key])}) "
                    f"is missing required OpenSSL export(s): {', '.join(missing_req)}"
                )
            for sym in required_syms:
                _verify_pe_export_resolvable(
                    host_dir,
                    dll_cache,
                    dll_key,
                    "name",
                    sym,
                    f"{label}/{dll_name} required exports",
                    label,
                    require_executable=(sym not in OPENSSL_ALLOWED_DATA_EXPORTS),
                )

        all_consumers = {}
        for entry in sorted(host_dir.iterdir(), key=lambda p: p.name.lower()):
            if entry.suffix.lower() not in (".exe", ".dll"):
                continue
            if _is_link_or_junction(entry):
                raise ValueError(f"{label}/{entry.name} is a symlink/junction (not allowed)")
            if not entry.is_file():
                continue
            key = entry.name.lower()
            if key in openssl_meta:
                all_consumers[f"{label}/{entry.name}"] = openssl_meta[key]
            else:
                all_consumers[f"{label}/{entry.name}"] = _read_pe_metadata(
                    entry, with_import_symbols=True
                )

        for consumer_label, path in sorted((consumer_files or {}).items()):
            path = Path(path)
            if _is_link_or_junction(path) or not path.is_file():
                raise ValueError(f"{consumer_label}: expected regular consumer binary: {path}")
            all_consumers[consumer_label] = _read_pe_metadata(path, with_import_symbols=True)

        for consumer_label, meta in sorted((extra_consumers or {}).items()):
            all_consumers[consumer_label] = meta

        missing_consumer_syms = []
        for consumer_label, meta in sorted(all_consumers.items()):
            imp_errors = meta.get("import_symbol_errors") or {}
            imp_syms = meta.get("import_symbols") or {}
            imp_ords = meta.get("import_ordinals") or {}
            imported_set = {d.lower() for d in (meta.get("imports") or [])} | {
                d.lower() for d in (meta.get("delay_imports") or [])
            }
            for dll_name in OPENSSL_DLLS:
                dll_key = dll_name.lower()
                if dll_key in imp_errors:
                    raise ValueError(
                        f"{consumer_label} -> {dll_name}: unresolvable import table: "
                        + "; ".join(imp_errors[dll_key])
                    )
                needed_syms = imp_syms.get(dll_key) or ()
                needed_ords = imp_ords.get(dll_key) or ()
                if dll_key in imported_set and not needed_syms and not needed_ords:
                    raise ValueError(
                        f"{consumer_label} imports {dll_name} but parsed zero symbols/ordinals (fail-closed)"
                    )
                if not needed_syms and not needed_ords:
                    continue
                available_names = openssl_meta[dll_key].get("exports") or {}
                available_ords = openssl_meta[dll_key].get("export_ordinals") or {}
                absent = [sym for sym in needed_syms if sym not in available_names]
                absent.extend(f"#{ord_num}" for ord_num in needed_ords if ord_num not in available_ords)
                if absent:
                    missing_consumer_syms.append(
                        f"{consumer_label} -> {dll_name}: {', '.join(absent[:8])}"
                    )
                    continue
                for sym in needed_syms:
                    _verify_pe_export_resolvable(
                        host_dir,
                        dll_cache,
                        dll_key,
                        "name",
                        sym,
                        f"{consumer_label} -> {dll_name}",
                        label,
                        require_executable=False,
                    )
                for ord_num in needed_ords:
                    _verify_pe_export_resolvable(
                        host_dir,
                        dll_cache,
                        dll_key,
                        "ordinal",
                        ord_num,
                        f"{consumer_label} -> {dll_name}",
                        label,
                        require_executable=False,
                    )
        if missing_consumer_syms:
            raise ValueError(
                f"{label} OpenSSL exports do not satisfy consumer imports: "
                + "; ".join(missing_consumer_syms)
            )
    except ValueError as exc:
        raise SystemExit(f"OpenSSL runtime gate failed: {exc}") from exc
    return crypto_ver


def check_forbidden_module_openssl_members(members, context="KeelBaseServer.7z"):
    """Fail closed if any KeelHost module directory carries duplicate/stray libcrypto-3-x64.dll
    or libssl-3-x64.dll outside the two explicitly gated exceptions:
      1. Host/modules/KeelBase/guarded/release/ (self-contained protected worker payload, must
         match Host/ OpenSSL 4-part version >= 3.5.6);
      2. Host/modules/WinPy313/python/DLLs/ (optional paired x64 OpenSSL carried by a WinPython
         --python-dir, independently verified >= 3.5.6 with all WinPy313 PE consumers).
    """
    allowed_paths = {
        f"{GUARD_PREFIX.lower()}{dll}" for dll in OPENSSL_DLLS
    } | {
        f"host/modules/winpy313/python/dlls/{dll}" for dll in OPENSSL_DLLS
    }
    openssl_lower = {dll.lower() for dll in OPENSSL_DLLS}
    bad = []
    for member in members:
        norm = member.replace("\\", "/").lower()
        if not norm.startswith("host/modules/"):
            continue
        basename = norm.rsplit("/", 1)[-1]
        if basename in openssl_lower and norm not in allowed_paths:
            bad.append(member)
    if bad:
        raise SystemExit(
            f"{context}: duplicate or stray OpenSSL DLL(s) under Host/modules/: {sorted(set(bad))}"
        )


def _collect_staged_winpy_openssl_consumers(stage_root):
    """Fail-closed scan of ALL regular EXE/DLL/PYD binaries under staged WinPy313/python/.

    - Binaries importing libcrypto-3-x64.dll / libssl-3-x64.dll (WinPython naming) are collected
      and returned for validation against Host/'s paired x64 OpenSSL (and against WinPy313/DLLs
      when WinPython also bundles paired x64 OpenSSL there).
    - Binaries importing stock python.org libcrypto-3.dll / libssl-3.dll (no '-x64' suffix) are
      validated directly against sibling DLLs under Host/modules/WinPy313/python/DLLs/.
    - Unrelated binaries (or non-OpenSSL-3-named libraries such as libcrypto-1_1-x64.dll or
      delvewheel hash-mangled libraries) are ignored once parsed cleanly.
    """
    python_home = Path(stage_root) / "KeelSim" / "Host" / "modules" / "WinPy313" / "python"
    entries = _walk_directory_fail_closed(python_home, context="KeelSim/WinPy313/python")
    if not entries:
        return {}

    host_consumers = {}
    dlls_dir = python_home / "DLLs"
    stock_cache = {}
    for path in entries:
        if path.suffix.lower() not in (".exe", ".dll", ".pyd"):
            continue
        if not path.is_file():
            continue
        rel = path.relative_to(python_home).as_posix()
        label = f"KeelSim/WinPy313/python/{rel}"
        try:
            meta = _read_pe_metadata(path, with_import_symbols=True)
        except ValueError as exc:
            raise SystemExit(f"OpenSSL runtime gate failed: cannot parse {path}: {exc}") from exc

        imported = {d.lower() for d in (meta.get("imports") or [])} | {
            d.lower() for d in (meta.get("delay_imports") or [])
        }
        uses_x64 = any(t in imported for t in OPENSSL_X64_DLLS)
        uses_stock = any(t in imported for t in OPENSSL_STOCK_PYTHON_DLLS)
        if uses_x64 or uses_stock or rel.lower() in WINPY313_CORE_OPENSSL_PYDS:
            if meta["machine"] != PE_MACHINE_AMD64 or meta.get("magic") != PE_MAGIC_PE32_PLUS:
                raise SystemExit(
                    f"OpenSSL runtime gate failed: {path} is not AMD64 PE32+"
                )
        if uses_x64:
            host_consumers[label] = meta
        if uses_stock:
            imp_syms = meta.get("import_symbols") or {}
            imp_ords = meta.get("import_ordinals") or {}
            imp_errs = meta.get("import_symbol_errors") or {}
            for stock_dll in sorted(OPENSSL_STOCK_PYTHON_DLLS):
                if stock_dll not in imported:
                    continue
                if stock_dll in imp_errs:
                    raise SystemExit(
                        f"OpenSSL runtime gate failed: {label} -> {stock_dll}: {'; '.join(imp_errs[stock_dll])}"
                    )
                needed_syms = imp_syms.get(stock_dll) or ()
                needed_ords = imp_ords.get(stock_dll) or ()
                if not needed_syms and not needed_ords:
                    raise SystemExit(
                        f"OpenSSL runtime gate failed: {label} imports {stock_dll} "
                        "but parsed zero symbols/ordinals (fail-closed)"
                    )
                try:
                    stock_meta = _load_same_dir_export_dll(dlls_dir, stock_cache, stock_dll, "WinPy313/DLLs")
                except ValueError as exc:
                    raise SystemExit(f"OpenSSL runtime gate failed: {exc}") from exc
                if stock_meta is None:
                    raise SystemExit(
                        f"OpenSSL runtime gate failed: {label} imports {stock_dll}, missing in {dlls_dir}"
                    )
                for sym in needed_syms:
                    try:
                        _verify_pe_export_resolvable(
                            dlls_dir, stock_cache, stock_dll, "name", sym, f"{label} -> {stock_dll}", "WinPy313/DLLs"
                        )
                    except ValueError as exc:
                        raise SystemExit(f"OpenSSL runtime gate failed: {exc}") from exc
                for ord_num in needed_ords:
                    try:
                        _verify_pe_export_resolvable(
                            dlls_dir, stock_cache, stock_dll, "ordinal", ord_num, f"{label} -> {stock_dll}", "WinPy313/DLLs"
                        )
                    except ValueError as exc:
                        raise SystemExit(f"OpenSSL runtime gate failed: {exc}") from exc
    return host_consumers


def verify_staged_openssl_runtime(components, stage_root=STAGE_ROOT):
    """Enforce fail-closed OpenSSL 3.5.6+ paired version, export, consumer-symbol, and
    no-duplicate-module-DLL checks across staged components."""
    stage_root = Path(stage_root)
    for component in components:
        check_forbidden_module_openssl_members(component.files.keys(), context=component.archive)
        # Also scan actual staged Host/modules/ trees on disk with fail-closed error handling.
        comp_root = stage_root / Path(component.archive).stem
        mod_root = comp_root / "Host" / "modules"
        disk_entries = _walk_directory_fail_closed(mod_root, context=f"{component.archive} (staged disk)")
        if disk_entries:
            disk_members = [path.relative_to(comp_root).as_posix() for path in disk_entries]
            check_forbidden_module_openssl_members(disk_members, context=f"{component.archive} (staged disk)")

    host_dir = stage_root / "KeelBaseServer" / "Host"
    module_consumers = {}
    for component in components:
        root = stage_root / Path(component.archive).stem
        for member in component.files:
            norm = member.replace("\\", "/")
            lower = norm.lower()
            if not lower.startswith("host/modules/"):
                continue
            if lower.startswith(GUARD_PREFIX.lower()) or lower.startswith("host/modules/winpy313/"):
                continue
            path = root / PureWindowsPath(member)
            if path.suffix.lower() in (".exe", ".dll"):
                module_consumers[f"{Path(component.archive).stem}/{norm}"] = path

    winpy_consumers = _collect_staged_winpy_openssl_consumers(stage_root)
    host_ver = verify_openssl_dir_runtime(
        host_dir,
        label="KeelBaseServer/Host",
        extra_consumers=winpy_consumers,
        consumer_files=module_consumers,
    )

    winpy_dlls_dir = stage_root / "KeelSim" / "Host" / "modules" / "WinPy313" / "python" / "DLLs"
    winpy_dlls_entries = _walk_directory_fail_closed(
        winpy_dlls_dir, context="KeelSim/Host/modules/WinPy313/python/DLLs"
    )
    if any(
        entry.parent == winpy_dlls_dir and entry.name.lower() in OPENSSL_X64_DLLS
        for entry in winpy_dlls_entries
    ):
        verify_openssl_dir_runtime(
            winpy_dlls_dir,
            label="KeelSim/Host/modules/WinPy313/python/DLLs",
            extra_consumers=winpy_consumers,
        )

    guard_dir = stage_root / "KeelBaseServer" / PureWindowsPath(GUARD_PREFIX)
    if guard_dir.is_dir():
        guard_ver = verify_openssl_dir_runtime(
            guard_dir,
            label=f"KeelBaseServer/{GUARD_PREFIX.rstrip('/')}",
        )
        if guard_ver != host_ver:
            raise SystemExit(
                f"OpenSSL runtime gate failed: protected worker OpenSSL version "
                f"{_format_pe_version(guard_ver)} does not match Host/ version "
                f"{_format_pe_version(host_ver)}"
            )
    print(f"OpenSSL runtime gate passed (libcrypto/libssl = {_format_pe_version(host_ver)}, >= 3.5.6)")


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
        check_forbidden_module_openssl_members(members, context=str(archive_path))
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
    openssl_sources = resolve_openssl_runtime_sources(args.host_dir, release_dir=host_libs)
    host_input = build_dir / "host-input"
    (host_input / "modules/KeelBase").mkdir(parents=True)
    shutil.copy2(module_xml, host_input / "modules/KeelBase/module.xml")
    for name in ("KeelHost.exe", *GUARD_DEPENDENCIES):
        if name in GUARD_CRT_DEPENDENCIES:
            source = crt_dir / name
        elif name.lower() in openssl_sources:
            source = openssl_sources[name.lower()]
        else:
            source = args.host_dir / name
        if not _is_regular_file(source):
            raise SystemExit(f"Missing protected worker dependency: {source}")
        shutil.copy2(source, host_input / name)

    protected = build_dir / "protected"
    launcher = tool_dir / GUARD_LAUNCHER
    engine = args.module_dir / "kh_keelbase.dll"
    check_protected_engine_imports(engine, host_input, crt_dlls=crt_dlls)
    verify_openssl_dir_runtime(
        host_input,
        label="protected host-input",
        consumer_files={"modules/KeelBase/kh_keelbase.dll": engine},
    )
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
    host_dir, release_dir = validate_openssl_source_dirs(
        args.host_dir, release_dir=getattr(args, "guard_host_lib_dir", None)
    )
    module_dir, kbase_bin = args.module_dir, args.kbase_bin
    openssl_sources = resolve_openssl_runtime_sources(host_dir, release_dir=release_dir)
    common = {
        "Redist/vc_redist.x64.exe": args.vc_redist,
        "Uninstall/UnInstall.exe": OUTPUT_DIR / "UnInstall.exe",
    }
    opc = {
        "Redist/opc/GBDA_Install_Prereq_x64.msi": args.opc_dir / "GBDA_Install_Prereq_x64.msi",
        "Redist/opc/GBDA_Install_Prereq_x86.msi": args.opc_dir / "GBDA_Install_Prereq_x86.msi",
    }
    server = {
        f"Host/{name}": (
            openssl_sources[name.lower()] if name.lower() in openssl_sources else host_dir / name
        )
        for name in HOST_FILES
    }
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
    check_forbidden_module_openssl_members(server.keys(), context=SERVER_ARCHIVE_NAME)
    tools = {"Tools/kbased.exe": kbase_bin / "kbased.exe"}
    kbasecli = args.kbasecli or kbase_bin / "kbasecli.exe"
    if kbasecli.is_file():
        tools["Tools/kbasecli.exe"] = kbasecli
    else:
        print(f"Note: {kbasecli} not found, KeelBaseTools.7z carries kbased.exe only "
              "(pass --kbasecli, or build kbasecli in kbase.sln, to add it)")
    # kh_keelsim.dll imports zlib1.dll (vcpkg, dynamic); the KeelSim module build puts it in
    # modules\KeelSim\ (KeelHostModuleFiles), and the import check below needs it there.
    # OpenSSL x64 DLLs (libcrypto-3-x64.dll / libssl-3-x64.dll) live in Host/, with only two
    # explicitly gated module exceptions: Host/modules/KeelBase/guarded/release/ (protected worker)
    # and Host/modules/WinPy313/python/DLLs/ (optional paired WinPython x64 OpenSSL, verified
    # independently in verify_staged_openssl_runtime()). Stock python.org KeelSim Python uses
    # suffix-free libcrypto-3.dll / libssl-3.dll under Host/modules/WinPy313/python/DLLs/.
    sim = collect_module_files(args.keelsim_dir, "KeelSim", "keelsim_pyhost.exe", "zlib1.dll")
    sim.update(collect_python_files(args.python_dir))
    check_forbidden_module_openssl_members(sim.keys(), context="KeelSim.7z")
    trace = collect_module_files(args.keeltrace_dir, "KeelTrace")
    check_forbidden_module_openssl_members(trace.keys(), context="KeelTrace.7z")
    return [
        Component("Common.7z", 150, common),
        Component("OpcCore.7z", 151, opc),
        Component("KeelBaseServer.7z", 160, server),
        Component("KeelBaseTools.7z", 161, tools),
        Component("KeelSim.7z", 162, sim),
        Component("KeelTrace.7z", 163, trace),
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
        all_entries = {path.replace("\\", "/").lower() for path, _ in entries
                       if path != str(temporary)}
        try:
            check_forbidden_module_openssl_members(all_entries, context=component.archive)
            if component.archive == SERVER_ARCHIVE_NAME:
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

    def abspath_opt(path):
        return _abspath_no_deref(path) if path is not None else None

    args.workspace = abspath_opt(args.workspace)
    args.host_dir = abspath_opt(args.host_dir)
    args.module_dir = abspath_opt(args.module_dir)
    args.keelsim_dir = abspath_opt(args.keelsim_dir)
    args.keeltrace_dir = abspath_opt(args.keeltrace_dir)
    args.python_dir = resolve_opt(args.python_dir)
    args.kbase_bin = resolve_opt(args.kbase_bin)
    args.kbasecli = resolve_opt(args.kbasecli)
    args.deck_dir = resolve_opt(args.deck_dir)
    args.host_config = resolve_opt(args.host_config)
    args.opc_dir = resolve_opt(args.opc_dir)
    args.vc_redist = resolve_opt(args.vc_redist)
    args.output_dir = resolve_opt(args.output_dir)
    args.guard_root_der = resolve_opt(args.guard_root_der)
    args.guard_host_lib_dir = abspath_opt(args.guard_host_lib_dir)
    args.guard_lock_build = resolve_opt(args.guard_lock_build)
    args.guard_vcpkg_root = resolve_opt(args.guard_vcpkg_root)
    if args.guard_verify_dir is None and os.environ.get("KEELBASE_PACKAGE_VERIFY_DIR"):
        args.guard_verify_dir = Path(os.environ["KEELBASE_PACKAGE_VERIFY_DIR"])
    args.guard_verify_dir = resolve_opt(args.guard_verify_dir)

    if args.guard_host_lib_dir is not None and _is_link_or_junction(args.guard_host_lib_dir):
        raise SystemExit(
            f"KeelHost Release: symlink/junction is not allowed for OpenSSL lookup: {args.guard_host_lib_dir}"
        )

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
    args.host_dir = _abspath_no_deref(args.host_dir or ws / "hosts" / "KeelHost" / "bin" / "x64" / "KeelHost")
    validate_openssl_source_dirs(args.host_dir, release_dir=args.guard_host_lib_dir)
    args.module_dir = _abspath_no_deref(args.module_dir or args.host_dir / "modules" / "KeelBase")
    args.keelsim_dir = _abspath_no_deref(args.keelsim_dir or args.host_dir / "modules" / "KeelSim")
    args.keeltrace_dir = _abspath_no_deref(args.keeltrace_dir or args.host_dir / "modules" / "KeelTrace")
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
    validate_openssl_source_dirs(args.host_dir, release_dir=args.guard_host_lib_dir)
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
            verify_staged_openssl_runtime(components, stage_root)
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
