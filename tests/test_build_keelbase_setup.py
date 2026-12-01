#!/usr/bin/env python3
"""Unit tests for projects/KeelBaseSetup/build_KeelBaseSetup.py."""

import hashlib
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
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

    def test_rejects_missing_guard_override_dir_with_resolved_path(self):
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
            finally:
                os.chdir(old_cwd)


class BuildLockTest(unittest.TestCase):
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
                    [sys.executable, "-c", probe],
                    capture_output=True, encoding="utf-8", errors="replace", timeout=15,
                )
                self.assertNotEqual(contended.returncode, 0)
                self.assertIn("Another KeelBaseSetup build is already running", contended.stderr)

            released = subprocess.run(
                [sys.executable, "-c", probe],
                capture_output=True, encoding="utf-8", errors="replace", timeout=15,
            )
            self.assertEqual(released.returncode, 0, released.stderr)
            self.assertIn("ACQUIRED", released.stdout)


class ProtectedEngineImportCheckTest(unittest.TestCase):
    def test_accepts_satisfied_imports_and_rejects_missing_dll(self):
        with tempfile.TemporaryDirectory(prefix="keelsetup-imp-") as tmp:
            root = Path(tmp)
            guard_root = root / "host-input"
            guard_root.mkdir()
            (guard_root / "zce.dll").write_bytes(b"")
            (guard_root / "libpq.dll").write_bytes(b"")
            sys_dir = root / "System32"
            sys_dir.mkdir()
            (sys_dir / "KERNEL32.dll").write_bytes(b"")
            engine = root / "kh_keelbase.dll"
            engine.write_bytes(b"MZ")

            with mock.patch.object(
                builder, "pe_imports",
                return_value=["KERNEL32.dll", "zce.dll", "libpq.dll", "VCRUNTIME140.dll"],
            ):
                builder.check_protected_engine_imports(engine, guard_root, system_dir=sys_dir)

            with mock.patch.object(
                builder, "pe_imports",
                return_value=["KERNEL32.dll", "zce.dll", "missing_extra.dll"],
            ):
                with self.assertRaises(SystemExit) as ctx:
                    builder.check_protected_engine_imports(engine, guard_root, system_dir=sys_dir)
                self.assertIn("missing_extra.dll", str(ctx.exception))


class SubprocessEncodingAndDiagnosticsTest(unittest.TestCase):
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


if __name__ == "__main__":
    unittest.main()
