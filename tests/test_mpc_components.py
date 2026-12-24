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

    def wheel(self, parent, v, payload):
        module = parent / "tsdbpy"
        info = parent / f"tsdbpy-{v}.dist-info"
        module.mkdir(parents=True)
        info.mkdir()
        (module / "__init__.py").write_bytes(payload)
        (info / "METADATA").write_text(f"Name: tsdbpy\nVersion: {v}\n")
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


if __name__ == "__main__":
    unittest.main()
