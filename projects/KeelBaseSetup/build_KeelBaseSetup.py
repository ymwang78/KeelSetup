#!/usr/bin/env python3
"""Build the KeelBase Windows installer, KeelBaseSetup_<version>.exe.

Run with Python 3.13 on the build machine, after KeelHost and its KeelBase, KeelSim and KeelTrace
modules (KeelHost.sln, Release) and the KeelBase tools (kbase.sln, Release) have been built:

    python build_KeelBaseSetup.py --version 3.26.11.12 --guard-root-der <local-root.der>

Steps:
  1. MSBuild the uninstaller (UnInstall.exe goes into the required Common.7z).
  2. Stage every component archive under bin/stage/<archive>/, with the paths it gets under the
     install path, from the KeelHost and KeelBase build outputs (see collect_components()).
  3. Check the staged binaries and their imports, verify each module.xml, and use
     `KeelHost.exe module check` to load all packaged modules and resolve the KeelBase instance.
  4. Pack each component into Install/res/<archive>.7z and check the archive's members.
  5. Write the version (and the bundled vc_redist's) into Install.lua and the .rc files, MSBuild the
     installer, put the sources back, and copy Install.exe to KeelBaseSetup_<version>.exe.

The archives, the staging directory and the installer are build outputs (ignored by git).
"""

import argparse
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path, PureWindowsPath
from xml.etree import ElementTree

SETUP_ROOT = Path(__file__).resolve().parent
INSTALL_DIR = SETUP_ROOT / "Install"
UNINSTALL_DIR = SETUP_ROOT / "UnInstall"
RES_DIR = INSTALL_DIR / "res"
STAGE_ROOT = SETUP_ROOT / "bin" / "stage"
OUTPUT_DIR = SETUP_ROOT / "bin" / "x64" / "Release"
SLN_FILE = SETUP_ROOT / "KeelBaseSetup.sln"
INSTALL_LUA = INSTALL_DIR / "Install.lua"
INSTALL_RC = INSTALL_DIR / "Install.rc"
UNINSTALL_RC = UNINSTALL_DIR / "UnInstall.rc"
RESOURCE_H = INSTALL_DIR / "resource.h"
FRAGMENT_TEMPLATE = SETUP_ROOT / "dist" / "020-kbase.xml.template"
KBASE_PORTS_TEMPLATE = SETUP_ROOT / "dist" / "kbase_server.json.template"
HOST_CONFIG_SEED = SETUP_ROOT / "dist" / "keelhost.xml"
DECK_BRANDING = SETUP_ROOT / "dist" / "branding-keelbase.ini"
DECK_PLUGINS = ("KeelBasePlugin.dll", "KeelSimPlugin.dll", "KeelTracePlugin.dll")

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
# import check below fails the build when this list misses a DLL. KeelBase's KeelHost is new, so
# it carries only the new name, KeelHost.exe, not the HostVM.exe copy older sites still start.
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

# DLLs the VC++ runtime component (vc_redist.x64.exe) installs into System32.
VC_RUNTIME_DLLS = re.compile(r"^(msvcp140(_\d+|_atomic_wait|_codecvt_ids)?|vcruntime140(_1|_threads)?|concrt140|vccorlib140|vcomp140)\.dll$", re.I)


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
    result = subprocess.run([str(vswhere), "-latest", "-products", "*", "-requires", "Microsoft.Component.MSBuild",
                             "-property", "installationPath"], capture_output=True, text=True)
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


def protect_keelbase(args, msbuild_exe, build_dir):
    """Build the online launcher and activation module and stage just the runtime payload."""
    tools = args.workspace / "modules" / "KeelBase" / "tools" / "keelbase_guard"
    project = tools / "KeelBaseGuard.vcxproj"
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
    key_tool = [node, str(tools / "pack-online.cjs"), str(args.guard_root_der)]
    publisher = subprocess.run([*key_tool, "--print-release-public"], text=True,
                               stdout=subprocess.PIPE, check=True).stdout.strip()
    if not re.fullmatch(r"04[0-9a-f]{128}", publisher):
        raise SystemExit("Invalid public key for the protected release publisher")
    host_libs = args.guard_host_lib_dir or args.host_dir.parent / "Release"
    tool_dir = build_dir / "tools"
    for kind in ("Launcher", "Activation"):
        command = [
            str(msbuild_exe), str(project), "/p:Configuration=Release", "/p:Platform=x64",
            f"/p:GuardTarget={kind}", f"/p:KeelBaseGuardVersion={version}",
            f"/p:KeelHostBuild={host_libs}", f"/p:OutDir={tool_dir}/",
            f"/p:IntDir={build_dir / kind}/", "/m", "/nologo", "/v:minimal",
        ]
        if kind == "Launcher":
            command.append(f"/p:KeelBaseGuardPublisherPublic={publisher}")
        if args.platform_toolset:
            command.append(f"/p:PlatformToolset={args.platform_toolset}")
        if args.guard_lock_build:
            command.append(f"/p:LibLockBuild={args.guard_lock_build}")
        if args.guard_vcpkg_root:
            command.append(f"/p:GuardVcpkgRoot={args.guard_vcpkg_root}")
        subprocess.run(command, check=True)

    crt_dirs = sorted((args.vc_redist.parent / "x64").glob("Microsoft.VC*.CRT"))
    if not crt_dirs:
        raise SystemExit("Cannot find the x64 app-local VC runtime beside vc_redist.x64.exe")
    host_input = build_dir / "host-input"
    (host_input / "modules/KeelBase").mkdir(parents=True)
    shutil.copy2(module_xml, host_input / "modules/KeelBase/module.xml")
    for name in ("KeelHost.exe", *GUARD_DEPENDENCIES):
        source = (crt_dirs[-1] if name in GUARD_CRT_DEPENDENCIES else args.host_dir) / name
        shutil.copy2(source, host_input / name)

    protected = build_dir / "protected"
    launcher = tool_dir / GUARD_LAUNCHER
    engine = args.module_dir / "kh_keelbase.dll"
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
    return files


def check_guard_gate():
    with tempfile.TemporaryDirectory(prefix="keelbase-unlicensed-") as empty:
        launcher = STAGE_ROOT / "KeelBaseServer" / GUARD_PREFIX / GUARD_LAUNCHER
        result = subprocess.run([str(launcher), "check", empty], capture_output=True,
                                text=True, timeout=45)
        if (result.returncode != 3 or "Worker created: 0" not in result.stderr
                or "cannot read kbase.dongle" not in result.stderr):
            raise SystemExit(f"Protected KeelBase did not reject the empty license directory:\n"
                             f"{result.stdout}{result.stderr}")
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
    tools = {"Tools/kbased.exe": kbase_bin / "kbased.exe"}
    kbasecli = args.kbasecli or kbase_bin / "kbasecli.exe"
    if kbasecli.is_file():
        tools["Tools/kbasecli.exe"] = kbasecli
    else:
        print(f"Note: {kbasecli} not found, KeelBaseTools.7z carries kbased.exe only "
              "(pass --kbasecli, or build kbasecli in kbase.sln, to add it)")
    sim = collect_module_files(args.keelsim_dir, "KeelSim", "keelsim_pyhost.exe")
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


def stage(components):
    if STAGE_ROOT.exists():
        shutil.rmtree(STAGE_ROOT)
    for component in components:
        root = STAGE_ROOT / Path(component.archive).stem
        for member, source in component.files.items():
            target = root / PureWindowsPath(member)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
    print(f"Staged {sum(len(c.files) for c in components)} files under {STAGE_ROOT}")


def check_imports(components):
    """Every DLL a staged binary imports must be found where Windows will look at run time: the
    binary's own directory, Host/ (the KeelHost process loads the module), Windows, or the VC++
    runtime that Common.7z installs."""
    system_dir = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32"
    host_dir = STAGE_ROOT / "KeelBaseServer" / "Host"
    deck_dir = STAGE_ROOT / "KeelDeck" / "Deck"
    problems = []
    for component in components:
        root = STAGE_ROOT / Path(component.archive).stem
        for member in component.files:
            path = root / PureWindowsPath(member)
            if member == GUARD_PREFIX + GUARD_ENGINE:
                continue  # Verified by the guard packer and its signed payload gate.
            if path.suffix.lower() not in (".exe", ".dll", ".pyd"):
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


def check_module_loads(protected=False):
    """Load the packaged modules and resolve kbase01 without starting the service."""
    check_root = STAGE_ROOT / "_check"
    if check_root.exists():
        shutil.rmtree(check_root)
    shutil.copytree(STAGE_ROOT / "KeelBaseServer", check_root)
    for name in ("KeelSim", "KeelTrace"):
        shutil.copytree(STAGE_ROOT / name, check_root, dirs_exist_ok=True)
    host = check_root / "Host"
    shutil.copy2(host / "keelhost.default.xml", host / "keelhost.xml")
    shutil.copy2(host / "keelhost.d" / "020-kbase.xml.template", host / "keelhost.d" / "020-kbase.xml")
    result = subprocess.run([str(host / "KeelHost.exe"), "module", "check"], cwd=host, capture_output=True,
                            text=True, timeout=120)
    print(result.stdout.strip())
    modules = ("KeelBase", "KeelSim", "KeelTrace")
    if (result.returncode != 0
            or not all(re.search(rf"^ok\s+{name} ", result.stdout, re.M) for name in modules)
            or not re.search(r"^ok\s+instance kbase01 \(KeelBase\)", result.stdout, re.M)):
        raise SystemExit(f"KeelHost.exe module check failed (exit {result.returncode}):\n{result.stdout}{result.stderr}")
    if protected:
        result = subprocess.run([str(host / "KeelHost.exe"), "module", "info", "KeelBase"],
                                cwd=host, capture_output=True, text=True, timeout=30)
        selector = f"worker_launcher: guarded/release/{GUARD_LAUNCHER}"
        if result.returncode != 0 or selector not in result.stdout.splitlines():
            raise SystemExit("KeelHost was built without the KeelBase guarded worker launcher")
    shutil.rmtree(check_root)


def pack(components, seven_zip):
    RES_DIR.mkdir(parents=True, exist_ok=True)
    for component in components:
        root = STAGE_ROOT / Path(component.archive).stem
        target = RES_DIR / component.archive
        temporary = target.with_suffix(".7z.tmp")
        if temporary.exists():
            temporary.unlink()
        members = sorted({PureWindowsPath(m).parts[0] for m in component.files})
        subprocess.run([str(seven_zip), "a", *SEVEN_ZIP_ARGS, str(temporary), *members],
                       cwd=root, check=True, stdout=subprocess.DEVNULL)
        listing = subprocess.run([str(seven_zip), "l", "-slt", str(temporary)], capture_output=True,
                                 text=True, check=True).stdout
        entries = re.findall(r"^Path = (.+)$\n(?:.+\n)*?^Attributes = (\S*)", listing, re.M)
        files = {path.replace("\\", "/").lower() for path, attributes in entries
                 if path != str(temporary) and not attributes.startswith("D")}
        expected = {m.lower() for m in component.files}
        if files != expected:
            temporary.unlink()
            raise SystemExit(f"{component.archive}: members {sorted(files)} differ from {sorted(expected)}")
        os.replace(temporary, target)
        print(f"Packed {target.name}: {len(files)} files, {target.stat().st_size // 1024} KiB")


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


def current_version():
    match = re.search(r'^local _VERSION = "([^"]*)"', INSTALL_LUA.read_text(encoding="utf-8"), re.M)
    return match.group(1) if match else None


def parse_args():
    workspace = find_workspace(SETUP_ROOT)
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", help="release version a.b.c.d (default: the one in Install.lua)")
    parser.add_argument("--workspace", type=Path, default=workspace, help="the cxxproj workspace (default: found above this script)")
    parser.add_argument("--host-dir", type=Path, help="KeelHost Release output (default: <workspace>/hosts/KeelHost/bin/x64/HostVM)")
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
    args = parser.parse_args()
    if args.guard_root_der is not None:
        if args.workspace is None:
            parser.error("protected packaging requires --workspace")
        args.guard_root_der = args.guard_root_der.resolve()
        if not args.guard_root_der.is_file():
            parser.error("the authorized --guard-root-der input does not exist")

    if args.workspace is None and not all((args.host_dir, args.kbase_bin, args.opc_dir, args.deck_dir)):
        parser.error("cannot find the cxxproj workspace above this script; pass --workspace")
    ws = args.workspace
    args.host_dir = args.host_dir or ws / "hosts" / "KeelHost" / "bin" / "x64" / "HostVM"
    args.module_dir = args.module_dir or args.host_dir / "modules" / "KeelBase"
    args.keelsim_dir = args.keelsim_dir or args.host_dir / "modules" / "KeelSim"
    args.keeltrace_dir = args.keeltrace_dir or args.host_dir / "modules" / "KeelTrace"
    args.kbase_bin = args.kbase_bin or ws / "modules" / "KeelBase" / "bin" / "x64" / "Release"
    args.deck_dir = args.deck_dir or ws / "apps" / "KeelDeck" / "dist" / "package" / "KeelBase"
    args.opc_dir = args.opc_dir or ws / "apps" / "KeelDeck" / "bin" / "x64" / "Common" / "opc"
    args.vc_redist = args.vc_redist or find_vc_redist()
    if args.vc_redist is None:
        parser.error("cannot find vc_redist.x64.exe in Visual Studio; pass --vc-redist")
    args.version = args.version or current_version()
    if not re.fullmatch(r"\d+\.\d+\.\d+\.\d+", args.version or "") or any(int(x) > 65535 for x in args.version.split(".")):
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
    print(f"KeelBaseSetup {args.version}: KeelHost {args.host_dir}, KeelBase {args.kbase_bin}, "
          f"vc_redist {vc_redist_version}")

    print("\n== 1. Uninstaller")
    originals = write_versions(args.version, vc_redist_version)
    try:
        msbuild(msbuild_exe, r"src\UnInstall", args.platform_toolset)

        print("\n== 2. Stage")
        check_module_xml(args.module_dir / "module.xml", "KeelBase")
        check_module_xml(args.keelsim_dir / "module.xml", "KeelSim")
        check_module_xml(args.keeltrace_dir / "module.xml", "KeelTrace")
        protected = args.guard_root_der is not None
        with tempfile.TemporaryDirectory(prefix="keelbase-guard-") as work:
            files = protect_keelbase(args, msbuild_exe, Path(work)) if protected else None
            components = collect_components(args, files)
            check_package_definitions(components)
            check_sources(components)
            stage(components)

        print("\n== 3. Check")
        check_imports(components)
        check_module_loads(protected)
        if protected:
            check_guard_gate()

        print("\n== 4. Pack")
        pack(components, seven_zip)
        if args.stage_only:
            return

        print("\n== 5. Installer")
        msbuild(msbuild_exe, "Build", args.platform_toolset)
    finally:
        restore_sources(originals)

    installer = OUTPUT_DIR / "Install.exe"
    if file_version(installer) != args.version:
        raise SystemExit(f"{installer} has version {file_version(installer)}, expected {args.version}")
    args.output_dir.mkdir(parents=True, exist_ok=True)
    suffix = "-dev" if args.development_no_guard else ""
    target = args.output_dir / f"KeelBaseSetup_{args.version}{suffix}.exe"
    shutil.copy2(installer, target)
    print(f"\n=> {target} ({target.stat().st_size // (1024 * 1024)} MiB)")


if __name__ == "__main__":
    main()
