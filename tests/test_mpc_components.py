import base64
import hashlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import mpc_components as m


class ComponentTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_integrated_manifest_and_archive(self):
        vendor = self.root / "vendor"
        packed = self.root / "packed/TaiJiDataClient"
        for folder in (vendor, packed):
            for name in m.CLIENT_FILES:
                path = folder / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(name)
        def unpack(archive, dest, masks):
            import shutil
            shutil.copytree(vendor if not masks else packed.parent, dest)
        with patch.object(m, "catalog", return_value=["TaiJiDataClient-win-" + mode + "-20261125.7z"
                                                    for mode in ("integrated", "standalone")]), \
                patch.object(m, "fetch"), patch.object(m, "extract", side_effect=unpack):
            for archive in ("Win32.7z", "TaiJiDataClient.7z"):
                m.verify_client(self.root, archive, self.root)
            (packed / "msvcp140_2.dll").write_text("wrong")
            with self.assertRaisesRegex(ValueError, "msvcp140_2"):
                m.verify_client(self.root, "Win32.7z", self.root)
            (packed / "msvcp140_2.dll").unlink()
            with self.assertRaisesRegex(ValueError, "manifest"):
                m.verify_client(self.root, "TaiJiDataClient.7z", self.root)

    def test_new_dll_rolled_back(self):
        src, dst = self.root / "vendor", self.root / "new.dll"
        src.write_bytes(b"data")
        with self.assertRaises(FileNotFoundError):
            m.apply_changes([(src, dst), (self.root / "missing", self.root / "other")], self.root)
        self.assertFalse(dst.exists())

    def test_exact_pair_and_numeric_selection(self):
        names = ["TaijiPYSim-v" + v + "-win-" + mode + ".7z"
                 for mode in ("standalone", "integrated") for v in ("2.9.0", "2.10.0", "3.0.0")]
        self.assertIn("v2.10.0", m.latest(names, True)[0])
        a = "TaiJiDataClient-win-integrated-20261125.7z"
        b = a.replace("integrated", "standalone")
        self.assertEqual(m.latest([b, a, a.replace("win", "linux")]), (a, b))
        with self.assertRaises(ValueError):
            m.latest([a, b.replace("1125", "1104")])

    def test_bad_download_never_replaces_cache(self):
        digest = hashlib.sha256(b"good").hexdigest()
        def remote(command, output=None):
            if command.startswith("sha256sum"):
                return digest.encode()
            output.write(b"truncated")
        with patch.object(m, "remote", remote), self.assertRaisesRegex(ValueError, "SHA256"):
            m.fetch("Tai-Ji Data", "example.7z", self.root)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_architecture_mismatch(self):
        exe = self.root / "sample.exe"
        exe.write_bytes(b"MZ" + bytes(58) + (64).to_bytes(4, "little") + b"PE\0\0\x4c\x01")
        m.machine(exe, 0x14c)
        with self.assertRaisesRegex(ValueError, "architecture"):
            m.machine(exe, 0x8664)

    def test_rollback(self):
        src, a, b = (self.root / p for p in ("new", "a", "b"))
        for p in (src, a, b):
            p.write_text(p.name)
        with self.assertRaises(OSError):
            m.apply_changes([(src, a), (self.root / "missing", b)], self.root)
        self.assertEqual((a.read_text(), b.read_text()), ("a", "b"))

    def wheel(self, parent, v, payload, extra=""):
        module = parent / "tsdbpy"
        info = parent / f"tsdbpy-{v}.dist-info"
        module.mkdir(parents=True)
        info.mkdir()
        (module / "__init__.py").write_bytes(payload)
        (info / "METADATA").write_text(f"Name: tsdbpy\nVersion: {v}\n{extra}")
        (info / "WHEEL").write_text("Tag: py3-none-any\n")
        lines = []
        for p in parent.rglob("*"):
            if p.is_file():
                h = base64.urlsafe_b64encode(hashlib.sha256(p.read_bytes()).digest()).decode().rstrip("=")
                lines.append(f"{p.relative_to(parent).as_posix()},sha256={h},{p.stat().st_size}")
        (info / "RECORD").write_text("\n".join(lines))

    def test_modified_or_unmanaged_files_fail_closed(self):
        self.wheel(self.root, "0.3.3", b"original")
        config = self.root / "tsdbpy" / "config.ini"
        config.write_bytes(b"custom")
        with self.assertRaisesRegex(ValueError, "Unmanaged"):
            m.distribution(self.root, "tsdbpy", "tsdbpy")
        self.assertEqual(config.read_bytes(), b"custom")
        config.unlink()
        (self.root / "tsdbpy" / "__init__.py").write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "RECORD mismatch"):
            m.distribution(self.root, "tsdbpy", "tsdbpy")

    @patch.object(m, "CLIENT", {"tsdbpy": "tsdbpy"})
    @patch.object(m, "SIM", {})
    def test_real_archive_upgrade_idempotence_and_downgrade(self):
        old = self.root / "stage"
        archive = self.root / "WinPy313.7z"
        self.wheel(old / m.SITE, "0.3.3", b"old")
        self.wheel(self.root / "remote", "0.3.10", b"new")
        config = old / "WinPy313/config.ini"
        config.write_bytes(b"user")
        m.seven("a", archive, "WinPy313", cwd=old)
        with tempfile.TemporaryDirectory() as tmp:
            staged = m.sync_winpy(archive, {"tsdbpy": self.root / "remote"}, Path(tmp))
            self.assertIsNotNone(staged)
            m.apply_changes([(staged, archive)], Path(tmp))
        m.extract(archive, self.root / "readback", ["WinPy313"])
        self.assertEqual((self.root / "readback/WinPy313/config.ini").read_bytes(), b"user")
        for source in (self.root / "remote", old / m.SITE):
            with tempfile.TemporaryDirectory() as tmp:
                self.assertIsNone(m.sync_winpy(archive, {"tsdbpy": source}, Path(tmp)))

    @patch.object(m, "CLIENT", {"tsdbpy": "tsdbpy"})
    @patch.object(m, "SIM", {})
    def test_rebuild_keeps_prior_archive_on_downgrade_or_same_version_drift(self):
        prior = self.root / "prior.7z"
        candidate = self.root / "WinPy313.7z"
        for archive, folder, v in ((prior, "published", "0.3.12"), (candidate, "stage", "0.3.3")):
            base = self.root / folder
            self.wheel(base / m.SITE, v, b"library")
            m.seven("a", archive, "WinPy313", cwd=base)
        before = (m.sha(prior), m.sha(candidate))
        for v in ("0.3.10", "0.3.12", "0.3.13"):
            src = self.root / v
            self.wheel(src, v, b"other")
            with tempfile.TemporaryDirectory() as work:
                if v != "0.3.13":
                    with self.assertRaisesRegex(ValueError, "downgrade|same version"):
                        m.sync_winpy(candidate, {"tsdbpy": src}, Path(work), prior)
                else:
                    verified = m.sync_winpy(candidate, {"tsdbpy": src}, Path(work), prior)
                    self.assertTrue(verified.is_file())
                self.assertEqual((m.sha(prior), m.sha(candidate)), before)

    @patch.object(m, "CLIENT", {"tsdbpy": "tsdbpy"})
    @patch.object(m, "SIM", {})
    def test_equal_version_still_checks_dependencies(self):
        stage = self.root / "stage"
        archive = self.root / "WinPy313.7z"
        self.wheel(stage / m.SITE, "0.3.3", b"library")
        m.seven("a", archive, "WinPy313", cwd=stage)
        for field in ("Requires-Dist: newlib>=9", "Requires-Python: >=3.14"):
            with tempfile.TemporaryDirectory() as tmp:
                src = Path(tmp) / "remote"
                self.wheel(src, "0.3.3", b"library", field)
                with self.assertRaisesRegex(ValueError, "dependency contract"):
                    m.sync_winpy(archive, {"tsdbpy": src}, Path(tmp))

    def test_rollback_on_cleanup_error_after_replace(self):
        source = self.root / "source"
        dest = self.root / "target"
        source.write_bytes(b"new")
        dest.write_bytes(b"old")
        original = tempfile.TemporaryDirectory.cleanup

        def fail_after_cleanup(work):
            original(work)
            raise PermissionError("injected cleanup error")

        with patch.object(tempfile.TemporaryDirectory, "cleanup", fail_after_cleanup):
            with self.assertRaisesRegex(PermissionError, "cleanup"):
                m.apply_changes([(source, dest)], self.root)
        self.assertEqual(dest.read_bytes(), b"old")


if __name__ == "__main__":
    unittest.main()
