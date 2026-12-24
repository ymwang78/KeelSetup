#!/usr/bin/env python3
"""Unit tests for projects/FrontAPCSetup/build_FrontAPCSetup.py: the checks around the KeelBase root
key and the module-check directory (review round 1 of #40). Only fake files: no key is read."""

import contextlib
import hashlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import types
import unittest
from unittest import mock


REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "projects" / "FrontAPCSetup" / "build_FrontAPCSetup.py"


def load_builder_module():
    spec = importlib.util.spec_from_file_location("build_FrontAPCSetup", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


builder = load_builder_module()

FAKE_PUBLIC_KEY = "04" + "ab" * 64


class ModuleCheckDirTest(unittest.TestCase):
    def test_verify_dir_keeps_what_was_there(self):
        with tempfile.TemporaryDirectory() as verify:
            foreign = Path(verify) / "_check" / "keep.txt"   # KeelBaseSetup's name, or a user's file
            foreign.parent.mkdir()
            foreign.write_text("not ours")
            with builder.module_check_dir(Path(verify) / "stage", verify) as check_root:
                self.assertNotEqual(check_root.parent, Path(verify))
                self.assertEqual(check_root.parent.parent, Path(verify))
                check_root.mkdir()
                (check_root / "Host.txt").write_text("x")
            self.assertTrue(foreign.is_file())
            self.assertEqual(sorted(p.name for p in Path(verify).iterdir()), ["_check"])

    def test_concurrent_checks_get_their_own_directories(self):
        with tempfile.TemporaryDirectory() as verify:
            seen, barrier = [], threading.Barrier(2)

            def run():
                with builder.module_check_dir(None, verify) as check_root:
                    check_root.mkdir()
                    seen.append(check_root)
                    barrier.wait(timeout=10)

            threads = [threading.Thread(target=run) for _ in range(2)]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join()
            self.assertEqual(len(set(seen)), 2)
            self.assertEqual(list(Path(verify).iterdir()), [])

    def test_stage_check_dir_is_removed(self):
        with tempfile.TemporaryDirectory() as stage:
            with builder.module_check_dir(stage, None) as check_root:
                self.assertEqual(check_root, Path(stage) / "_check")
                check_root.mkdir()
            self.assertFalse((Path(stage) / "_check").exists())


class SecretInputTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.key_dir = self.root / "keys"
        self.key_dir.mkdir()
        self.key = self.key_dir / "root.key"
        self.key.write_bytes(b"\x30\x77 fake key bytes, not a key")

    def tearDown(self):
        self.tmp.cleanup()

    def test_key_inside_a_build_directory_is_refused_without_naming_it(self):
        deck = self.root / "deck"
        (deck / "license").mkdir(parents=True)
        inside = deck / "license" / "root.der"
        inside.write_bytes(self.key.read_bytes())
        for secret, places in ((inside, {"--deck-dir": deck}), (self.key, {"the stage": self.key_dir})):
            with self.assertRaises(SystemExit) as raised:
                builder.check_secret_input_location(secret, places)
            self.assertNotIn(secret.name, str(raised.exception.code))
        builder.check_secret_input_location(self.key, {"--deck-dir": deck, "the stage": self.root / "stage"})

    def test_packed_copy_of_the_key_is_refused(self):
        renamed = self.root / "notice.txt"
        renamed.write_bytes(self.key.read_bytes())     # the key under an innocent name
        link = self.root / "linked.txt"
        os.link(self.key, link)                        # the key itself
        for source in (renamed, link):
            components = [builder.Component("KeelDeck.7z", 162, {"Deck/license/notice.txt": source})]
            with self.assertRaises(SystemExit) as raised:
                builder.check_no_secret_inputs(components, self.key)
            self.assertIn("root key", str(raised.exception.code))
            self.assertNotIn(str(self.key), str(raised.exception.code))

    def test_key_and_certificate_files_are_never_packed(self):
        for name in ("signer.pem", "kbase.lic", "kbase.dongle", "release.pfx", "root.der"):
            source = self.root / name
            source.write_text("x")
            components = [builder.Component("FrontAPCServer.7z", 160, {f"Host/{name}": source})]
            with self.assertRaises(SystemExit):
                builder.check_no_secret_inputs(components)
        notice = self.root / "README.md"
        notice.write_text("notice")
        builder.check_no_secret_inputs([builder.Component("KeelDeck.7z", 162, {"Deck/license/README.md": notice})], self.key)

    def test_unreadable_key_fails_without_naming_it(self):
        # Review round 2 (P2): reading the key (os.stat, read_bytes) fails with a fixed message, the
        # OSError (which names the file) not chained.
        missing = Path("Z:/nonexistent/FAKE_REVIEW_INPUT.der")
        notice = self.root / "README.md"
        notice.write_text("notice")
        components = [builder.Component("KeelDeck.7z", 162, {"Deck/license/README.md": notice})]
        calls = (lambda: builder.check_no_secret_inputs(components, missing),
                 lambda: builder.check_secret_file_inputs(missing, {"--qwt-dll": notice}))
        for call in calls:
            with self.assertRaises(SystemExit) as raised:
                call()
            message = str(raised.exception.code)
            self.assertIn("cannot be read", message)
            self.assertNotIn("FAKE_REVIEW_INPUT", message)
            self.assertIsNone(raised.exception.__cause__)
            self.assertTrue(raised.exception.__suppress_context__)
        with mock.patch.object(builder.Path, "read_bytes", side_effect=PermissionError(13, "denied", str(self.key))):
            with self.assertRaises(SystemExit) as raised:
                builder.check_no_secret_inputs(components, self.key)
            self.assertNotIn(self.key.name, str(raised.exception.code))
            self.assertTrue(raised.exception.__suppress_context__)

    def test_file_inputs_are_checked_before_copying(self):
        # Review round 2 (P3): --qwt-dll and the other single files: not the key, not key-like.
        qwt = self.root / "libQWT.dll"
        qwt.write_bytes(self.key.read_bytes())
        with self.assertRaises(SystemExit) as raised:
            builder.check_secret_file_inputs(self.key, {"--qwt-dll": qwt, "--modeler-ts": None})
        self.assertIn("--qwt-dll", str(raised.exception.code))
        self.assertNotIn(str(self.key), str(raised.exception.code))
        signer = self.root / "signer.pem"
        signer.write_text("x")
        with self.assertRaises(SystemExit):
            builder.check_secret_file_inputs(None, {"--host-config": signer})
        qwt.write_bytes(b"MZ not the key")
        builder.check_secret_file_inputs(self.key, {"--qwt-dll": qwt})

    def test_key_given_as_a_single_file_input_is_refused_without_naming_it(self):
        # Review round 3 (P2): the key itself as --host-config: the message names the option, not
        # the path, whichever check catches it (identity, or the suffix without a key to compare).
        cases = [("FAKE_REVIEW_INPUT.der", True), ("FAKE_REVIEW_INPUT.der", False),
                 ("FAKE_REVIEW_INPUT.key", True), ("FAKE_REVIEW_INPUT.key", False),
                 ("FAKE_REVIEW_INPUT.xml", True)]
        for name, with_secret in cases:
            key = self.root / name
            key.write_text("placeholder, not a key")
            with self.assertRaises(SystemExit, msg=name) as raised:
                builder.check_secret_file_inputs(key if with_secret else None, {"--host-config": key})
            message = str(raised.exception.code)
            self.assertIn("--host-config", message)
            self.assertNotIn("FAKE_REVIEW_INPUT", message)
            self.assertNotIn(str(self.root), message)

    def test_location_error_does_not_name_the_directory(self):
        with self.assertRaises(SystemExit) as raised:
            builder.check_secret_input_location(self.key, {"--deck-dir": self.key_dir})
        self.assertIn("--deck-dir", str(raised.exception.code))
        self.assertNotIn(str(self.key_dir), str(raised.exception.code))

    def test_workspace_naming_the_key_is_refused_without_naming_it(self):
        # Review round 4 (P2): --workspace naming the key: the directories derived from it
        # (--host-dir and the rest) contain the key's path, and their errors must not show it.
        fake = self.root / "FAKE_REVIEW_INPUT.der"
        fake.write_text("placeholder, not a key")
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit):
            builder.parse_args(["--workspace", str(fake), "--guard-root-der", str(fake),
                                "--modeler-exe", str(self.root / "m.exe"), "--vc-redist", str(self.root / "vc.exe")])
        self.assertIn("--host-dir is not a directory", stderr.getvalue())
        self.assertNotIn("FAKE_REVIEW_INPUT", stderr.getvalue())
        self.assertNotIn(str(self.root), stderr.getvalue())

    def test_path_errors_name_the_path_in_a_development_build(self):
        stderr = io.StringIO()
        missing = self.root / "no-host"
        with contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit):
            builder.parse_args(["--workspace", self.tmp.name, "--development-no-guard", "--host-dir", str(missing),
                                "--modeler-exe", str(self.root / "m.exe"), "--vc-redist", str(self.root / "vc.exe")])
        self.assertIn(str(missing), stderr.getvalue())

    def test_directory_option_naming_the_key_is_refused_without_naming_it(self):
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit):
            builder.parse_args(["--workspace", self.tmp.name, "--guard-root-der", str(self.key),
                                "--host-dir", str(self.key), "--modeler-exe", str(self.root / "m.exe"),
                                "--vc-redist", str(self.root / "vc.exe")])
        self.assertIn("is not a directory", stderr.getvalue())
        self.assertNotIn(str(self.key), stderr.getvalue())
        self.assertNotIn(self.key.name, stderr.getvalue())

    def test_excluded_dirs_cover_single_file_inputs_and_vcpkg_from_the_environment(self):
        args = types.SimpleNamespace(
            workspace=self.root / "ws", output_dir=self.root / "out", guard_verify_dir=None,
            host_dir=self.root / "host", module_dir=self.root / "mod", keelbase_module_dir=self.root / "kb",
            fs_bin=self.root / "fs", deck_dir=self.root / "deck", opc_dir=self.root / "opc",
            qt_dir=self.root / "qt", python_dir=self.root / "py", modeler_exe=self.root / "m" / "FrontSensor.exe",
            vc_redist=self.root / "vc" / "vc_redist.x64.exe", qwt_dll=self.root / "qwt" / "libQWT.dll",
            modeler_ts=self.root / "ts" / "FrontSensor_zh_CN.ts", host_config=self.root / "hc" / "keelhost.xml",
            guard_lock_build=None, guard_host_lib_dir=None, guard_vcpkg_root=self.root / "vcpkg")
        places = builder.secret_key_excluded_dirs(args)
        for directory in ("qwt", "ts", "hc", "vcpkg"):
            self.assertIn(self.root / directory, places.values(), directory)
        key = self.root / "qwt" / "root.key"
        with self.assertRaises(SystemExit):
            builder.check_secret_input_location(key, places)

    def test_vcpkg_root_from_the_environment_is_resolved(self):
        given = self.root / "given"
        with mock.patch.dict(os.environ, {"VCPKG_ROOT": str(self.root / "env")}):
            self.assertEqual(builder.default_vcpkg_root(None), self.root / "env")
            self.assertEqual(builder.default_vcpkg_root(given), given)
        with mock.patch.dict(os.environ, {"VcpkgRoot": str(self.root / "msbuild")}, clear=True):
            self.assertEqual(builder.default_vcpkg_root(None), self.root / "msbuild")
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertIsNone(builder.default_vcpkg_root(None))

    def test_deck_license_keeps_to_notices(self):
        allowed = builder.deck_license_file_allowed
        self.assertTrue(allowed(Path("license/README.md")))
        self.assertTrue(allowed(Path("license/qt/qtbase/LICENSES/MIT.txt")))
        self.assertTrue(allowed(Path("license/sources/qwt-local.zip")))
        self.assertTrue(allowed(Path("license/sources/qwt-local.zip.sha256")))
        for name in ("license/root.der", "license/kbase.lic", "license/tools.exe", "license/other/qwt.zip", "license/x.key"):
            self.assertFalse(allowed(Path(name)), name)

    def test_collect_deck_files_refuses_a_key_in_license(self):
        deck = self.root / "deck"
        required = ("KeelDeck.exe", "keeldeck_core.dll", "libQWT.dll", "Qt6Core.dll", "qt.conf", "kbase_client.dll",
                    "platforms/qwindows.dll", "license/README.md", *(f"plugins/{n}" for n in builder.DECK_PLUGINS))
        for member in required:
            (deck / member).parent.mkdir(parents=True, exist_ok=True)
            (deck / member).write_bytes(b"x")
        (deck / "keeldeck_core.dll").write_bytes(builder.KEELCON_ACCOUNT_BUTTON_KEY + builder.KEELCON_ON_DEMAND_MARKER)
        builder.collect_deck_files(deck)
        (deck / "license" / "root.der").write_bytes(b"x")
        with self.assertRaises(SystemExit) as raised:
            builder.collect_deck_files(deck)
        self.assertIn("root.der", str(raised.exception.code))


class DeckKeelConSignInTest(unittest.TestCase):
    """keeldeck_core keeps the KeelCon sign-in (KBase online activation); the toolbar button stays hidden."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.core = self.root / "keeldeck_core.dll"

    def tearDown(self):
        self.tmp.cleanup()

    def branding(self, text):
        path = self.root / "branding.ini"
        path.write_bytes(text if isinstance(text, bytes) else text.encode("utf-8"))
        return path

    def check(self, core_bytes, branding):
        self.core.write_bytes(b"MZ" + core_bytes + b"\0")
        builder.check_deck_keelcon_signin(self.core, branding)

    GOOD_CORE = None  # set in setUpClass

    @classmethod
    def setUpClass(cls):
        cls.GOOD_CORE = builder.KEELCON_ACCOUNT_BUTTON_KEY + b"\0" + builder.KEELCON_ON_DEMAND_MARKER

    def test_shipped_branding_hides_the_toolbar_button(self):
        self.check(self.GOOD_CORE, builder.DECK_BRANDING)

    def test_core_without_on_demand_sessions_is_refused(self):
        # #519 before review round 1: the key, but startup still restores and verifies the session.
        with self.assertRaises(SystemExit) as raised:
            self.check(builder.KEELCON_ACCOUNT_BUTTON_KEY, builder.DECK_BRANDING)
        self.assertIn("on-demand", str(raised.exception.code))

    def test_core_without_signin_is_refused(self):
        with self.assertRaises(SystemExit) as raised:
            self.check(builder.KEELCON_SIGNIN_DISABLED_MARKER + self.GOOD_CORE, builder.DECK_BRANDING)
        self.assertIn("without the KeelCon sign-in", str(raised.exception.code))

    def test_core_that_ignores_the_key_is_refused(self):
        with self.assertRaises(SystemExit) as raised:
            self.check(b"KeelCon/AccountButton" + builder.KEELCON_ON_DEMAND_MARKER,
                       builder.DECK_BRANDING)  # 8-bit text is not the key
        self.assertIn("AccountButton", str(raised.exception.code))

    # Branding texts the build refuses: QSettings reads them differently from what they seem to say,
    # or they are not in the canonical form ini_keelcon_account_button() accepts.
    REFUSED = (
        "[Branding]\nAppId=FrontAPC\n",
        "[KeelCon]\nAccountButton=true\n",
        "[KeelCon]\nAccountButton=maybe\n",
        "[KeelCon]\n; AccountButton=false\n",
        "[KeelCon]\nAccountButton=\"false\"\n",
        # review round 1: configparser took these, QSettings does not see the key at all
        "[DEFAULT]\nAccountButton=false\n[KeelCon]\n",
        "[KeelCon]\nAccountButton:false\n",
        # review round 2: QSettings reads true (a %U escape of the same key) or no key at all (U+00A0)
        "[KeelCon]\nAccountButton=false\n%U0041ccountButton=true\n",
        "[KeelCon]\n\u00a0AccountButton=false\n",
        # other escapes, blanks, quoting and joining QSettings applies
        "[KeelCon]\nAccountButton=false\n%41ccountButton=true\n",
        "KeelCon/AccountButton=false\n[KeelCon]\nAccountButton=false\n",
        "[General]\nKeelCon%2FAccountButton=true\n[KeelCon]\nAccountButton=false\n",
        "[General]\nKeelCon\\AccountButton=true\n[KeelCon]\nAccountButton=false\n",
        "[KeelCon]\n AccountButton=false\n",
        "[KeelCon]\n\tAccountButton=false\n",
        "[KeelCon]\nAccountButton=false \n",
        "[KeelCon]\nAccountButton = false\n",
        "[KeelCon]\nAccountButton=false ; hidden\n",
        "[ KeelCon]\nAccountButton=false\n",
        "[KeelCon/]\nAccountButton=false\n",
        "[KeelCon]\n#AccountButton=true\nAccountButton=false\n",
        "[Branding]\nAppId=\"x\n[KeelCon]\nAccountButton=false\ny\"\n",
        "[Branding]\nAppId=x\\\n[KeelCon]\nAccountButton=false\n",
        "\ufeff[KeelCon]\nAccountButton=false\n",
        "[keelcon]\nAccountButton=false\n",
        "[KeelCon]\naccountbutton=false\n",
        "[KeelCon]\nAccountButton=false\n[KeelCon]\nAccountButton=true\n",
        "[KeelCon]\nAccountButton=false\nAccountButton=true\n",
        "[KeelCon]\nAccountButton=fal\\\nse\n",
        "[KeelCon]\nAccountButton=false\nstray line\n",
        "[Other]\nAccountButton=false\n",
    )
    ACCEPTED = tuple(f"[Branding]\nAppId=FrontAPC\n; a comment, also with \u4e2d\u6587\n\n[KeelCon]\nAccountButton={value}\n"
                     for value in ("false", "0", "No", "OFF")) + (
        "[KeelCon]\r\nAccountButton=false\r\n",
    )

    def test_branding_must_turn_the_button_off(self):
        for text in self.REFUSED:
            with self.subTest(text=text), self.assertRaises(SystemExit):
                self.check(self.GOOD_CORE, self.branding(text))
        for text in self.ACCEPTED:
            with self.subTest(text=text):
                self.check(self.GOOD_CORE, self.branding(text))

    def test_accepted_branding_reads_false_in_qsettings(self):
        """Differential check against QSettings itself (PySide6, when installed): whatever the build
        accepts, Qt reads as an AccountButton KeelDeck takes as false (BrandingUtils.h)."""
        try:
            from PySide6.QtCore import QSettings
        except ImportError:
            self.skipTest("PySide6 is not installed")
        for text in self.ACCEPTED + (builder.DECK_BRANDING.read_bytes(),):
            path = self.branding(text)
            value = builder.ini_keelcon_account_button(path.read_bytes())
            qt = QSettings(str(path), QSettings.Format.IniFormat).value("KeelCon/AccountButton")
            with self.subTest(text=text):
                self.assertEqual(str(qt).strip().lower(), value.lower())
                self.assertIn(value.lower(), builder.BRANDING_FALSE)


class DeckFingerprintsTest(unittest.TestCase):
    """Install.lua gets fingerprints of the staged Deck files, the copies pack() archives, for its
    CheckDeckFiles() reminder (review round 2 of #43)."""

    def test_fnv1a_vectors_shared_with_install_lua(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "f"
            for data, expected in ((b"", "0:811c9dc5"), (b"a", "1:e40c292c"), (b"foobar", "6:bf9cf968")):
                path.write_bytes(data)
                self.assertEqual(builder.file_fingerprint(path), expected)

    def stage_deck(self, root, branding, core):
        source = root / "deploy"
        source.mkdir()
        (source / "branding.ini").write_bytes(branding)
        (source / "keeldeck_core.dll").write_bytes(core)
        deck = builder.Component("KeelDeck.7z", 162, {"Deck/branding.ini": source / "branding.ini",
                                                        "Deck/keeldeck_core.dll": source / "keeldeck_core.dll"})
        builder.stage([deck], root / "stage")
        lua = root / "Install.lua"
        lua.write_bytes(builder.INSTALL_LUA.read_bytes())
        return source, lua

    GOOD_CORE = b"MZ" + builder.KEELCON_ACCOUNT_BUTTON_KEY + b"\0" + builder.KEELCON_ON_DEMAND_MARKER

    def test_fingerprints_come_from_the_stage_not_the_inputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source, lua = self.stage_deck(root, b"[KeelCon]\nAccountButton=false\n", self.GOOD_CORE)
            # Another build refreshes the deploy directory after stage(): the archive still holds the staged copies.
            (source / "keeldeck_core.dll").write_bytes(self.GOOD_CORE + b"newer")
            (source / "branding.ini").write_bytes(b"[KeelCon]\nAccountButton=true\n")
            values = builder.write_deck_fingerprints(root / "stage", lua)
            staged = root / "stage" / "KeelDeck" / "Deck"
            self.assertEqual(values["keeldeck_core.dll"], builder.file_fingerprint(staged / "keeldeck_core.dll"))
            self.assertEqual(values["branding.ini"], builder.file_fingerprint(staged / "branding.ini"))
            text = lua.read_text(encoding="utf-8")
            self.assertIn(f'local DECK_BRANDING_FINGERPRINT = "{values["branding.ini"]}"', text)
            self.assertIn(f'local DECK_CORE_FINGERPRINT = "{values["keeldeck_core.dll"]}"', text)

    def test_staged_files_are_the_ones_checked(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source, lua = self.stage_deck(root, b"[KeelCon]\nAccountButton=true\n", self.GOOD_CORE)
            (source / "branding.ini").write_bytes(b"[KeelCon]\nAccountButton=false\n")  # too late
            with self.assertRaises(SystemExit):
                builder.write_deck_fingerprints(root / "stage", lua)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source, lua = self.stage_deck(root, b"[KeelCon]\nAccountButton=false\n", b"MZ old core")
            (source / "keeldeck_core.dll").write_bytes(self.GOOD_CORE)  # too late
            with self.assertRaises(SystemExit):
                builder.write_deck_fingerprints(root / "stage", lua)

    def test_source_tree_has_empty_fingerprints_and_no_certutil(self):
        text = builder.INSTALL_LUA.read_text(encoding="utf-8")
        self.assertIn('local DECK_BRANDING_FINGERPRINT = ""', text)
        self.assertIn('local DECK_CORE_FINGERPRINT = ""', text)
        self.assertNotIn("certutil", text)


class ProtectedErrorOutputTest(unittest.TestCase):
    """Review round 5: in a protected run no error names the root key's path, whatever fails."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.key_dir = self.root / "keydir-FAKE"
        self.key_dir.mkdir()
        self.key = self.key_dir / "FAKE_REVIEW_INPUT.der"
        self.key.write_text("placeholder, not a key")
        builder.SECRET_PATHS.clear()

    def tearDown(self):
        builder.SECRET_PATHS.clear()
        self.tmp.cleanup()

    def assert_clean(self, *texts):
        for text in texts:
            self.assertNotIn("FAKE_REVIEW_INPUT", text)
            self.assertNotIn("keydir-FAKE", text)
            self.assertNotIn(str(self.root), text)
            self.assertNotIn(str(self.root).replace("\\", "\\\\"), text)

    def inputs(self):
        """A workspace with every input parse_args checks, as placeholders."""
        ws = self.root / "ws"
        for d in ("host", "mod", "kb", "deck", "opc", "qt", "py"):
            (ws / d).mkdir(parents=True, exist_ok=True)
        for f in ("FrontSensor.exe", "FrontSensor_zh_CN.ts", "libQWT.dll", "vc_redist.x64.exe", "keelhost.xml"):
            (ws / f).write_bytes(b"x")
        return ["--workspace", str(ws), "--host-dir", str(ws / "host"), "--module-dir", str(ws / "mod"),
                "--keelbase-module-dir", str(ws / "kb"), "--fs-bin", str(ws / "host"), "--deck-dir", str(ws / "deck"),
                "--opc-dir", str(ws / "opc"), "--qt-dir", str(ws / "qt"), "--python-dir", str(ws / "py"),
                "--modeler-exe", str(ws / "FrontSensor.exe"), "--modeler-ts", str(ws / "FrontSensor_zh_CN.ts"),
                "--qwt-dll", str(ws / "libQWT.dll"), "--vc-redist", str(ws / "vc_redist.x64.exe"),
                "--host-config", str(ws / "keelhost.xml")]

    def parse(self, argv, environ=None):
        stderr = io.StringIO()
        with mock.patch.dict(os.environ, environ or {}), contextlib.redirect_stderr(stderr):
            try:
                builder.parse_args(argv)
            except SystemExit as exc:
                return exc, stderr.getvalue()
        return None, stderr.getvalue()

    def test_mistyped_key_option_is_not_echoed(self):
        for argv in (["--guard-root-dre", str(self.key)], [f"--guard-root-dre={self.key}"], [str(self.key)]):
            exc, stderr = self.parse(argv, {"KEELBASE_BUILD_ROOT_DER": str(self.key)})
            self.assertIsNotNone(exc, argv)
            self.assertIn("unrecognized arguments", stderr)
            self.assert_clean(stderr)
        exc, stderr = self.parse(["--guard-root-dre", str(self.key)])
        self.assertIn("--guard-root-dre", stderr)
        self.assert_clean(stderr)

    def test_development_run_still_echoes_values(self):
        exc, stderr = self.parse(["--development-no-guard", "--bogus", "plain-value"])
        self.assertIn("plain-value", stderr)

    def test_output_and_verify_dirs_under_the_key_are_refused(self):
        for option in ("--output-dir", "--guard-verify-dir"):
            argv = self.inputs() + ["--guard-root-der", str(self.key), option, str(self.key / "subdir")]
            exc, stderr = self.parse(argv)
            self.assertIsNotNone(exc, option)
            message = str(exc.code)
            self.assertIn("under the KeelBase root key", message)
            self.assert_clean(message, stderr)
        # A new output directory elsewhere is fine.
        argv = self.inputs() + ["--guard-root-der", str(self.key), "--output-dir", str(self.root / "new-out")]
        exc, stderr = self.parse(argv)
        self.assertIsNone(exc, stderr)

    def test_location_check_works_both_ways(self):
        for places in ({"the stage": self.key_dir}, {"the stage": self.key / "x" / "y"}):
            with self.assertRaises(SystemExit) as raised:
                builder.check_secret_input_location(self.key, places)
            self.assert_clean(str(raised.exception.code))
        builder.check_secret_input_location(self.key, {"the stage": self.root / "stage", "other": self.root / "keydir-FAKE2"})

    def run_failing(self, exc, argv=()):
        stdout, stderr = io.StringIO(), io.StringIO()
        def main(_argv):
            raise exc
        with mock.patch.object(builder, "main", main), contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            with self.assertRaises(SystemExit) as raised:
                builder.run(["--guard-root-der", str(self.key), *argv])
        return str(raised.exception.code), stdout.getvalue() + stderr.getvalue()

    def test_unexpected_errors_are_reduced_to_type_and_reason(self):
        sub = self.key / "subdir"
        failures = [
            (FileNotFoundError(2, "No such file or directory", str(sub)), "FileNotFoundError: [2]"),
            (OSError(None, "The system cannot find the path specified", str(sub), 3), "[3]"),
            (FileExistsError(17, "File exists", str(self.key), None, str(sub)), "FileExistsError: [17]"),
            (OSError(5, f"denied at {sub}", str(sub), "not a number"), "OSError: [5]"),
            (subprocess.CalledProcessError(1, [str(self.key_dir / "tool.exe"), str(self.key)]), "tool.exe exited with 1"),
            (subprocess.TimeoutExpired([str(self.key)], 5), "timed out after 5s"),
            (RuntimeError(f"cannot use {sub!r} or {sub}"), "RuntimeError"),
            (KeyError(str(self.key)), "KeyError"),
        ]
        for exc, expected in failures:
            message, output = self.run_failing(exc)
            self.assertIn(expected, message)
            self.assert_clean(message, output)

    def test_own_messages_are_redacted(self):
        message, _ = self.run_failing(SystemExit(f"{self.key} is broken"))
        self.assertIn("<KeelBase root key>", message)
        self.assert_clean(message)

    def test_prints_are_redacted(self):
        stdout = io.StringIO()
        def main(_argv):
            builder.register_secret(str(self.key))
            print(f"using {self.key} and {str(self.key).replace(chr(92), '/')}")
            print("04" + "cd" * 64, file=sys.stderr)
        with mock.patch.object(builder, "main", main), contextlib.redirect_stdout(stdout), \
                contextlib.redirect_stderr(stdout):
            builder.run(["--guard-root-der", str(self.key)])
        self.assertIn("<KeelBase root key>", stdout.getvalue())
        self.assertIn("<public key>", stdout.getvalue())
        self.assertNotIn("FAKE_REVIEW_INPUT", stdout.getvalue())

    def test_invalid_version_shows_only_version_like_values(self):
        with self.assertRaises(SystemExit) as raised:
            builder.resolve_version(str(self.key))
        self.assert_clean(str(raised.exception.code))
        with self.assertRaises(SystemExit) as raised:
            builder.resolve_version("1.2.3")
        self.assertIn("'1.2.3'", str(raised.exception.code))

    def test_environment_variable_is_not_passed_to_children(self):
        seen = {}
        def find_msbuild():
            seen["env"] = os.environ.get("KEELBASE_BUILD_ROOT_DER")
            raise RuntimeError("stop")
        fake_args = types.SimpleNamespace()
        with mock.patch.dict(os.environ, {"KEELBASE_BUILD_ROOT_DER": str(self.key)}), \
                mock.patch.object(builder, "parse_args", lambda argv: fake_args), \
                mock.patch.object(builder, "find_msbuild", find_msbuild), mock.patch.object(sys.stdout, "reconfigure", create=True):
            with self.assertRaises(RuntimeError):
                builder.main([])
        self.assertIsNone(seen["env"])


class RedactionTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.key = Path(self.tmp.name) / "zhidu-fake" / "root.key"
        self.args = types.SimpleNamespace(
            workspace=Path(self.tmp.name), host_dir=Path(self.tmp.name), keelbase_module_dir=Path(self.tmp.name),
            guard_root_der=self.key, guard_root_der_given=str(self.key).replace("\\", "/"),
            guard_host_lib_dir=None, guard_lock_build=None, guard_vcpkg_root=None, vc_redist=None,
            platform_toolset=None)

    def tearDown(self):
        self.tmp.cleanup()

    def run_protect(self, protect):
        kb = types.SimpleNamespace(protect_keelbase=protect)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            with self.assertRaises(SystemExit) as raised:
                builder.protect_keelbase(kb, self.args, Path("msbuild.exe"), Path(self.tmp.name) / "work")
        return str(raised.exception.code), out.getvalue()

    def assert_clean(self, *texts):
        for text in texts:
            self.assertNotIn("zhidu-fake", text)
            self.assertNotIn("root.key", text)
            self.assertNotIn(FAKE_PUBLIC_KEY, text)

    def test_failed_step_and_its_output_do_not_name_the_key(self):
        def protect(kb_args, msbuild_exe, build_dir):
            # A tool that echoes its command line, as MSBuild and node do on errors.
            subprocess.run([sys.executable, "-c", "import sys; print(sys.argv[1:]); print(sys.argv[1], file=sys.stderr)",
                            str(kb_args.guard_root_der), FAKE_PUBLIC_KEY], check=True)
            raise subprocess.CalledProcessError(1, ["node", "pack-online.cjs", str(kb_args.guard_root_der),
                                                    "launcher.exe", "pack-release-worker"])
        message, output = self.run_protect(protect)
        self.assertIn("pack-release-worker failed (exit 1)", message)
        self.assertIn("<KeelBase root key>", output)
        self.assert_clean(message, output)

    def test_msbuild_failure_names_the_target_only(self):
        def protect(kb_args, msbuild_exe, build_dir):
            raise subprocess.CalledProcessError(1, [r"C:\VS\MSBuild.exe", "KeelBaseGuard.vcxproj", "/p:GuardTarget=Launcher",
                                                    f"/p:KeelBaseGuardPublisherPublic={FAKE_PUBLIC_KEY}"])
        message, output = self.run_protect(protect)
        self.assertIn("MSBuild of KeelBaseGuard (Launcher) failed", message)
        self.assert_clean(message, output)

    def test_messages_and_os_errors_are_redacted(self):
        def exits(kb_args, msbuild_exe, build_dir):
            raise SystemExit(f"pack-online.cjs failed: cannot read {kb_args.guard_root_der}")
        def missing(kb_args, msbuild_exe, build_dir):
            open(kb_args.guard_root_der, "rb")
        for protect in (exits, missing):
            message, output = self.run_protect(protect)
            self.assertIn("<KeelBase root key>", message)
            self.assert_clean(message, output)

    def test_link_environment_is_restored(self):
        with mock.patch.dict(os.environ, {"LINK": "/LTCG"}):
            seen = []
            def protect(kb_args, msbuild_exe, build_dir):
                seen.append(os.environ["LINK"])
                raise SystemExit("stop")
            self.run_protect(protect)
            self.assertEqual(seen, ["/LTCG /PDBALTPATH:%_PDB%"])
            self.assertEqual(os.environ["LINK"], "/LTCG")

    def test_missing_key_argument_error_does_not_name_it(self):
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit):
            builder.parse_args(["--workspace", self.tmp.name, "--guard-root-der", str(self.key)])
        self.assertIn("is not a file", stderr.getvalue())
        self.assert_clean(stderr.getvalue())


class PortPlanTest(unittest.TestCase):
    """The shipped seeds give FrontAPC 7840-7845, fs01 on 7845 (not KeelHost's automatic range)."""

    def test_shipped_seeds_follow_the_plan(self):
        plan = builder.port_plan(builder.HOST_CONFIG_SEED)
        self.assertEqual(plan, builder.PORT_PLAN)
        self.assertEqual(plan["fs01 RPC"], 7845)
        builder.check_port_plan(plan)

    def test_fs01_on_the_automatic_range_fails_the_build(self):
        with tempfile.TemporaryDirectory() as work:
            fragment = Path(work) / "020-frontsensor.xml.template"
            text = builder.FRAGMENT_TEMPLATE.read_text(encoding="utf-8")
            fragment.write_text(text.replace('vmport="7845" />', 'vmport="0" />'), encoding="utf-8")
            plan = builder.port_plan(builder.HOST_CONFIG_SEED, fs_fragment=fragment)
            self.assertEqual(plan["fs01 RPC"], 0)
            with self.assertRaises(SystemExit) as raised:
                builder.check_port_plan(plan)
            self.assertIn("fs01 RPC: 0 (expected 7845)", str(raised.exception))

    def test_missing_or_repeated_instance_reads_as_none(self):
        with tempfile.TemporaryDirectory() as work:
            fragment = Path(work) / "f.xml"
            fragment.write_text('<hostvm_fragment><subvm_info vmname="fs01" vmport="7845"/>'
                                '<subvm_info vmname="fs01" vmport="7845"/></hostvm_fragment>', encoding="utf-8")
            self.assertIsNone(builder.port_plan(builder.HOST_CONFIG_SEED, fs_fragment=fragment)["fs01 RPC"])
            fragment.write_text('<hostvm_fragment><subvm_info vmname="fs02" vmport="7845"/></hostvm_fragment>',
                                encoding="utf-8")
            self.assertIsNone(builder.port_plan(builder.HOST_CONFIG_SEED, fs_fragment=fragment)["fs01 RPC"])

    def test_only_the_roots_direct_children_count(self):
        # Review round 1: a nested or CDATA sample is not a declaration, and another root is not a fragment.
        with tempfile.TemporaryDirectory() as work:
            fragment = Path(work) / "f.xml"
            cases = {
                '<hostvm_fragment><disabled><subvm_info vmname="fs01" vmport="7845"/></disabled></hostvm_fragment>': None,
                '<hostvm_fragment><![CDATA[<subvm_info vmname="fs01" vmport="7845"/>]]></hostvm_fragment>': None,
                '<hostvm_server><subvm_info vmname="fs01" vmport="7845"/></hostvm_server>': None,
                '<hostvm_fragment><disabled><subvm_info vmname="fs01" vmport="0"/></disabled>'
                '<subvm_info vmname="fs01" vmport="7845"/></hostvm_fragment>': 7845,
            }
            for text, expected in cases.items():
                fragment.write_text(text, encoding="utf-8")
                self.assertEqual(builder.port_plan(builder.HOST_CONFIG_SEED, fs_fragment=fragment)["fs01 RPC"], expected, text)

    def test_host_config_with_another_root_reads_as_none(self):
        with tempfile.TemporaryDirectory() as work:
            config = Path(work) / "keelhost.xml"
            config.write_text('<other><hostvm_info vmport="7840" stormport="7841"/></other>', encoding="utf-8")
            plan = builder.port_plan(config)
            self.assertIsNone(plan["control"])
            self.assertIsNone(plan["events"])


if __name__ == "__main__":
    unittest.main()
