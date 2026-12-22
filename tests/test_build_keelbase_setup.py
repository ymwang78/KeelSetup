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


def build_rich_pe(
    *,
    machine=0x8664,
    magic=0x20B,
    version=None,
    exports=None,
    ordinal_base=1,
    data_exports=(),
    virtual_pad_exports=(),
    null_eat_exports=(),
    out_of_image_exports=(),
    forwarder_exports=None,
    unterminated_forwarder_exports=None,
    normal_import_map=None,
    delay_import_map=None,
    normal_ordinal_map=None,
    delay_ordinal_map=None,
    bound_import_without_ilt=False,
    delay_missing_int=False,
    rsrc_blob_misalign=0,
    rsrc_truncate_blob=False,
    rsrc_bad_wtype=False,
    rsrc_bad_key=False,
    rsrc_bad_sig=False,
    rsrc_bad_wvalue_len=False,
    rsrc_overlap_span=False,
):
    """Build a realistic PE32/PE32+ binary with .text (executable + virtual padding), .rdata
    (exports, normal/delay/ordinal imports, data export target), and .rsrc (RT_VERSION)."""
    is_pe64 = magic == 0x20B
    pe_offset = 0x80
    optional_size = 240 if is_pe64 else 224
    size_of_headers = 0x400

    # .text: raw [0x1000, 0x1200), virtual zero-padding [0x1200, 0x1400)
    text_va = 0x1000
    text_raw_size = 0x200
    text_vsize = 0x400
    text_data = b"\xC3" * text_raw_size  # ret instructions

    # .rdata starts at VA 0x2000
    rdata_va = 0x2000
    rdata = bytearray(16)  # Reserve 0x2000..0x2010 as a valid non-executable data export target

    def align_rdata(alignment):
        rem = len(rdata) % alignment
        if rem:
            rdata.extend(b"\0" * (alignment - rem))

    def alloc_rdata(payload, alignment=1):
        align_rdata(alignment)
        rva = rdata_va + len(rdata)
        rdata.extend(payload)
        return rva

    # Export directory
    exp_dir_rva = 0
    exp_dir_size = 0
    all_export_names = list(exports or ())
    forwarder_exports = dict(forwarder_exports or {})
    unterminated_forwarder_exports = dict(unterminated_forwarder_exports or {})
    for extra_group in (
        data_exports,
        virtual_pad_exports,
        null_eat_exports,
        out_of_image_exports,
        forwarder_exports.keys(),
        unterminated_forwarder_exports.keys(),
    ):
        for name in extra_group:
            if name not in all_export_names:
                all_export_names.append(name)

    if all_export_names:
        all_export_names = sorted(all_export_names)
        exp_dir_start = len(rdata)
        exp_dir_rva = rdata_va + exp_dir_start
        rdata.extend(b"\0" * 40)
        dll_name_rva = alloc_rdata(b"test.dll\0")
        count = len(all_export_names)
        eat_off = len(rdata)
        eat_rva = alloc_rdata(b"\0" * (4 * count), 4)
        eat_off = eat_rva - rdata_va
        ent_rva = alloc_rdata(b"\0" * (4 * count), 4)
        ent_off = ent_rva - rdata_va
        eot_rva = alloc_rdata(b"\0" * (2 * count), 2)
        eot_off = eot_rva - rdata_va

        for idx, name in enumerate(all_export_names):
            name_rva = alloc_rdata(name.encode("ascii") + b"\0")
            struct.pack_into("<I", rdata, ent_off + idx * 4, name_rva)
            struct.pack_into("<H", rdata, eot_off + idx * 2, idx)
            if name in null_eat_exports:
                fn_rva = 0
            elif name in out_of_image_exports:
                fn_rva = 0x7FFF0000
            elif name in virtual_pad_exports:
                fn_rva = text_va + text_raw_size + (idx % 0x100)  # in .text virtual zero-padding
            elif name in data_exports:
                fn_rva = rdata_va + (idx % 12)  # non-executable .rdata
            elif name in forwarder_exports:
                fn_rva = alloc_rdata(forwarder_exports[name].encode("ascii") + b"\0")
            elif name in unterminated_forwarder_exports:
                # Placed at the very end of the export directory without NUL inside directory_end.
                fn_rva = 0xFFFFFFFF  # patched below
            else:
                fn_rva = text_va + (idx % 0x100)  # executable .text with raw bytes
            struct.pack_into("<I", rdata, eat_off + idx * 4, fn_rva)

        if unterminated_forwarder_exports:
            for idx, name in enumerate(all_export_names):
                if name in unterminated_forwarder_exports:
                    fwd_bytes = unterminated_forwarder_exports[name].encode("ascii")
                    fwd_rva = alloc_rdata(fwd_bytes)
                    struct.pack_into("<I", rdata, eat_off + idx * 4, fwd_rva)
            exp_dir_size = len(rdata) - exp_dir_start
            # Add non-NUL bytes right after directory_end so forwarder is NOT NUL-terminated inside dir.
            rdata.extend(b"TRAILING")
        else:
            exp_dir_size = len(rdata) - exp_dir_start

        struct.pack_into(
            "<IIIIIIIIII",
            rdata,
            exp_dir_start,
            0,  # Characteristics
            0,  # TimeDateStamp
            0,  # Major/MinorVersion
            dll_name_rva,
            ordinal_base,
            count,
            count,
            eat_rva,
            ent_rva,
            eot_rva,
        )

    thunk_step = 8 if is_pe64 else 4
    thunk_fmt = "<Q" if is_pe64 else "<I"
    ord_flag = (1 << 63) if is_pe64 else (1 << 31)

    def build_thunk_list(names, ordinals):
        entries = []
        for sym in names:
            hint_rva = alloc_rdata(b"\0\0" + sym.encode("ascii") + b"\0", 2)
            entries.append(hint_rva)
        for ord_num in ordinals:
            entries.append(ord_flag | ord_num)
        entries.append(0)
        blob = b"".join(struct.pack(thunk_fmt, v) for v in entries)
        return alloc_rdata(blob, thunk_step)

    # Normal imports
    imp_rva = 0
    imp_size = 0
    normal_dlls = sorted(set((normal_import_map or {}).keys()) | set((normal_ordinal_map or {}).keys()))
    if normal_dlls:
        imp_rva = alloc_rdata(b"\0" * (20 * (len(normal_dlls) + 1)), 4)
        imp_off = imp_rva - rdata_va
        imp_size = 20 * (len(normal_dlls) + 1)
        for idx, dll in enumerate(normal_dlls):
            dll_rva = alloc_rdata(dll.encode("ascii") + b"\0")
            names = (normal_import_map or {}).get(dll, ())
            ords = (normal_ordinal_map or {}).get(dll, ())
            ilt_rva = build_thunk_list(names, ords)
            iat_rva = build_thunk_list(names, ords)
            if bound_import_without_ilt:
                struct.pack_into("<5I", rdata, imp_off + idx * 20, 0, 0x65000000, 0, dll_rva, iat_rva)
            else:
                struct.pack_into("<5I", rdata, imp_off + idx * 20, ilt_rva, 0, 0, dll_rva, iat_rva)

    # Delay-load imports
    delay_rva = 0
    delay_size = 0
    delay_dlls = sorted(set((delay_import_map or {}).keys()) | set((delay_ordinal_map or {}).keys()))
    if delay_dlls:
        delay_rva = alloc_rdata(b"\0" * (32 * (len(delay_dlls) + 1)), 4)
        delay_off = delay_rva - rdata_va
        delay_size = 32 * (len(delay_dlls) + 1)
        for idx, dll in enumerate(delay_dlls):
            dll_rva = alloc_rdata(dll.encode("ascii") + b"\0")
            names = (delay_import_map or {}).get(dll, ())
            ords = (delay_ordinal_map or {}).get(dll, ())
            int_rva = 0 if delay_missing_int else build_thunk_list(names, ords)
            struct.pack_into("<8I", rdata, delay_off + idx * 32, 1, dll_rva, 0, 0, int_rva, 0, 0, 0)

    rdata_raw_size = max(0x200, ((len(rdata) + 0x1FF) // 0x200) * 0x200)
    rdata.extend(b"\0" * (rdata_raw_size - len(rdata)))
    rdata_vspan = ((rdata_raw_size + 0xFFF) // 0x1000) * 0x1000

    # .rsrc section for RT_VERSION
    rsrc_va = rdata_va + rdata_vspan
    rsrc_rva = 0
    rsrc_size = 0
    rsrc_data = bytearray()
    if version is not None:
        a, b, c, d = version
        key = "VS_VERSION_INFO\0".encode("utf-16-le")
        fixed_off = (6 + len(key) + 3) & ~3
        sig = 0xDEADBEEF if rsrc_bad_sig else 0xFEEF04BD
        fixed = struct.pack(
            "<13I",
            sig,
            0x00010000,
            (a << 16) | b,
            (c << 16) | d,
            (a << 16) | b,
            (c << 16) | d,
            0x3F,
            0,
            0x40004,
            2,
            0,
            0,
            0,
        )
        w_type = 1 if rsrc_bad_wtype else 0
        key_bytes = "VS_WRONG_KEY_00\0".encode("utf-16-le") if rsrc_bad_key else key
        w_val_len = 40 if rsrc_bad_wvalue_len else 52
        blob_full = bytearray(fixed_off + len(fixed))
        struct.pack_into("<HHH", blob_full, 0, len(blob_full), w_val_len, w_type)
        blob_full[6:6 + len(key_bytes)] = key_bytes
        blob_full[fixed_off:fixed_off + len(fixed)] = fixed
        if rsrc_truncate_blob:
            blob_bytes = bytes(blob_full[:fixed_off + 20])
        else:
            blob_bytes = bytes(blob_full)

        # Layout inside .rsrc:
        # L1 dir at 0x00 (24B: 16B header + 1 entry)
        # L2 dir at 0x18 (24B)
        # L3 dir at 0x30 (24B)
        # DataEntry at 0x48 (16B) -> ends at 0x58
        # Blob at 0x58 + rsrc_blob_misalign (or overlapping L3 dir if rsrc_overlap_span)
        l1_off = 0x00
        l2_off = 0x18
        l3_off = 0x30
        de_off = 0x48
        blob_rel = 0x40 if rsrc_overlap_span else (0x58 + rsrc_blob_misalign)
        rsrc_len = max(de_off + 16, blob_rel + len(blob_bytes))
        rsrc_data = bytearray(rsrc_len)
        # L1: 1 ID entry -> ID 16 (RT_VERSION), subdir l2_off
        struct.pack_into("<IIHHHH", rsrc_data, l1_off, 0, 0, 0, 0, 0, 1)
        struct.pack_into("<II", rsrc_data, l1_off + 16, 16, 0x80000000 | l2_off)
        # L2: 1 ID entry -> ID 1, subdir l3_off
        struct.pack_into("<IIHHHH", rsrc_data, l2_off, 0, 0, 0, 0, 0, 1)
        struct.pack_into("<II", rsrc_data, l2_off + 16, 1, 0x80000000 | l3_off)
        # L3: 1 ID entry -> lang 0x0409, data entry de_off
        struct.pack_into("<IIHHHH", rsrc_data, l3_off, 0, 0, 0, 0, 0, 1)
        struct.pack_into("<II", rsrc_data, l3_off + 16, 0x0409, de_off)
        # DataEntry
        struct.pack_into("<IIII", rsrc_data, de_off, rsrc_va + blob_rel, len(blob_bytes), 0, 0)
        if not rsrc_overlap_span:
            rsrc_data[blob_rel:blob_rel + len(blob_bytes)] = blob_bytes
        rsrc_rva = rsrc_va
        rsrc_size = len(rsrc_data)
        rsrc_raw_size = max(0x200, ((len(rsrc_data) + 0x1FF) // 0x200) * 0x200)
        rsrc_data.extend(b"\0" * (rsrc_raw_size - len(rsrc_data)))

    sections = [
        (b".text\0\0\0", text_vsize, text_va, text_raw_size, bytes(text_data), 0x60000020),
        (b".rdata\0\0", rdata_raw_size, rdata_va, rdata_raw_size, bytes(rdata), 0x40000040),
    ]
    if rsrc_rva:
        sections.append((b".rsrc\0\0\0", len(rsrc_data), rsrc_va, len(rsrc_data), bytes(rsrc_data), 0x40000040))

    last_sec = sections[-1]
    size_of_image = last_sec[2] + ((max(last_sec[1], last_sec[3]) + 0xFFF) // 0x1000) * 0x1000

    # Assemble file
    raw_cursor = size_of_headers
    sec_raw_ptrs = []
    for sec in sections:
        sec_raw_ptrs.append(raw_cursor)
        raw_cursor += sec[3]

    image = bytearray(raw_cursor)
    image[0:2] = b"MZ"
    struct.pack_into("<I", image, 0x3C, pe_offset)
    image[pe_offset:pe_offset + 4] = b"PE\0\0"
    coff = pe_offset + 4
    struct.pack_into("<HHIIIHH", image, coff, machine, len(sections), 0, 0, 0, optional_size, 0x2022)

    opt = coff + 20
    struct.pack_into("<H", image, opt, magic)
    if is_pe64:
        struct.pack_into("<Q", image, opt + 24, 0x140000000)
        dir_cnt_off = opt + 108
        dirs_off = opt + 112
    else:
        struct.pack_into("<I", image, opt + 28, 0x10000000)
        dir_cnt_off = opt + 92
        dirs_off = opt + 96
    struct.pack_into("<I", image, opt + 56, size_of_image)
    struct.pack_into("<I", image, opt + 60, size_of_headers)
    struct.pack_into("<I", image, dir_cnt_off, 16)
    if exp_dir_rva:
        struct.pack_into("<II", image, dirs_off + 8 * 0, exp_dir_rva, exp_dir_size)
    if imp_rva:
        struct.pack_into("<II", image, dirs_off + 8 * 1, imp_rva, imp_size)
    if rsrc_rva:
        struct.pack_into("<II", image, dirs_off + 8 * 2, rsrc_rva, rsrc_size)
    if delay_rva:
        struct.pack_into("<II", image, dirs_off + 8 * 13, delay_rva, delay_size)

    sec_hdr = opt + optional_size
    for idx, (name, vsize, va, raw_size, payload, chars) in enumerate(sections):
        off = sec_hdr + idx * 40
        image[off:off + 8] = name
        struct.pack_into("<IIIIIIHHI", image, off + 8, vsize, va, raw_size, sec_raw_ptrs[idx], 0, 0, 0, 0, chars)
        image[sec_raw_ptrs[idx]:sec_raw_ptrs[idx] + raw_size] = payload

    return bytes(image)


def _write_valid_openssl_pair(
    directory,
    version=(3, 6, 1, 0),
    extra_crypto_exports=(),
    extra_ssl_exports=(),
    crypto_data_exports=(),
    crypto_kwargs=None,
    ssl_kwargs=None,
):
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    crypto_exports = list(builder.OPENSSL_REQUIRED_EXPORTS["libcrypto-3-x64.dll"]) + list(extra_crypto_exports)
    ssl_exports = list(builder.OPENSSL_REQUIRED_EXPORTS["libssl-3-x64.dll"]) + list(extra_ssl_exports)
    ckw = dict(crypto_kwargs or {})
    skw = dict(ssl_kwargs or {})
    crypto_ver = ckw.pop("version", version)
    ssl_ver = skw.pop("version", version)
    (directory / "libcrypto-3-x64.dll").write_bytes(
        build_rich_pe(
            version=crypto_ver,
            exports=crypto_exports,
            data_exports=crypto_data_exports,
            **ckw,
        )
    )
    (directory / "libssl-3-x64.dll").write_bytes(
        build_rich_pe(
            version=ssl_ver,
            exports=ssl_exports,
            normal_import_map=skw.pop("normal_import_map", {"libcrypto-3-x64.dll": ["OPENSSL_init_crypto"]}),
            **skw,
        )
    )


class OpenSslSourceResolutionTest(unittest.TestCase):
    def test_prefers_release_dir_and_verifies_sha256_parity_with_stage(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-src-") as tmp:
            root = Path(tmp)
            release_dir = root / "Release"
            host_dir = root / "KeelHost"
            legacy_dir = root / "legacy_3010"
            _write_valid_openssl_pair(release_dir, version=(3, 6, 1, 0))
            _write_valid_openssl_pair(legacy_dir, version=(3, 0, 10, 0))
            host_dir.mkdir()

            # Release has paired 3.6.1, stage has no OpenSSL yet, legacy fallback has 3.0.10 -> picks Release.
            resolved = builder.resolve_openssl_runtime_sources(
                host_dir, release_dir=release_dir, fallback_dirs=(legacy_dir,)
            )
            self.assertEqual(resolved["libcrypto-3-x64.dll"], release_dir / "libcrypto-3-x64.dll")
            self.assertEqual(resolved["libssl-3-x64.dll"], release_dir / "libssl-3-x64.dll")

            # Identical copy in KeelHost stage -> SHA-256 parity passes.
            for dll in builder.OPENSSL_DLLS:
                (host_dir / dll).write_bytes((release_dir / dll).read_bytes())
            resolved2 = builder.resolve_openssl_runtime_sources(host_dir, release_dir=release_dir)
            self.assertEqual(resolved2["libcrypto-3-x64.dll"], release_dir / "libcrypto-3-x64.dll")

            # Stale 3.0.10 in KeelHost stage while Release has 3.6.1 -> fail-closed SHA-256 mismatch.
            _write_valid_openssl_pair(host_dir, version=(3, 0, 10, 0))
            with self.assertRaises(SystemExit) as ctx:
                builder.resolve_openssl_runtime_sources(host_dir, release_dir=release_dir)
            self.assertIn("mismatch", str(ctx.exception))

    def test_rejects_partial_pair_cross_dir_mixing_and_symlinks(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-partial-") as tmp:
            root = Path(tmp)
            release_dir = root / "Release"
            host_dir = root / "KeelHost"
            _write_valid_openssl_pair(release_dir, version=(3, 6, 1, 0))
            host_dir.mkdir()
            # Only libcrypto in host_dir -> partial pair rejected even though Release is complete.
            (host_dir / "libcrypto-3-x64.dll").write_bytes((release_dir / "libcrypto-3-x64.dll").read_bytes())
            with self.assertRaises(SystemExit) as ctx:
                builder.resolve_openssl_runtime_sources(host_dir, release_dir=release_dir)
            self.assertIn("incomplete OpenSSL DLL pair", str(ctx.exception))

            # Directory masquerading as libssl-3-x64.dll -> rejected.
            (host_dir / "libssl-3-x64.dll").mkdir()
            with self.assertRaises(SystemExit) as ctx2:
                builder.resolve_openssl_runtime_sources(host_dir, release_dir=release_dir)
            self.assertIn("expected regular file", str(ctx2.exception))

            # Symlinked OpenSSL DLL -> rejected.
            sym_dir = root / "sym_release"
            sym_dir.mkdir()
            target_crypto = release_dir / "libcrypto-3-x64.dll"
            target_ssl = release_dir / "libssl-3-x64.dll"
            (sym_dir / "libssl-3-x64.dll").write_bytes(target_ssl.read_bytes())
            try:
                os.symlink(target_crypto, sym_dir / "libcrypto-3-x64.dll")
                with self.assertRaises(SystemExit) as ctx3:
                    builder.resolve_openssl_runtime_sources(sym_dir, release_dir=sym_dir)
                self.assertIn("symlink", str(ctx3.exception))
            except OSError:
                (sym_dir / "libcrypto-3-x64.dll").write_bytes(target_crypto.read_bytes())
                orig_is_symlink = Path.is_symlink

                def fake_symlink(self_path):
                    if self_path.name.lower() == "libcrypto-3-x64.dll" and self_path.parent == sym_dir:
                        return True
                    return orig_is_symlink(self_path)

                with mock.patch.object(Path, "is_symlink", fake_symlink):
                    with self.assertRaises(SystemExit) as ctx3:
                        builder.resolve_openssl_runtime_sources(sym_dir, release_dir=sym_dir)
                self.assertIn("symlink", str(ctx3.exception))

    def test_parse_args_and_resolve_reject_default_keelhost_link_cli_overrides_and_same_target_links(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-link-") as tmp:
            root = Path(tmp).resolve()
            ws = root / "ws"
            x64_dir = ws / "hosts" / "KeelHost" / "bin" / "x64"
            rel_3010 = x64_dir / "Release"
            other_host = root / "other" / "KeelHost"
            _write_valid_openssl_pair(rel_3010, version=(3, 0, 10, 0))
            _write_valid_openssl_pair(other_host, version=(3, 6, 1, 0))
            vc_redist = root / "vc_redist.x64.exe"
            vc_redist.write_bytes(b"MZ")
            root_der = root / "root.der"
            root_der.write_bytes(b"\x30\x00")

            def make_link(link_path, target_path, kind):
                if kind == "junction" and os.name == "nt":
                    res = subprocess.run(
                        ["cmd", "/c", "mklink", "/J", str(link_path), str(target_path)],
                        capture_output=True, encoding="utf-8", errors="replace",
                    )
                    return res.returncode == 0
                try:
                    os.symlink(target_path, link_path, target_is_directory=True)
                    return True
                except OSError:
                    if os.name == "nt":
                        res = subprocess.run(
                            ["cmd", "/c", "mklink", "/J", str(link_path), str(target_path)],
                            capture_output=True, encoding="utf-8", errors="replace",
                        )
                        return res.returncode == 0
                    return False

            link_kinds = ("symlink", "junction") if os.name == "nt" else ("symlink",)
            for kind in link_kinds:
                with self.subTest(kind=kind):
                    link_host = x64_dir / "KeelHost"
                    if link_host.exists() or builder._is_link_or_junction(link_host):
                        os.rmdir(link_host)
                    self.assertTrue(make_link(link_host, other_host, kind))

                    # 1. Default <ws>/hosts/KeelHost/bin/x64/KeelHost link/junction is rejected in parse_args
                    # before dereferencing or deriving sibling Release.
                    with self.assertRaises(SystemExit) as ctx:
                        builder.parse_args([
                            "--development-no-guard",
                            "--workspace", str(ws),
                            "--vc-redist", str(vc_redist),
                        ])
                    self.assertIn("symlink/junction", str(ctx.exception))

                    # 2. CLI --host-dir override pointing to a link/junction is rejected in parse_args.
                    with self.assertRaises(SystemExit) as ctx2:
                        builder.parse_args([
                            "--development-no-guard",
                            "--workspace", str(ws),
                            "--host-dir", str(link_host),
                            "--vc-redist", str(vc_redist),
                        ])
                    self.assertIn("symlink/junction", str(ctx2.exception))

                    # 3. CLI --guard-host-lib-dir link/junction (even dangling) is rejected before is_dir().
                    link_rel = root / f"link_release_{kind}"
                    self.assertTrue(make_link(link_rel, other_host, kind))
                    with self.assertRaises(SystemExit) as ctx3:
                        builder.parse_args([
                            "--workspace", str(ws),
                            "--guard-root-der", str(root_der),
                            "--guard-host-lib-dir", str(link_rel),
                            "--vc-redist", str(vc_redist),
                        ])
                    self.assertIn("symlink/junction", str(ctx3.exception))

                    # Dangling --guard-host-lib-dir link must report symlink/junction, not "does not exist".
                    dangling_rel = root / f"dangling_release_{kind}"
                    self.assertTrue(make_link(dangling_rel, root / "nonexistent_target", kind))
                    with self.assertRaises(SystemExit) as ctx_dang:
                        builder.parse_args([
                            "--workspace", str(ws),
                            "--guard-root-der", str(root_der),
                            "--guard-host-lib-dir", str(dangling_rel),
                            "--vc-redist", str(vc_redist),
                        ])
                    self.assertIn("symlink/junction", str(ctx_dang.exception))

                    # 4. Same-target deduplication boundary: link pointing directly to the other source dir
                    # must STILL be rejected instead of skipped by same_primary.
                    with self.assertRaises(SystemExit) as ctx4:
                        builder.resolve_openssl_runtime_sources(link_host, release_dir=other_host)
                    self.assertIn("symlink/junction", str(ctx4.exception))
                    with self.assertRaises(SystemExit) as ctx5:
                        builder.resolve_openssl_runtime_sources(other_host, release_dir=link_rel)
                    self.assertIn("symlink/junction", str(ctx5.exception))

                    os.rmdir(link_host)

            # 5. Default sibling Release being a link/junction while KeelHost is a real dir -> rejected.
            real_host = x64_dir / "KeelHost"
            real_host.mkdir()
            alt_ws = root / "ws_linked_rel"
            alt_x64 = alt_ws / "hosts" / "KeelHost" / "bin" / "x64"
            (alt_x64 / "KeelHost").mkdir(parents=True)
            self.assertTrue(make_link(alt_x64 / "Release", rel_3010, "symlink"))
            with self.assertRaises(SystemExit) as ctx_sib:
                builder.parse_args([
                    "--development-no-guard",
                    "--workspace", str(alt_ws),
                    "--vc-redist", str(vc_redist),
                ])
            self.assertIn("symlink/junction", str(ctx_sib.exception))

    def test_link_and_junction_rejected_before_manifest_read_and_build_tools(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-order-") as tmp:
            root = Path(tmp).resolve()
            args_template = ValidateGuardInputsTest()._make_valid_guard_workspace(root)
            orig_host = args_template.host_dir
            rel_dir = root / "hosts" / "KeelHost" / "bin" / "x64" / "Release"
            _write_valid_openssl_pair(rel_dir, version=(3, 6, 1, 0))
            other_host = root / "other" / "KeelHost"
            _write_valid_openssl_pair(other_host, version=(3, 6, 1, 0))
            other_mod = other_host / "modules" / "KeelBase"
            other_mod.mkdir(parents=True)
            (other_mod / "module.xml").write_text(
                '<module name="KeelBase" version="3.0.1">'
                '<library windows="kh_keelbase.dll" /><vmtype name="KeelBase" /></module>',
                encoding="utf-8",
            )
            root_der = root / "root.der"
            root_der.write_bytes(b"\x30\x00")
            orig_host.rmdir()

            link_kinds = ("symlink", "junction") if os.name == "nt" else ("symlink",)
            for kind in link_kinds:
                with self.subTest(kind=kind):
                    if orig_host.exists() or builder._is_link_or_junction(orig_host):
                        os.rmdir(orig_host)
                    if kind == "junction" and os.name == "nt":
                        res = subprocess.run(
                            ["cmd", "/c", "mklink", "/J", str(orig_host), str(other_host)],
                            capture_output=True, encoding="utf-8", errors="replace",
                        )
                        self.assertEqual(res.returncode, 0, res.stderr)
                    else:
                        os.symlink(other_host, orig_host, target_is_directory=True)

                    direct_args = types.SimpleNamespace(
                        workspace=root,
                        host_dir=orig_host,
                        module_dir=orig_host / "modules" / "KeelBase",
                        keelsim_dir=orig_host / "modules" / "KeelSim",
                        keeltrace_dir=orig_host / "modules" / "KeelTrace",
                        kbase_bin=root / "kbase_bin",
                        kbasecli=None,
                        deck_dir=root / "deck",
                        host_config=root / "keelhost.xml",
                        opc_dir=root / "opc",
                        python_dir=root / "py313",
                        guard_root_der=root_der,
                        guard_host_lib_dir=None,
                        guard_lock_build=None,
                        guard_vcpkg_root=args_template.guard_vcpkg_root,
                        vc_redist=args_template.vc_redist,
                        platform_toolset=None,
                        version="3.26.11.12",
                        stage_only=True,
                        development_no_guard=False,
                        output_dir=root / "out",
                        guard_verify_dir=None,
                    )

                    # 1. validate_guard_inputs rejects linked host_dir before returning Release.
                    with self.assertRaises(SystemExit) as ctx_vg:
                        builder.validate_guard_inputs(direct_args)
                    self.assertIn("symlink/junction", str(ctx_vg.exception))

                    # 2. protect_keelbase rejects linked host_dir BEFORE reading module.xml or running node/MSBuild.
                    with mock.patch.object(builder.ElementTree, "parse") as parse_mock, \
                         mock.patch.object(builder.shutil, "which") as which_mock, \
                         mock.patch.object(builder.subprocess, "run") as run_mock:
                        with self.assertRaises(SystemExit) as ctx_prot:
                            builder.protect_keelbase(direct_args, Path("MSBuild.exe"), root / "guard_work")
                    self.assertIn("symlink/junction", str(ctx_prot.exception))
                    self.assertEqual(parse_mock.call_count, 0)
                    self.assertEqual(which_mock.call_count, 0)
                    self.assertEqual(run_mock.call_count, 0)

                    # 3. collect_components (dev mode) rejects linked host_dir before touching files.
                    with self.assertRaises(SystemExit) as ctx_cc:
                        builder.collect_components(direct_args)
                    self.assertIn("symlink/junction", str(ctx_cc.exception))

                    # 4. main() rejects linked host_dir BEFORE check_module_xml, msbuild, or protect_keelbase.
                    with mock.patch.object(builder, "parse_args", return_value=direct_args), \
                         mock.patch.object(builder, "check_module_xml") as xml_mock, \
                         mock.patch.object(builder, "msbuild") as msbuild_mock, \
                         mock.patch.object(builder, "protect_keelbase") as prot_mock, \
                         mock.patch.object(builder, "collect_components") as cc_mock:
                        with self.assertRaises(SystemExit) as ctx_main:
                            builder.main()
                    self.assertIn("symlink/junction", str(ctx_main.exception))
                    self.assertEqual(xml_mock.call_count, 0)
                    self.assertEqual(msbuild_mock.call_count, 0)
                    self.assertEqual(prot_mock.call_count, 0)
                    self.assertEqual(cc_mock.call_count, 0)

                    # 5. Explicit linked --guard-host-lib-dir is ALSO rejected before manifest read & build tools.
                    link_rel = root / f"linked_guard_rel_{kind}"
                    if kind == "junction" and os.name == "nt":
                        res2 = subprocess.run(
                            ["cmd", "/c", "mklink", "/J", str(link_rel), str(rel_dir)],
                            capture_output=True, encoding="utf-8", errors="replace",
                        )
                        self.assertEqual(res2.returncode, 0, res2.stderr)
                    else:
                        os.symlink(rel_dir, link_rel, target_is_directory=True)
                    rel_args = types.SimpleNamespace(**vars(direct_args))
                    rel_args.host_dir = other_host
                    rel_args.module_dir = other_mod
                    rel_args.guard_host_lib_dir = link_rel

                    with mock.patch.object(builder.ElementTree, "parse") as parse_mock2, \
                         mock.patch.object(builder.subprocess, "run") as run_mock2:
                        with self.assertRaises(SystemExit) as ctx_rel:
                            builder.protect_keelbase(rel_args, Path("MSBuild.exe"), root / "guard_work2")
                    self.assertIn("symlink/junction", str(ctx_rel.exception))
                    self.assertEqual(parse_mock2.call_count, 0)
                    self.assertEqual(run_mock2.call_count, 0)

                    with mock.patch.object(builder, "parse_args", return_value=rel_args), \
                         mock.patch.object(builder, "check_module_xml") as xml_mock2, \
                         mock.patch.object(builder, "msbuild") as msbuild_mock2:
                        with self.assertRaises(SystemExit) as ctx_main2:
                            builder.main()
                    self.assertIn("symlink/junction", str(ctx_main2.exception))
                    self.assertEqual(xml_mock2.call_count, 0)
                    self.assertEqual(msbuild_mock2.call_count, 0)

                    os.rmdir(orig_host)


class OpenSslRuntimeGateTest(unittest.TestCase):
    def test_paired_361_and_356_pass_with_normal_delay_ordinal_and_data_exports(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-pass-") as tmp:
            root = Path(tmp)
            host = root / "Host"
            _write_valid_openssl_pair(
                host,
                version=(3, 6, 1, 0),
                extra_crypto_exports=("CRYPTO_malloc",),
                crypto_data_exports=("OPENSSL_global_data_var",),
            )
            # Consumer with normal import, data-export import, delay-load import, and by-ordinal import.
            (host / "zce.dll").write_bytes(
                build_rich_pe(
                    normal_import_map={
                        "libcrypto-3-x64.dll": ["EVP_DigestInit_ex", "OPENSSL_global_data_var"],
                        "libssl-3-x64.dll": ["SSL_CTX_new"],
                    },
                    delay_import_map={"libcrypto-3-x64.dll": ["CRYPTO_malloc"]},
                    normal_ordinal_map={"libcrypto-3-x64.dll": [1]},
                )
            )
            ver = builder.verify_openssl_dir_runtime(host, label="test-361")
            self.assertEqual(ver, (3, 6, 1, 0))

            # Minimum boundary 3.5.6.0 also passes.
            host_min = root / "Host356"
            _write_valid_openssl_pair(host_min, version=(3, 5, 6, 0))
            self.assertEqual(builder.verify_openssl_dir_runtime(host_min, label="test-356"), (3, 5, 6, 0))

    def test_rejects_old_3010_version_mismatch_fourth_field_missing_dir_and_symlink(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-verneg-") as tmp:
            root = Path(tmp)

            # 3.0.10 rejected
            d_old = root / "old_3010"
            _write_valid_openssl_pair(d_old, version=(3, 0, 10, 0))
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_old, label="old")
            self.assertIn("below minimum 3.5.6", str(ctx.exception))

            # Single-sided mix 3.5.6.0 vs 3.6.1.0 rejected
            d_mix = root / "mix"
            _write_valid_openssl_pair(
                d_mix, version=(3, 6, 1, 0), crypto_kwargs={"version": (3, 5, 6, 0)}
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_mix, label="mix")
            self.assertIn("version mismatch", str(ctx.exception))

            # 4th-field mismatch 3.6.1.0 vs 3.6.1.1 rejected
            d_4th = root / "fourth"
            _write_valid_openssl_pair(
                d_4th, version=(3, 6, 1, 0), ssl_kwargs={"version": (3, 6, 1, 1)}
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_4th, label="fourth")
            self.assertIn("exact 4-part match required", str(ctx.exception))

            # Missing single DLL rejected
            d_miss = root / "missing"
            _write_valid_openssl_pair(d_miss, version=(3, 6, 1, 0))
            (d_miss / "libssl-3-x64.dll").unlink()
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_miss, label="missing")
            self.assertIn("missing required OpenSSL runtime DLL", str(ctx.exception))

            # Directory masquerading as DLL rejected
            (d_miss / "libssl-3-x64.dll").mkdir()
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_miss, label="dir-dll")
            self.assertIn("expected regular file", str(ctx.exception))

            # Symlinked DLL rejected
            d_sym = root / "sym"
            _write_valid_openssl_pair(d_sym, version=(3, 6, 1, 0))
            (d_sym / "libssl-3-x64.dll").unlink()
            try:
                os.symlink(d_old / "libssl-3-x64.dll", d_sym / "libssl-3-x64.dll")
                with self.assertRaises(SystemExit) as ctx:
                    builder.verify_openssl_dir_runtime(d_sym, label="sym")
                self.assertIn("symlink", str(ctx.exception))
            except OSError:
                (d_sym / "libssl-3-x64.dll").write_bytes((d_old / "libssl-3-x64.dll").read_bytes())
                orig_is_symlink = Path.is_symlink

                def fake_sym(self_path):
                    if self_path.name.lower() == "libssl-3-x64.dll" and self_path.parent == d_sym:
                        return True
                    return orig_is_symlink(self_path)

                with mock.patch.object(Path, "is_symlink", fake_sym):
                    with self.assertRaises(SystemExit) as ctx:
                        builder.verify_openssl_dir_runtime(d_sym, label="sym")
                self.assertIn("symlink", str(ctx.exception))

    def test_rejects_arm64_and_pe32_heterogeneous_binaries(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-arch-") as tmp:
            root = Path(tmp)
            d_arm = root / "arm64"
            _write_valid_openssl_pair(d_arm, version=(3, 6, 1, 0), crypto_kwargs={"machine": 0xAA64})
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_arm, label="arm64")
            self.assertIn("not AMD64 PE32+", str(ctx.exception))

            d_pe32 = root / "pe32"
            _write_valid_openssl_pair(
                d_pe32, version=(3, 6, 1, 0), crypto_kwargs={"machine": 0x014C, "magic": 0x10B}
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_pe32, label="pe32")
            self.assertIn("not AMD64 PE32+", str(ctx.exception))

    def test_rejects_malformed_versioninfo_variants(self):
        cases = (
            ("missing_version", {"version": None}, "lacks valid PE VersionInfo"),
            ("truncated_blob", {"rsrc_truncate_blob": True}, "smaller than minimum"),
            ("misaligned_blob", {"rsrc_blob_misalign": 2}, "not 4-byte aligned"),
            ("overlapping_span", {"rsrc_overlap_span": True}, "overlaps resource directory"),
            ("bad_wtype", {"rsrc_bad_wtype": True}, "wType"),
            ("bad_szkey", {"rsrc_bad_key": True}, "szKey"),
            ("bad_signature", {"rsrc_bad_sig": True}, "VS_FIXEDFILEINFO signature"),
            ("bad_wvalue_len", {"rsrc_bad_wvalue_len": True}, "wValueLength"),
        )
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-vi-") as tmp:
            root = Path(tmp)
            for name, kw, expected_substr in cases:
                with self.subTest(case=name):
                    d = root / name
                    _write_valid_openssl_pair(d, version=(3, 6, 1, 0), crypto_kwargs=kw)
                    with self.assertRaises(SystemExit) as ctx:
                        builder.verify_openssl_dir_runtime(d, label=name)
                    self.assertIn(expected_substr, str(ctx.exception))

    def test_rejects_bad_exports_and_validates_forwarder_chains(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-exp-") as tmp:
            root = Path(tmp)

            # Null EAT slot referenced by name
            d_null = root / "null_eat"
            _write_valid_openssl_pair(
                d_null, crypto_kwargs={"null_eat_exports": ("EVP_MD_CTX_get_size_ex",)}
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_null, label="null_eat")
            self.assertIn("null EAT address", str(ctx.exception))

            # Virtual zero-padding (has_raw_bytes=False) for required function export
            d_pad = root / "vpad"
            _write_valid_openssl_pair(
                d_pad, crypto_kwargs={"virtual_pad_exports": ("EVP_MD_CTX_get_size_ex",)}
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_pad, label="vpad")
            self.assertIn("executable section backed by raw file bytes", str(ctx.exception))

            # Required function export pointing to non-executable .rdata
            d_noexec = root / "noexec"
            _write_valid_openssl_pair(
                d_noexec, crypto_data_exports=("EVP_MD_CTX_get_size_ex",)
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_noexec, label="noexec")
            self.assertIn("executable section backed by raw file bytes", str(ctx.exception))

            # Out-of-SizeOfImage export RVA
            d_oob = root / "oob"
            _write_valid_openssl_pair(
                d_oob, crypto_kwargs={"out_of_image_exports": ("EVP_MD_CTX_get_size_ex",)}
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_oob, label="oob")
            self.assertIn("outside SizeOfImage", str(ctx.exception))

            # Unterminated forwarder string (no NUL inside export directory)
            d_unterm = root / "unterm"
            _write_valid_openssl_pair(
                d_unterm,
                crypto_kwargs={"unterminated_forwarder_exports": {"EVP_MD_CTX_get_size_ex": "helper.fn"}},
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_unterm, label="unterm")
            self.assertIn("unterminated export forwarder", str(ctx.exception))

            # Valid same-dir forwarder chain to executable .text passes
            d_fwd_ok = root / "fwd_ok"
            _write_valid_openssl_pair(
                d_fwd_ok,
                crypto_kwargs={"forwarder_exports": {"EVP_MD_CTX_get_size_ex": "helper.real_evp_size"}},
            )
            (d_fwd_ok / "helper.dll").write_bytes(build_rich_pe(exports=["real_evp_size"]))
            self.assertEqual(builder.verify_openssl_dir_runtime(d_fwd_ok, label="fwd_ok"), (3, 6, 1, 0))

            # Forwarder ending in non-executable section for required function export rejected
            d_fwd_noexec = root / "fwd_noexec"
            _write_valid_openssl_pair(
                d_fwd_noexec,
                crypto_kwargs={"forwarder_exports": {"EVP_MD_CTX_get_size_ex": "helper.data_only"}},
            )
            (d_fwd_noexec / "helper.dll").write_bytes(build_rich_pe(data_exports=["data_only"]))
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_fwd_noexec, label="fwd_noexec")
            self.assertIn("executable section backed by raw file bytes", str(ctx.exception))

            # Cyclic forwarder rejected
            d_cyc = root / "fwd_cyc"
            _write_valid_openssl_pair(
                d_cyc,
                crypto_kwargs={"forwarder_exports": {"EVP_MD_CTX_get_size_ex": "helper.loop_a"}},
            )
            (d_cyc / "helper.dll").write_bytes(
                build_rich_pe(forwarder_exports={"loop_a": "libcrypto-3-x64.EVP_MD_CTX_get_size_ex"})
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_cyc, label="fwd_cyc")
            self.assertIn("cycle", str(ctx.exception))

            # Forwarder targeting missing DLL rejected
            d_miss_fwd = root / "fwd_miss"
            _write_valid_openssl_pair(
                d_miss_fwd,
                crypto_kwargs={"forwarder_exports": {"EVP_MD_CTX_get_size_ex": "absent.fn"}},
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_miss_fwd, label="fwd_miss")
            self.assertIn("not packaged", str(ctx.exception))

    def test_rejects_missing_delay_ordinal_and_unparseable_consumer_imports(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-cons-") as tmp:
            root = Path(tmp)

            # Missing delay-loaded symbol rejected
            d_delay = root / "delay_miss"
            _write_valid_openssl_pair(d_delay, version=(3, 6, 1, 0))
            (d_delay / "zce.dll").write_bytes(
                build_rich_pe(delay_import_map={"libcrypto-3-x64.dll": ["EVP_nonexistent_delay"]})
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_delay, label="delay_miss")
            self.assertIn("EVP_nonexistent_delay", str(ctx.exception))

            # Missing ordinal import rejected
            d_ord = root / "ord_miss"
            _write_valid_openssl_pair(d_ord, version=(3, 6, 1, 0))
            (d_ord / "zce.dll").write_bytes(
                build_rich_pe(normal_ordinal_map={"libcrypto-3-x64.dll": [999]})
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_ord, label="ord_miss")
            self.assertIn("#999", str(ctx.exception))

            # Bound import lacking ILT -> fail-closed
            d_bound = root / "bound_no_ilt"
            _write_valid_openssl_pair(d_bound, version=(3, 6, 1, 0))
            (d_bound / "zce.dll").write_bytes(
                build_rich_pe(
                    normal_import_map={"libcrypto-3-x64.dll": ["OPENSSL_init_crypto"]},
                    bound_import_without_ilt=True,
                )
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_bound, label="bound")
            self.assertIn("lacks OriginalFirstThunk", str(ctx.exception))

            # Delay import lacking pINT -> fail-closed
            d_noint = root / "delay_no_int"
            _write_valid_openssl_pair(d_noint, version=(3, 6, 1, 0))
            (d_noint / "zce.dll").write_bytes(
                build_rich_pe(
                    delay_import_map={"libcrypto-3-x64.dll": ["OPENSSL_init_crypto"]},
                    delay_missing_int=True,
                )
            )
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_openssl_dir_runtime(d_noint, label="noint")
            self.assertIn("no Import Name Table", str(ctx.exception))

    def test_module_duplicate_guard_and_winpy_vs_stock_python_consumers(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-ssl-stage-") as tmp:
            root = Path(tmp)
            stage_root = root / "stage"
            host_dir = stage_root / "KeelBaseServer" / "Host"
            guard_dir = stage_root / "KeelBaseServer" / Path(*builder.GUARD_PREFIX.rstrip("/").split("/"))
            _write_valid_openssl_pair(host_dir, version=(3, 6, 1, 0))
            _write_valid_openssl_pair(guard_dir, version=(3, 6, 1, 0))

            # 1. Duplicate libcrypto-3-x64.dll under Host/modules/KeelSim/ or WinPy313/Lib/ is rejected.
            for stray in (
                "Host/modules/KeelSim/libcrypto-3-x64.dll",
                "Host/modules/WinPy313/python/Lib/libcrypto-3-x64.dll",
            ):
                with self.subTest(stray=stray):
                    with self.assertRaises(SystemExit) as ctx:
                        builder.check_forbidden_module_openssl_members([stray], context="KeelSim.7z")
                    self.assertIn("duplicate or stray OpenSSL DLL", str(ctx.exception))

            # Protected worker directory under Host/modules/KeelBase/guarded/release/ IS allowed.
            builder.check_forbidden_module_openssl_members(
                [
                    builder.GUARD_PREFIX + "libcrypto-3-x64.dll",
                    builder.GUARD_PREFIX + "libssl-3-x64.dll",
                ],
                context="KeelBaseServer.7z",
            )

            # 2. Stock python.org KeelSim naming (libcrypto-3.dll / libssl-3.dll) validates against sibling DLLs/.
            dlls_dir = stage_root / "KeelSim" / "Host" / "modules" / "WinPy313" / "python" / "DLLs"
            dlls_dir.mkdir(parents=True)
            (dlls_dir / "libcrypto-3.dll").write_bytes(
                build_rich_pe(version=(3, 5, 6, 0), exports=["EVP_MD_CTX_get_size_ex"])
            )
            (dlls_dir / "libssl-3.dll").write_bytes(
                build_rich_pe(version=(3, 5, 6, 0), exports=["SSL_SESSION_get_time_ex"])
            )
            (dlls_dir / "_ssl.pyd").write_bytes(
                build_rich_pe(
                    normal_import_map={
                        "libcrypto-3.dll": ["EVP_MD_CTX_get_size_ex"],
                        "libssl-3.dll": ["SSL_SESSION_get_time_ex"],
                    }
                )
            )
            (dlls_dir / "_hashlib.pyd").write_bytes(
                build_rich_pe(normal_import_map={"libcrypto-3.dll": ["EVP_MD_CTX_get_size_ex"]})
            )
            comps = [
                builder.Component(
                    "KeelBaseServer.7z",
                    160,
                    {
                        "Host/libcrypto-3-x64.dll": host_dir / "libcrypto-3-x64.dll",
                        "Host/libssl-3-x64.dll": host_dir / "libssl-3-x64.dll",
                        builder.GUARD_PREFIX + "libcrypto-3-x64.dll": guard_dir / "libcrypto-3-x64.dll",
                        builder.GUARD_PREFIX + "libssl-3-x64.dll": guard_dir / "libssl-3-x64.dll",
                    },
                ),
            ]
            builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)

            # 3. WinPython naming (_ssl.pyd importing libcrypto-3-x64.dll / libssl-3-x64.dll) validates against Host/.
            (dlls_dir / "_ssl.pyd").write_bytes(
                build_rich_pe(
                    normal_import_map={
                        "libcrypto-3-x64.dll": ["EVP_MD_CTX_get_size_ex"],
                        "libssl-3-x64.dll": ["SSL_SESSION_get_time_ex"],
                    }
                )
            )
            builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)

            # Missing symbol imported by WinPython _ssl.pyd fails closed against Host/.
            (dlls_dir / "_ssl.pyd").write_bytes(
                build_rich_pe(normal_import_map={"libssl-3-x64.dll": ["SSL_missing_winpy_sym"]})
            )
            with self.assertRaises(SystemExit) as ctx2:
                builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("SSL_missing_winpy_sym", str(ctx2.exception))

            # Restore valid _ssl.pyd, then test guarded/release version mismatch vs Host/.
            (dlls_dir / "_ssl.pyd").write_bytes(
                build_rich_pe(normal_import_map={"libssl-3-x64.dll": ["SSL_SESSION_get_time_ex"]})
            )
            _write_valid_openssl_pair(guard_dir, version=(3, 5, 6, 0))
            with self.assertRaises(SystemExit) as ctx3:
                builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("does not match Host/ version", str(ctx3.exception))

    def test_live_workspace_keelhost_release_openssl_361(self):
        ws = builder.find_workspace(REPO_ROOT)
        if ws is None:
            ws = Path(r"D:\Github\cxxproj")
        release_dir = ws / "hosts" / "KeelHost" / "bin" / "x64" / "Release"
        if not (release_dir / "libcrypto-3-x64.dll").is_file():
            # Fallback to synthetic 3.6.1 validation when run in a minimal CI checkout without built binaries.
            with tempfile.TemporaryDirectory(prefix="keelsetup-live-fallback-") as tmp:
                fb = Path(tmp)
                _write_valid_openssl_pair(fb, version=(3, 6, 1, 0))
                self.assertGreaterEqual(builder.verify_openssl_dir_runtime(fb, label="ci-fallback")[:3], (3, 5, 6))
            return

        ver = builder.verify_openssl_dir_runtime(release_dir, label="live-KeelHost-Release")
        self.assertEqual(len(ver), 4)
        self.assertGreaterEqual(ver[:3], builder.MIN_OPENSSL_VERSION)

    def test_collect_components_resolves_paired_openssl_and_rejects_stage_drift(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-collect-ssl-") as tmp:
            root = Path(tmp)
            release_dir = root / "hosts" / "KeelHost" / "bin" / "x64" / "Release"
            host_dir = root / "hosts" / "KeelHost" / "bin" / "x64" / "KeelHost"
            _write_valid_openssl_pair(release_dir, version=(3, 6, 1, 0))
            host_dir.mkdir(parents=True)
            for name in builder.HOST_FILES:
                if name.lower() not in {d.lower() for d in builder.OPENSSL_DLLS}:
                    (host_dir / name).write_bytes(b"MZ")
            py_dir = root / "py313"
            (py_dir / "Lib" / "encodings").mkdir(parents=True)
            (py_dir / "Lib" / "encodings" / "__init__.py").write_text("", encoding="utf-8")
            (py_dir / "DLLs").mkdir(parents=True)
            (py_dir / "python313.dll").write_bytes(b"MZ")
            (py_dir / "python3.dll").write_bytes(b"MZ")
            (py_dir / "LICENSE.txt").write_text("ok", encoding="utf-8")
            deck_dir = root / "deck"
            (deck_dir / "plugins").mkdir(parents=True)
            args = types.SimpleNamespace(
                host_dir=host_dir,
                module_dir=host_dir / "modules" / "KeelBase",
                keelsim_dir=host_dir / "modules" / "KeelSim",
                keeltrace_dir=host_dir / "modules" / "KeelTrace",
                kbase_bin=root / "kbase_bin",
                kbasecli=None,
                deck_dir=deck_dir,
                host_config=root / "keelhost.xml",
                opc_dir=root / "opc",
                vc_redist=root / "vc_redist.x64.exe",
                python_dir=py_dir,
                guard_host_lib_dir=None,
            )
            comps = builder.collect_components(args)
            server = next(c for c in comps if c.archive == "KeelBaseServer.7z")
            self.assertEqual(server.files["Host/libcrypto-3-x64.dll"], release_dir / "libcrypto-3-x64.dll")
            self.assertEqual(server.files["Host/libssl-3-x64.dll"], release_dir / "libssl-3-x64.dll")

            # Stale 3.0.10 left in KeelHost stage while Release has 3.6.1 -> fail closed.
            _write_valid_openssl_pair(host_dir, version=(3, 0, 10, 0))
            with self.assertRaises(SystemExit) as ctx:
                builder.collect_components(args)
            self.assertIn("mismatch", str(ctx.exception))

    def test_staged_module_disk_scan_fails_closed_on_root_and_subdir_permission_error(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-scan-perm-") as tmp:
            root = Path(tmp)
            stage_root = root / "stage"
            host_dir = stage_root / "KeelBaseServer" / "Host"
            _write_valid_openssl_pair(host_dir, version=(3, 6, 1, 0))
            sim_mod_dir = stage_root / "KeelSim" / "Host" / "modules" / "KeelSim"
            sim_mod_dir.mkdir(parents=True)
            # Stray OpenSSL DLL hidden inside KeelSim module dir on disk.
            (sim_mod_dir / "libcrypto-3-x64.dll").write_bytes((host_dir / "libcrypto-3-x64.dll").read_bytes())

            comps = [
                builder.Component(
                    "KeelBaseServer.7z",
                    160,
                    {
                        "Host/libcrypto-3-x64.dll": host_dir / "libcrypto-3-x64.dll",
                        "Host/libssl-3-x64.dll": host_dir / "libssl-3-x64.dll",
                    },
                ),
                builder.Component("KeelSim.7z", 162, {}),
            ]

            orig_scandir = os.scandir
            sim_modules_root = stage_root / "KeelSim" / "Host" / "modules"

            # Subdirectory scan PermissionError must fail closed, never report passed.
            def deny_subdir(path="."):
                if Path(path) == sim_mod_dir:
                    raise PermissionError("access denied on subdir")
                return orig_scandir(path)

            with mock.patch.object(os, "scandir", side_effect=deny_subdir):
                with self.assertRaises(SystemExit) as ctx_sub:
                    builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("failed to scan directory", str(ctx_sub.exception))

            # Root modules directory scan PermissionError must also fail closed.
            def deny_root(path="."):
                if Path(path) == sim_modules_root:
                    raise PermissionError("access denied on root")
                return orig_scandir(path)

            with mock.patch.object(os, "scandir", side_effect=deny_root):
                with self.assertRaises(SystemExit) as ctx_root:
                    builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("failed to scan directory", str(ctx_root.exception))

            # Root lstat PermissionError must fail closed (distinct from FileNotFoundError).
            orig_lstat = os.lstat

            def deny_lstat(path, *a, **kw):
                if Path(path) == sim_modules_root:
                    raise PermissionError("lstat denied")
                return orig_lstat(path, *a, **kw)

            with mock.patch.object(os, "lstat", side_effect=deny_lstat):
                with self.assertRaises(SystemExit) as ctx_lstat:
                    builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("failed to inspect directory", str(ctx_lstat.exception))

            # Once readable, stray DLL is caught by the duplicate-module check.
            with self.assertRaises(SystemExit) as ctx_dup:
                builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("duplicate or stray OpenSSL DLL", str(ctx_dup.exception))

    def test_winpy313_scans_all_pe_consumers_including_extra_dll_and_ignores_non_openssl3(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-winpy-extra-") as tmp:
            root = Path(tmp)
            stage_root = root / "stage"
            host_dir = stage_root / "KeelBaseServer" / "Host"
            _write_valid_openssl_pair(host_dir, version=(3, 6, 1, 0))
            dlls_dir = stage_root / "KeelSim" / "Host" / "modules" / "WinPy313" / "python" / "DLLs"
            dlls_dir.mkdir(parents=True)
            extra_dll = dlls_dir / "extra.dll"
            extra_dll.write_bytes(
                build_rich_pe(normal_import_map={"libcrypto-3-x64.dll": ["MISSING_FUNCTION"]})
            )
            comps = [
                builder.Component(
                    "KeelBaseServer.7z",
                    160,
                    {
                        "Host/libcrypto-3-x64.dll": host_dir / "libcrypto-3-x64.dll",
                        "Host/libssl-3-x64.dll": host_dir / "libssl-3-x64.dll",
                    },
                ),
                builder.Component(
                    "KeelSim.7z",
                    162,
                    {"Host/modules/WinPy313/python/DLLs/extra.dll": extra_dll},
                ),
            ]

            # Arbitrary extra.dll importing missing symbol from libcrypto-3-x64.dll MUST be rejected.
            with self.assertRaises(SystemExit) as ctx:
                builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("MISSING_FUNCTION", str(ctx.exception))

            # Valid x64 import + unrelated non-OpenSSL-3 library names (1.1 / delvewheel hash) pass.
            extra_dll.write_bytes(
                build_rich_pe(normal_import_map={"libcrypto-3-x64.dll": ["EVP_MD_CTX_get_size_ex"]})
            )
            (dlls_dir / "thirdparty_v11.dll").write_bytes(
                build_rich_pe(
                    normal_import_map={
                        "libcrypto-1_1-x64.dll": ["EVP_sha256"],
                        "libcrypto-3-x64-deadbeef.dll": ["EVP_sha256"],
                    }
                )
            )
            builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)

            # Arbitrary extra_stock.dll importing missing symbol from stock libcrypto-3.dll MUST be rejected.
            (dlls_dir / "libcrypto-3.dll").write_bytes(
                build_rich_pe(version=(3, 5, 6, 0), exports=["EVP_MD_CTX_get_size_ex"])
            )
            (dlls_dir / "extra_stock.dll").write_bytes(
                build_rich_pe(normal_import_map={"libcrypto-3.dll": ["MISSING_STOCK_FUNC"]})
            )
            with self.assertRaises(SystemExit) as ctx_stock:
                builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("MISSING_STOCK_FUNC", str(ctx_stock.exception))

    def test_winpy313_dlls_local_paired_x64_openssl_passes_361_and_rejects_3010_or_partial(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-winpy-x64-") as tmp:
            root = Path(tmp)
            stage_root = root / "stage"
            host_dir = stage_root / "KeelBaseServer" / "Host"
            dlls_dir = stage_root / "KeelSim" / "Host" / "modules" / "WinPy313" / "python" / "DLLs"
            _write_valid_openssl_pair(host_dir, version=(3, 6, 1, 0))
            _write_valid_openssl_pair(dlls_dir, version=(3, 6, 1, 0))
            (dlls_dir / "_ssl.pyd").write_bytes(
                build_rich_pe(
                    normal_import_map={
                        "libcrypto-3-x64.dll": ["EVP_MD_CTX_get_size_ex"],
                        "libssl-3-x64.dll": ["SSL_SESSION_get_time_ex"],
                    }
                )
            )
            comps = [
                builder.Component(
                    "KeelBaseServer.7z",
                    160,
                    {
                        "Host/libcrypto-3-x64.dll": host_dir / "libcrypto-3-x64.dll",
                        "Host/libssl-3-x64.dll": host_dir / "libssl-3-x64.dll",
                    },
                ),
                builder.Component(
                    "KeelSim.7z",
                    162,
                    {
                        "Host/modules/WinPy313/python/DLLs/libcrypto-3-x64.dll": dlls_dir / "libcrypto-3-x64.dll",
                        "Host/modules/WinPy313/python/DLLs/libssl-3-x64.dll": dlls_dir / "libssl-3-x64.dll",
                        "Host/modules/WinPy313/python/DLLs/_ssl.pyd": dlls_dir / "_ssl.pyd",
                    },
                ),
            ]
            # Paired valid 3.6.1.0 in BOTH Host/ and WinPy313/python/DLLs/ passes manifest + staged gate.
            builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)

            # Stale 3.0.10.0 inside WinPy313/python/DLLs/ while Host/ is 3.6.1.0 -> rejected.
            _write_valid_openssl_pair(dlls_dir, version=(3, 0, 10, 0))
            with self.assertRaises(SystemExit) as ctx_old:
                builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("below minimum 3.5.6", str(ctx_old.exception))

            # Single-sided x64 DLL inside WinPy313/python/DLLs/ (missing libssl-3-x64.dll) -> rejected.
            _write_valid_openssl_pair(dlls_dir, version=(3, 6, 1, 0))
            (dlls_dir / "libssl-3-x64.dll").unlink()
            with self.assertRaises(SystemExit) as ctx_partial:
                builder.verify_staged_openssl_runtime(comps, stage_root=stage_root)
            self.assertIn("missing required OpenSSL runtime DLL", str(ctx_partial.exception))


if __name__ == "__main__":
    unittest.main()
