#!/usr/bin/env python3
"""Unit tests for projects/KeelBaseSetup/build_KeelBaseSetup.py."""

import configparser
import hashlib
import importlib.util
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock


REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "projects" / "KeelBaseSetup" / "build_KeelBaseSetup.py"


def load_builder_module():
    spec = importlib.util.spec_from_file_location("build_KeelBaseSetup", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


builder = load_builder_module()


def build_minimal_pe64(normal_imports=(), delay_imports=()):
    """Create a minimal valid PE32+ image with real normal and delay-load import tables."""
    pe_offset = 0x80
    optional_size = 240
    sec_va = 0x1000
    sec_raw = 0x200

    rdata = bytearray()

    def alloc(data):
        rva = sec_va + len(rdata)
        rdata.extend(data)
        return rva

    normal_rva = 0
    if normal_imports:
        desc_offset = len(rdata)
        normal_rva = sec_va + desc_offset
        rdata.extend(b"\0" * (20 * (len(normal_imports) + 1)))
        for idx, dll in enumerate(normal_imports):
            name_rva = alloc(dll.encode("ascii") + b"\0")
            struct.pack_into("<I", rdata, desc_offset + idx * 20 + 12, name_rva)

    delay_rva = 0
    if delay_imports:
        desc_offset = len(rdata)
        delay_rva = sec_va + desc_offset
        rdata.extend(b"\0" * (32 * (len(delay_imports) + 1)))
        for idx, dll in enumerate(delay_imports):
            name_rva = alloc(dll.encode("ascii") + b"\0")
            struct.pack_into("<I", rdata, desc_offset + idx * 32 + 4, name_rva)

    sec_size = max(0x200, ((len(rdata) + 0x1FF) // 0x200) * 0x200)
    rdata.extend(b"\0" * (sec_size - len(rdata)))

    image = bytearray(sec_raw + sec_size)
    image[0:2] = b"MZ"
    struct.pack_into("<I", image, 0x3C, pe_offset)
    image[pe_offset:pe_offset + 4] = b"PE\0\0"
    struct.pack_into("<H", image, pe_offset + 6, 1)  # NumberOfSections
    struct.pack_into("<H", image, pe_offset + 20, optional_size)  # SizeOfOptionalHeader

    optional = pe_offset + 24
    struct.pack_into("<H", image, optional, 0x20B)  # PE32+
    directories = optional + 112
    if normal_rva:
        struct.pack_into("<II", image, directories + 8 * 1, normal_rva, 20 * (len(normal_imports) + 1))
    if delay_rva:
        struct.pack_into("<II", image, directories + 8 * 13, delay_rva, 32 * (len(delay_imports) + 1))

    sec_hdr = optional + optional_size
    image[sec_hdr:sec_hdr + 8] = b".rdata\0\0"
    struct.pack_into("<IIII", image, sec_hdr + 8, sec_size, sec_va, sec_size, sec_raw)
    image[sec_raw:sec_raw + sec_size] = rdata
    return bytes(image)


class ParseArgsTest(unittest.TestCase):
    def test_resolves_relative_guard_overrides_against_cwd(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-args-") as tmp:
            root = Path(tmp).resolve()
            ws = root / "ws"
            host_dir = root / "rel_host"
            host_libs = root / "rel_host_libs"
            lock_build = root / "rel_lock"
            vcpkg = root / "rel_vcpkg"
            for d in (ws, host_dir, host_libs, lock_build, vcpkg):
                d.mkdir(parents=True)
            root_der = root / "keys" / "online-root.der"
            root_der.parent.mkdir(parents=True)
            root_der.write_bytes(b"\x30\x00")
            vc_redist = root / "vc_redist.x64.exe"
            vc_redist.write_bytes(b"MZ")

            old_cwd = Path.cwd()
            try:
                os.chdir(root)
                args = builder.parse_args([
                    "--version", "3.26.11.12",
                    "--workspace", "ws",
                    "--host-dir", "rel_host",
                    "--vc-redist", "vc_redist.x64.exe",
                    "--guard-root-der", "keys/online-root.der",
                    "--guard-host-lib-dir", "rel_host_libs",
                    "--guard-lock-build", "rel_lock",
                    "--guard-vcpkg-root", "rel_vcpkg",
                ])
            finally:
                os.chdir(old_cwd)

            self.assertEqual(args.workspace, ws)
            self.assertEqual(args.host_dir, host_dir)
            self.assertEqual(args.guard_root_der, root_der)
            self.assertEqual(args.guard_host_lib_dir, host_libs)
            self.assertEqual(args.guard_lock_build, lock_build)
            self.assertEqual(args.guard_vcpkg_root, vcpkg)
            for p in (args.workspace, args.host_dir, args.module_dir, args.guard_root_der,
                      args.guard_host_lib_dir, args.guard_lock_build, args.guard_vcpkg_root):
                self.assertTrue(p.is_absolute(), f"expected absolute path: {p}")

    def test_resolves_relative_vcpkg_env_vars_with_priority(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-env-") as tmp:
            root = Path(tmp).resolve()
            vcpkg_primary = root / "vcpkg_primary"
            vcpkg_fallback = root / "vcpkg_fallback"
            vcpkg_primary.mkdir()
            vcpkg_fallback.mkdir()
            root_der = root / "root.der"
            root_der.write_bytes(b"\x30\x00")
            vc_redist = root / "vc_redist.x64.exe"
            vc_redist.write_bytes(b"MZ")

            old_cwd = Path.cwd()
            try:
                os.chdir(root)
                with mock.patch.dict(os.environ, {"VCPKG_ROOT": "vcpkg_primary", "VcpkgRoot": "vcpkg_fallback"}, clear=False):
                    args = builder.parse_args([
                        "--workspace", str(root),
                        "--vc-redist", "vc_redist.x64.exe",
                        "--guard-root-der", "root.der",
                    ])
                self.assertEqual(args.guard_vcpkg_root, vcpkg_primary)
                self.assertIsNone(args.version)

                env_patch = {"VCPKG_ROOT": "", "VcpkgRoot": "vcpkg_fallback"}
                with mock.patch.dict(os.environ, env_patch, clear=False):
                    args2 = builder.parse_args([
                        "--workspace", str(root),
                        "--vc-redist", "vc_redist.x64.exe",
                        "--guard-root-der", "root.der",
                    ])
                self.assertEqual(args2.guard_vcpkg_root, vcpkg_fallback)
            finally:
                os.chdir(old_cwd)

    def test_default_host_dir_uses_keelhost_directory(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-hostdir-") as tmp:
            root = Path(tmp).resolve()
            vc_redist = root / "vc_redist.x64.exe"
            vc_redist.write_bytes(b"MZ")
            args = builder.parse_args([
                "--development-no-guard",
                "--workspace", str(root),
                "--vc-redist", str(vc_redist),
            ])
            self.assertEqual(args.host_dir, (root / "hosts" / "KeelHost" / "bin" / "x64" / "KeelHost").resolve())
            self.assertEqual(args.module_dir, (args.host_dir / "modules" / "KeelBase").resolve())

    def test_rejects_missing_guard_override_dir_and_missing_vc_redist_file(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-missing-") as tmp:
            root = Path(tmp).resolve()
            root_der = root / "root.der"
            root_der.write_bytes(b"\x30\x00")
            vc_redist = root / "vc_redist.x64.exe"
            vc_redist.write_bytes(b"MZ")
            missing = root / "no-such-vcpkg"

            old_cwd = Path.cwd()
            try:
                os.chdir(root)
                with self.assertRaises(SystemExit) as ctx:
                    with mock.patch("sys.stderr") as fake_err:
                        builder.parse_args([
                            "--version", "3.26.11.12",
                            "--workspace", str(root),
                            "--vc-redist", "vc_redist.x64.exe",
                            "--guard-root-der", "root.der",
                            "--guard-vcpkg-root", "no-such-vcpkg",
                        ])
                self.assertEqual(ctx.exception.code, 2)
                written = "".join(c.args[0] for c in fake_err.write.call_args_list)
                self.assertIn(str(missing), written)

                missing_vc = root / "missing_vc_redist.x64.exe"
                with self.assertRaises(SystemExit) as ctx2:
                    with mock.patch("sys.stderr") as fake_err2:
                        builder.parse_args([
                            "--development-no-guard",
                            "--workspace", str(root),
                            "--vc-redist", "missing_vc_redist.x64.exe",
                        ])
                self.assertEqual(ctx2.exception.code, 2)
                written2 = "".join(c.args[0] for c in fake_err2.write.call_args_list)
                self.assertIn(str(missing_vc), written2)
            finally:
                os.chdir(old_cwd)


class ValidateGuardInputsTest(unittest.TestCase):
    def _make_valid_guard_workspace(self, root):
        tools = root / "modules" / "KeelBase" / "tools" / "keelbase_guard"
        tools.mkdir(parents=True)
        (tools / "KeelBaseGuard.vcxproj").write_text("<Project/>", encoding="utf-8")
        (tools / "pack-online.cjs").write_text("", encoding="utf-8")

        host_dir = root / "hosts" / "KeelHost" / "bin" / "x64" / "KeelHost"
        host_libs = root / "hosts" / "KeelHost" / "bin" / "x64" / "Release"
        host_dir.mkdir(parents=True)
        host_libs.mkdir(parents=True)
        (host_libs / "zce.lib").write_bytes(b"lib")

        lock_build = root / "libsrc" / "liblock" / "build"
        lock_build.mkdir(parents=True)
        (lock_build / "klock.lib").write_bytes(b"lib")
        (lock_build / "guardpack_commands.lib").write_bytes(b"lib")

        vcpkg = root / "vcpkg"
        (vcpkg / "installed" / builder.GUARD_VCPKG_TRIPLET).mkdir(parents=True)

        vc_dir = root / "redist"
        crt_dir = vc_dir / "x64" / "Microsoft.VC145.CRT"
        crt_dir.mkdir(parents=True)
        vc_redist = vc_dir / "vc_redist.x64.exe"
        vc_redist.write_bytes(b"MZ")
        for dll in builder.GUARD_CRT_DEPENDENCIES:
            (crt_dir / dll).write_bytes(b"MZ")

        return types.SimpleNamespace(
            workspace=root,
            host_dir=host_dir,
            guard_host_lib_dir=None,
            guard_lock_build=None,
            guard_vcpkg_root=vcpkg,
            vc_redist=vc_redist,
        )

    def test_validates_all_required_guard_libraries_triplet_and_crt(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ginputs-") as tmp:
            root = Path(tmp).resolve()
            args = self._make_valid_guard_workspace(root)
            project, pack_script, host_libs, lock_build, vcpkg_root, crt_dir = (
                builder.validate_guard_inputs(args)
            )
            self.assertTrue(project.is_file())
            self.assertTrue(pack_script.is_file())
            self.assertEqual(host_libs, (root / "hosts/KeelHost/bin/x64/Release").resolve())
            self.assertEqual(lock_build, (root / "libsrc/liblock/build").resolve())
            self.assertEqual(vcpkg_root, (root / "vcpkg").resolve())
            self.assertEqual(crt_dir.name, "Microsoft.VC145.CRT")

            # Missing zce.lib
            (host_libs / "zce.lib").unlink()
            with self.assertRaises(SystemExit) as ctx:
                builder.validate_guard_inputs(args)
            self.assertIn("zce.lib", str(ctx.exception))
            (host_libs / "zce.lib").write_bytes(b"lib")

            # Missing klock.lib
            (lock_build / "klock.lib").unlink()
            with self.assertRaises(SystemExit) as ctx:
                builder.validate_guard_inputs(args)
            self.assertIn("klock.lib", str(ctx.exception))
            (lock_build / "klock.lib").write_bytes(b"lib")

            # Missing guardpack_commands.lib
            (lock_build / "guardpack_commands.lib").unlink()
            with self.assertRaises(SystemExit) as ctx:
                builder.validate_guard_inputs(args)
            self.assertIn("guardpack_commands.lib", str(ctx.exception))
            (lock_build / "guardpack_commands.lib").write_bytes(b"lib")

            # Missing vcpkg triplet directory
            (vcpkg_root / "installed" / builder.GUARD_VCPKG_TRIPLET).rmdir()
            with self.assertRaises(SystemExit) as ctx:
                builder.validate_guard_inputs(args)
            self.assertIn(builder.GUARD_VCPKG_TRIPLET, str(ctx.exception))
            (vcpkg_root / "installed" / builder.GUARD_VCPKG_TRIPLET).mkdir()

            # Missing VCPKG_ROOT completely
            args.guard_vcpkg_root = None
            with mock.patch.dict(os.environ, {"VCPKG_ROOT": "", "VcpkgRoot": ""}, clear=False):
                with self.assertRaises(SystemExit) as ctx:
                    builder.validate_guard_inputs(args)
            self.assertIn("VCPKG_ROOT", str(ctx.exception))


class KeelDeckPayloadTest(unittest.TestCase):
    def test_keeltrend_is_packaged_and_enabled(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            deck_dir = Path(tmpdir)
            plugin = deck_dir / "plugins" / "KeelTrendPlugin.dll"
            plugin.parent.mkdir()
            plugin.touch()

            files = builder.collect_deck_files(deck_dir)
            self.assertEqual(files["Deck/plugins/KeelTrendPlugin.dll"], plugin)

            branding = configparser.ConfigParser()
            self.assertEqual(branding.read(files["Deck/branding.ini"], encoding="utf-8"), [
                str(builder.DECK_BRANDING),
            ])
            enabled = [name.strip() for name in branding["Plugins"]["Enabled"].split(",")]
            self.assertIn("KeelTrendPlugin", enabled)


class StageIsolationTest(unittest.TestCase):
    def test_switching_modes_preserves_other_mode_and_cleans_own_tree(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-stage-") as tmp:
            root = Path(tmp)
            src_a = root / "a.txt"
            src_b = root / "b.txt"
            src_a.write_text("alpha", encoding="utf-8")
            src_b.write_text("beta", encoding="utf-8")

            stage_protected = root / "stage" / "protected"
            stage_dev = root / "stage" / "dev"

            comp_a = [builder.Component("KeelBaseServer.7z", 160, {"Host/a.txt": src_a})]
            comp_b = [builder.Component("KeelBaseServer.7z", 160, {"Host/b.txt": src_b})]

            builder.stage(comp_a, stage_protected)
            builder.stage(comp_b, stage_dev)
            # Both mode trees coexist after switching mode.
            self.assertTrue((stage_protected / "KeelBaseServer" / "Host" / "a.txt").is_file())
            self.assertTrue((stage_dev / "KeelBaseServer" / "Host" / "b.txt").is_file())

            # Re-staging protected removes stale a.txt inside protected but leaves dev intact.
            builder.stage(comp_b, stage_protected)
            self.assertFalse((stage_protected / "KeelBaseServer" / "Host" / "a.txt").exists())
            self.assertTrue((stage_protected / "KeelBaseServer" / "Host" / "b.txt").is_file())
            self.assertTrue((stage_dev / "KeelBaseServer" / "Host" / "b.txt").is_file())


class BuildLockAndDefaultVersionTest(unittest.TestCase):
    def test_cross_process_lock_blocks_concurrent_build(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-lock-") as tmp:
            lock_file = Path(tmp) / "build.lock"
            probe = "\n".join([
                "import importlib.util, pathlib",
                f"spec = importlib.util.spec_from_file_location('b', {str(SCRIPT_PATH)!r})",
                "m = importlib.util.module_from_spec(spec)",
                "spec.loader.exec_module(m)",
                f"with m.build_lock(pathlib.Path({str(lock_file)!r})):",
                "    print('ACQUIRED')",
            ])
            with builder.build_lock(lock_file):
                contended = subprocess.run(
                    [sys.executable, "-B", "-c", probe],
                    capture_output=True, encoding="utf-8", errors="replace", timeout=15,
                )
                self.assertNotEqual(contended.returncode, 0)
                self.assertIn("Another KeelBaseSetup build is already running", contended.stderr)

            released = subprocess.run(
                [sys.executable, "-B", "-c", probe],
                capture_output=True, encoding="utf-8", errors="replace", timeout=15,
            )
            self.assertEqual(released.returncode, 0, released.stderr)
            self.assertIn("ACQUIRED", released.stdout)

    def test_resolve_version_reads_install_lua_lazily_and_rejects_truncated_file(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ver-") as tmp:
            lua = Path(tmp) / "Install.lua"
            lua.write_text('local _VERSION = "3.26.11.12"\n', encoding="utf-8")
            self.assertEqual(builder.resolve_version(None, lua), "3.26.11.12")
            self.assertEqual(builder.resolve_version("3.0.0.9", lua), "3.0.0.9")

            lua.write_text("", encoding="utf-8")
            with self.assertRaises(SystemExit):
                builder.resolve_version(None, lua)


class PublishInstallerTest(unittest.TestCase):
    def test_verifies_unique_temp_file_before_atomic_replace_and_cleans_on_failure(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-pub-") as tmp:
            root = Path(tmp)
            built = root / "Install.exe"
            built.write_bytes(b"installer-bytes-v1")
            out_dir = root / "shared-out"
            target = out_dir / "KeelBaseSetup_3.26.11.12.exe"
            expected_payload = b"7z-server-archive"
            expected_sha = hashlib.sha256(expected_payload).hexdigest()

            seen_version_paths = []
            seen_resource_paths = []

            def fake_version(p):
                seen_version_paths.append(Path(p))
                return "3.26.11.12"

            def fake_read_res(p, res_type, res_id):
                seen_resource_paths.append(Path(p))
                return expected_payload

            with mock.patch.object(builder, "file_version", side_effect=fake_version), \
                 mock.patch.object(builder, "read_pe_resource", side_effect=fake_read_res):
                builder.publish_installer(built, target, "3.26.11.12", expected_sha)

            self.assertTrue(target.is_file())
            self.assertEqual(target.read_bytes(), b"installer-bytes-v1")
            # Verification ran on the unique temp file inside out_dir, not on Install.exe or target.
            self.assertEqual(len(seen_version_paths), 1)
            self.assertEqual(seen_version_paths[0].parent, out_dir)
            self.assertNotEqual(seen_version_paths[0], built)
            self.assertNotEqual(seen_version_paths[0], target)
            self.assertEqual(seen_version_paths[0], seen_resource_paths[0])
            self.assertEqual(list(out_dir.glob("*.tmp")), [])

            # On verification failure, unique temp file is cleaned and existing target is untouched.
            built.write_bytes(b"corrupted-installer")
            with mock.patch.object(builder, "file_version", return_value="3.26.11.12"), \
                 mock.patch.object(builder, "read_pe_resource", return_value=b"wrong-archive"):
                with self.assertRaises(SystemExit):
                    builder.publish_installer(built, target, "3.26.11.12", expected_sha)
            self.assertEqual(target.read_bytes(), b"installer-bytes-v1")
            self.assertEqual(list(out_dir.glob("*.tmp")), [])


class ProtectedEngineImportCheckTest(unittest.TestCase):
    def test_real_pe64_normal_and_delay_imports_and_strict_allowlist(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-imp-") as tmp:
            root = Path(tmp)
            guard_root = root / "host-input"
            guard_root.mkdir()
            (guard_root / "zce.dll").write_bytes(b"")
            (guard_root / "libpq.dll").write_bytes(b"")
            crt_dir = root / "Microsoft.VC145.CRT"
            crt_dir.mkdir()
            for dll in ("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140_atomic_wait.dll"):
                (crt_dir / dll).write_bytes(b"")
            crt_dlls = builder.collect_crt_dll_names(crt_dir)

            # Valid PE64 with normal + delay-loaded imports all satisfied strictly.
            good_engine = root / "kh_keelbase.dll"
            good_engine.write_bytes(build_minimal_pe64(
                normal_imports=["KERNEL32.dll", "zce.dll", "api-ms-win-crt-runtime-l1-1-0.dll",
                                "msvcp140_atomic_wait.dll"],
                delay_imports=["libpq.dll", "CRYPT32.dll"],
            ))
            builder.check_protected_engine_imports(good_engine, guard_root, crt_dlls=crt_dlls)

            # Reject unavailable CRT variant (msvcp140_3.dll is not in crt_dir).
            bad_crt = root / "bad_crt.dll"
            bad_crt.write_bytes(build_minimal_pe64(normal_imports=["KERNEL32.dll", "msvcp140_3.dll"]))
            with self.assertRaises(SystemExit) as ctx:
                builder.check_protected_engine_imports(bad_crt, guard_root, crt_dlls=crt_dlls)
            self.assertIn("msvcp140_3.dll", str(ctx.exception))

            # Reject build-machine-only DLL and ext-ms-* forwarder (even if present in System32).
            bad_sys = root / "bad_sys.dll"
            bad_sys.write_bytes(build_minimal_pe64(
                normal_imports=["KERNEL32.dll", "buildbox_only_driver.dll"],
                delay_imports=["ext-ms-win-custom-l1-1-0.dll"],
            ))
            with self.assertRaises(SystemExit) as ctx:
                builder.check_protected_engine_imports(bad_sys, guard_root, crt_dlls=crt_dlls)
            msg = str(ctx.exception)
            self.assertIn("buildbox_only_driver.dll", msg)
            self.assertIn("ext-ms-win-custom-l1-1-0.dll", msg)

            # Reject well-formed API-set contracts not in the explicit baseline Windows 10+ allowlist
            # (both normal and delay-loaded imports).
            bad_apiset = root / "bad_apiset.dll"
            bad_apiset.write_bytes(build_minimal_pe64(
                normal_imports=["KERNEL32.dll", "api-ms-win-core-apiquery-l2-1-1.dll"],
                delay_imports=["api-ms-win-crt-future-l1-1-0.dll"],
            ))
            with self.assertRaises(SystemExit) as ctx:
                builder.check_protected_engine_imports(bad_apiset, guard_root, crt_dlls=crt_dlls)
            msg2 = str(ctx.exception)
            self.assertIn("api-ms-win-core-apiquery-l2-1-1.dll", msg2)
            self.assertIn("api-ms-win-crt-future-l1-1-0.dll", msg2)

    def test_guarded_staged_binaries_do_not_fallback_to_outer_host_dir(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-no-outer-") as tmp:
            stage_root = Path(tmp)
            server_root = stage_root / "KeelBaseServer"
            outer_host = server_root / "Host"
            guard_dir = server_root / "Host" / "modules" / "KeelBase" / "guarded" / "release"
            outer_host.mkdir(parents=True)
            guard_dir.mkdir(parents=True)
            # DLL exists ONLY in outer Host/, NOT in guarded/release/.
            (outer_host / "outer_only.dll").write_bytes(build_minimal_pe64(normal_imports=["KERNEL32.dll"]))
            launcher = guard_dir / "keelbaseguard.exe"
            launcher.write_bytes(build_minimal_pe64(normal_imports=["KERNEL32.dll", "outer_only.dll"]))

            comp = [builder.Component(
                "KeelBaseServer.7z", 160,
                {
                    "Host/outer_only.dll": outer_host / "outer_only.dll",
                    builder.GUARD_PREFIX + "keelbaseguard.exe": launcher,
                },
            )]
            with self.assertRaises(SystemExit) as ctx:
                builder.check_imports(comp, stage_root=stage_root, guard_crt_dlls=frozenset())
            self.assertIn("outer_only.dll", str(ctx.exception))


class SubprocessEncodingAndDiagnosticsTest(unittest.TestCase):
    def test_vswhere_passes_utf8_and_handles_non_ascii_path(self):
        vs_path = r"C:\工具\Visual Studio\18"
        fake_res = subprocess.CompletedProcess(args=[], returncode=0, stdout=vs_path + "\n", stderr="")
        with mock.patch.object(Path, "exists", return_value=True), \
             mock.patch.object(builder.subprocess, "run", return_value=fake_res) as run_mock:
            found = builder.find_vswhere_install()
        self.assertEqual(found, Path(vs_path))
        cmd = run_mock.call_args.args[0]
        self.assertIn("-utf8", cmd)
        self.assertEqual(run_mock.call_args.kwargs.get("encoding"), "utf-8")

    def test_pack_passes_scc_utf8_for_non_ascii_members(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-pack-utf8-") as tmp:
            root = Path(tmp)
            stage_root = root / "stage"
            res_dir = root / "res"
            member = "Deck/许可/说明.txt"
            src = root / "说明.txt"
            src.write_text("ok", encoding="utf-8")
            comp = [builder.Component("KeelDeck.7z", 164, {member: src})]
            builder.stage(comp, stage_root)

            def fake_run(cmd, **kwargs):
                if cmd[1] == "a":
                    tmp_arc = Path(cmd[-2])
                    tmp_arc.write_bytes(b"7z-fake-archive")
                    return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
                if cmd[1] == "l":
                    self.assertIn("-sccUTF-8", cmd)
                    self.assertEqual(kwargs.get("encoding"), "utf-8")
                    listing = (
                        f"Path = {cmd[-1]}\nAttributes = A\n\n"
                        f"Path = Deck\\许可\\说明.txt\nAttributes = A\n"
                    )
                    return subprocess.CompletedProcess(cmd, 0, stdout=listing, stderr="")
                raise AssertionError(f"unexpected command: {cmd}")

            with mock.patch.object(builder, "RES_DIR", res_dir), \
                 mock.patch.object(builder.subprocess, "run", side_effect=fake_run):
                hashes = builder.pack(comp, Path("7z.exe"), stage_root=stage_root, protected=False)
            self.assertIn("KeelDeck.7z", hashes)
            self.assertTrue((res_dir / "KeelDeck.7z").is_file())

    def test_check_guard_gate_preserves_exit_code_and_utf8_diagnostics(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-gate-") as tmp:
            stage = Path(tmp)
            fake_res = subprocess.CompletedProcess(
                args=["keelbaseguard.exe", "check", "empty"],
                returncode=4,
                stdout="路径: C:\\测试\\目录\n",
                stderr="Worker created: 0. Package error: 签名无效\n",
            )
            with mock.patch.object(builder.subprocess, "run", return_value=fake_res) as run_mock:
                with self.assertRaises(SystemExit) as ctx:
                    builder.check_guard_gate(stage)
            msg = str(ctx.exception)
            self.assertIn("exit 4", msg)
            self.assertIn("路径: C:\\测试\\目录", msg)
            self.assertIn("签名无效", msg)
            self.assertEqual(run_mock.call_args.kwargs.get("encoding"), "utf-8")
            self.assertEqual(run_mock.call_args.kwargs.get("errors"), "replace")

    def test_check_guard_gate_handles_timeout(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-gate-to-") as tmp:
            exc = subprocess.TimeoutExpired(
                cmd=["keelbaseguard.exe"], timeout=45,
                output="部分输出".encode("utf-8"), stderr=b"stderr-detail",
            )
            with mock.patch.object(builder.subprocess, "run", side_effect=exc):
                with self.assertRaises(SystemExit) as ctx:
                    builder.check_guard_gate(Path(tmp))
            msg = str(ctx.exception)
            self.assertIn("timed out", msg)
            self.assertIn("部分输出", msg)
            self.assertIn("stderr-detail", msg)

    def test_check_module_loads_distinguishes_nonzero_exit_from_missing_selector(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-mod-") as tmp:
            stage = Path(tmp)
            host = stage / "KeelBaseServer" / "Host"
            (host / "keelhost.d").mkdir(parents=True)
            (host / "keelhost.default.xml").write_text("<hostvm_server/>", encoding="utf-8")
            (host / "keelhost.d" / "020-kbase.xml.template").write_text("<hostvm_fragment/>", encoding="utf-8")
            (stage / "KeelSim").mkdir()
            (stage / "KeelTrace").mkdir()

            ok_check = subprocess.CompletedProcess(
                args=[], returncode=0,
                stdout="ok KeelBase 3.0\nok KeelSim 1.0\nok KeelTrace 1.0\nok instance kbase01 (KeelBase)\n",
                stderr="",
            )
            bad_info_exit = subprocess.CompletedProcess(
                args=[], returncode=2, stdout="partial", stderr="fatal 中文错误",
            )
            with mock.patch.object(builder.subprocess, "run", side_effect=[ok_check, bad_info_exit]):
                with self.assertRaises(SystemExit) as ctx:
                    builder.check_module_loads(protected=True, stage_root=stage)
            msg = str(ctx.exception)
            self.assertIn("exit 2", msg)
            self.assertIn("fatal 中文错误", msg)

            missing_selector = subprocess.CompletedProcess(
                args=[], returncode=0, stdout="name: KeelBase\nfrom: C:\\测试\\KeelBase\n", stderr="",
            )
            with mock.patch.object(builder.subprocess, "run", side_effect=[ok_check, missing_selector]):
                with self.assertRaises(SystemExit) as ctx:
                    builder.check_module_loads(protected=True, stage_root=stage)
            msg2 = str(ctx.exception)
            self.assertIn("exit 0", msg2)
            self.assertIn("worker_launcher: guarded/release/keelbaseguard.exe", msg2)
            self.assertIn("C:\\测试\\KeelBase", msg2)


class EmbeddedResourceVerificationTest(unittest.TestCase):
    def test_verify_embedded_server_archive_checks_digest(self):
        payload = b"7z\xbc\xaf\x27\x1c" + b"protected-server-archive"
        expected = hashlib.sha256(payload).hexdigest()
        with mock.patch.object(builder, "read_pe_resource", return_value=payload):
            builder.verify_embedded_server_archive(Path("Install.exe"), expected)
        with mock.patch.object(builder, "read_pe_resource", return_value=b"wrong-dev-archive"):
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_embedded_server_archive(Path("Install.exe"), expected)
            self.assertIn("does not match", str(ctx.exception))

    def test_verify_server_archive_checks_manifest_for_mode(self):
        protected_xml = (
            '<module name="KeelBase" version="3.0.1">'
            '<library windows="kh_keelbase.dll" />'
            '<worker_launcher windows="guarded/release/keelbaseguard.exe" />'
            '<vmtype name="KeelBase" /></module>'
        )
        dev_xml = (
            '<module name="KeelBase" version="3.0.1">'
            '<library windows="kh_keelbase.dll" />'
            '<vmtype name="KeelBase" /></module>'
        )
        with mock.patch.object(
            builder.subprocess, "run",
            return_value=subprocess.CompletedProcess([], 0, stdout=protected_xml, stderr=""),
        ):
            builder.verify_server_archive(Path("KeelBaseServer.7z"), Path("7z.exe"), protected=True)
            with self.assertRaises(SystemExit):
                builder.verify_server_archive(Path("KeelBaseServer.7z"), Path("7z.exe"), protected=False)

        with mock.patch.object(
            builder.subprocess, "run",
            return_value=subprocess.CompletedProcess([], 0, stdout=dev_xml, stderr=""),
        ):
            builder.verify_server_archive(Path("KeelBaseServer.7z"), Path("7z.exe"), protected=False)
            with self.assertRaises(SystemExit):
                builder.verify_server_archive(Path("KeelBaseServer.7z"), Path("7z.exe"), protected=True)

    def test_verify_server_archive_rejects_forbidden_legacy_hostvm_entries(self):
        dev_xml = (
            '<module name="KeelBase" version="3.0.1">'
            '<library windows="kh_keelbase.dll" />'
            '<vmtype name="KeelBase" /></module>'
        )
        clean_members = {
            "host/keelhost.exe",
            "host/keelhost.default.xml",
            "host/modules/keelbase/kh_keelbase.dll",
            "host/modules/keelbase/module.xml",
        }
        with mock.patch.object(
            builder.subprocess, "run",
            return_value=subprocess.CompletedProcess([], 0, stdout=dev_xml, stderr=""),
        ):
            builder.verify_server_archive(
                Path("KeelBaseServer.7z"), Path("7z.exe"), protected=False, members=clean_members
            )
            for forbidden in (
                "Host/HostVM.exe",
                "Host/HostVM.pdb",
                "Host/hostctrl.exe",
                "Host/hostctrl.exe.bak",
                "Host/hostvm.xml",
                "Host/hostvm.default.xml",
                "Host/hostvm.d/020-kbase.xml",
                "Host/modules/pyhostvm/__init__.py",
                "Host/nested/HostVM/foo.dll",
                "Host/install_python_env.bat",
                "Host/sub/install_python_env.bat",
                "Host/modules/KeelBase/guarded/release/hostctrl.dll",
            ):
                with self.subTest(forbidden=forbidden):
                    with self.assertRaises(SystemExit) as ctx:
                        builder.verify_server_archive(
                            Path("KeelBaseServer.7z"), Path("7z.exe"), protected=False,
                            members=clean_members | {forbidden},
                        )
                    self.assertIn("forbidden legacy HostVM entries", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
