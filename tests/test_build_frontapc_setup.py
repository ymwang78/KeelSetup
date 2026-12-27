#!/usr/bin/env python3
"""Unit tests for projects/FrontAPCSetup/build_FrontAPCSetup.py."""

import importlib.util
from pathlib import Path
import tempfile
import types
import unittest


REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "projects" / "FrontAPCSetup" / "build_FrontAPCSetup.py"


def load_builder_module():
    spec = importlib.util.spec_from_file_location("build_FrontAPCSetup", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


builder = load_builder_module()

NOSIGNIN_CORE = b"MZ" + builder.KEELCON_SIGNIN_DISABLED_MARKER + b"\0"


class DeckCollectionTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def make_deck(self):
        deck = self.root / "deck"
        required = (builder.DECK_EXE_NAME, "keeldeck_core.dll", "libQWT.dll", "Qt6Core.dll", "qt.conf",
                    "platforms/qwindows.dll", "license/README.md",
                    *(f"plugins/{n}" for n in builder.DECK_PLUGINS))
        for member in required:
            (deck / member).parent.mkdir(parents=True, exist_ok=True)
            (deck / member).write_bytes(b"x")
        (deck / "keeldeck_core.dll").write_bytes(NOSIGNIN_CORE)
        return deck

    def test_deck_ships_softsensor_plugin_only(self):
        self.assertEqual(builder.DECK_EXE_NAME, "FrontAPC.exe")
        self.assertEqual(builder.DECK_PLUGINS, ("SoftSensorPlugin.dll",))
        deck = self.make_deck()
        files = builder.collect_deck_files(deck)
        self.assertIn("Deck/FrontAPC.exe", files)
        self.assertNotIn("Deck/KeelDeck.exe", files)
        self.assertIn("Deck/plugins/SoftSensorPlugin.dll", files)
        self.assertNotIn("Deck/plugins/KeelBasePlugin.dll", files)
        self.assertNotIn("Deck/kbase_client.dll", files)

    def test_collect_deck_files_refuses_legacy_keeldeck_exe(self):
        deck = self.make_deck()
        (deck / "KeelDeck.exe").write_bytes(b"x")
        with self.assertRaises(SystemExit) as raised:
            builder.collect_deck_files(deck)
        msg = str(raised.exception.code)
        self.assertIn("KeelDeck.exe", msg)
        self.assertIn("FrontAPC.exe", msg)

    def test_collect_deck_files_refuses_nested_exe(self):
        deck = self.make_deck()
        (deck / "plugins" / "helper.exe").write_bytes(b"x")
        with self.assertRaises(SystemExit) as raised:
            builder.collect_deck_files(deck)
        msg = str(raised.exception.code)
        self.assertIn("plugins/helper.exe", msg)
        self.assertIn("FrontAPC.exe", msg)

    def test_collect_deck_files_refuses_keelbase_plugin_and_deck_kbase_client(self):
        deck = self.make_deck()
        (deck / "plugins" / "KeelBasePlugin.dll").write_bytes(b"x")
        with self.assertRaises(SystemExit) as raised:
            builder.collect_deck_files(deck)
        self.assertIn("KeelBasePlugin.dll", str(raised.exception.code))

        deck = self.make_deck()
        (deck / "kbase_client.dll").write_bytes(b"x")
        with self.assertRaises(SystemExit) as raised:
            builder.collect_deck_files(deck)
        self.assertIn("kbase_client.dll", str(raised.exception.code))

    def test_deck_license_keeps_to_notices(self):
        allowed = builder.deck_license_file_allowed
        self.assertTrue(allowed(Path("license/README.md")))
        self.assertTrue(allowed(Path("license/qt/qtbase/LICENSES/MIT.txt")))
        self.assertTrue(allowed(Path("license/sources/qwt-local.zip")))
        self.assertTrue(allowed(Path("license/sources/qwt-local.zip.sha256")))
        for name in ("license/root.der", "license/kbase.lic", "license/tools.exe", "license/other/qwt.zip", "license/x.key"):
            self.assertFalse(allowed(Path(name)), name)

    def test_collect_deck_files_refuses_a_key_in_license(self):
        deck = self.make_deck()
        builder.collect_deck_files(deck)
        (deck / "license" / "root.der").write_bytes(b"x")
        with self.assertRaises(SystemExit) as raised:
            builder.collect_deck_files(deck)
        self.assertIn("root.der", str(raised.exception.code))


class ServerPackagingTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_server_modules_allow_frontsensor_and_winpy313_only(self):
        ok_comp = builder.Component("FrontAPCServer.7z", 160, {
            "Host/KeelHost.exe": self.root / "KeelHost.exe",
            "Host/kbase_client.dll": self.root / "kbase_client.dll",
            "Host/modules/FrontSensor/kh_frontsensor.dll": self.root / "kh_frontsensor.dll",
            "Host/modules/WinPy313/python/LICENSE.txt": self.root / "LICENSE.txt",
        })
        builder.check_server_modules([ok_comp])

        for bad_member in ("Host/modules/KeelBase/kh_keelbase.dll", "Host/modules/TaijiMPC/kh_taijimpc.dll"):
            bad = builder.Component("FrontAPCServer.7z", 160, {bad_member: self.root / "x.dll"})
            with self.assertRaises(SystemExit) as raised:
                builder.check_server_modules([bad])
            self.assertIn(bad_member, str(raised.exception.code))

    def test_collect_components_packs_host_kbase_client_and_no_keelbase_module(self):
        host = self.root / "host"
        mod = self.root / "mod"
        deck = self.root / "deck"
        opc = self.root / "opc"
        py = self.root / "py"
        for d in (host, mod, deck, opc, py / "Lib" / "encodings", py / "DLLs"):
            d.mkdir(parents=True, exist_ok=True)
        (py / "Lib" / "encodings" / "__init__.py").write_text("")
        (py / "python313.dll").write_bytes(b"x")
        (py / "python3.dll").write_bytes(b"x")
        (py / "LICENSE.txt").write_text("")
        for m in (builder.DECK_EXE_NAME, "keeldeck_core.dll", "libQWT.dll", "Qt6Core.dll", "qt.conf",
                  "platforms/qwindows.dll", "license/README.md", "plugins/SoftSensorPlugin.dll"):
            (deck / m).parent.mkdir(parents=True, exist_ok=True)
            (deck / m).write_bytes(b"x")
        (deck / "keeldeck_core.dll").write_bytes(NOSIGNIN_CORE)
        kbase_client = self.root / "kbase_client.dll"
        kbase_client.write_bytes(b"x")
        args = types.SimpleNamespace(
            host_dir=host, module_dir=mod, fs_bin=host, kbase_client=kbase_client,
            deck_dir=deck, opc_dir=opc, python_dir=py,
            vc_redist=self.root / "vc_redist.x64.exe", host_config=builder.HOST_CONFIG_SEED,
        )
        components = builder.collect_components(args, {"Modeler/FrontSensor.exe": self.root / "FrontSensor.exe"})
        server = next(c for c in components if c.archive == builder.SERVER_ARCHIVE_NAME)
        self.assertEqual(server.files["Host/kbase_client.dll"], kbase_client)
        self.assertTrue(all("KeelBase" not in m and "030-kbase" not in m and "kbase_server" not in m
                            for m in server.files), sorted(server.files))
        builder.check_server_modules(components)

    def test_key_and_certificate_files_are_never_packed(self):
        for name in ("signer.pem", "kbase.lic", "kbase.dongle", "release.pfx", "root.der"):
            source = self.root / name
            source.write_text("x")
            components = [builder.Component("FrontAPCServer.7z", 160, {f"Host/{name}": source})]
            with self.assertRaises(SystemExit):
                builder.check_no_secret_inputs(components)
        notice = self.root / "README.md"
        notice.write_text("notice")
        builder.check_no_secret_inputs([builder.Component("KeelDeck.7z", 162, {"Deck/license/README.md": notice})])


class DeckKeelConSignInTest(unittest.TestCase):
    """keeldeck_core must be built without KeelCon sign-in, and branding.ini keeps AccountButton=false."""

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
        self.core.write_bytes(core_bytes)
        builder.check_deck_keelcon_signin(self.core, branding)

    def test_shipped_branding_accepts_nosignin_core_and_only_softsensor_plugin(self):
        self.check(NOSIGNIN_CORE, builder.DECK_BRANDING)
        text = builder.DECK_BRANDING.read_text(encoding="utf-8")
        lines = text.splitlines()
        self.assertIn("ExeName=FrontAPC.exe", lines)
        self.assertIn("Enabled=SoftSensorPlugin", lines)
        self.assertNotIn("KeelBasePlugin", text)

    def test_default_core_with_signin_is_refused(self):
        with self.assertRaises(SystemExit) as raised:
            self.check(b"MZ default core with KeelCon sign-in", builder.DECK_BRANDING)
        self.assertIn("KeelDeckEnableKeelConSignIn=false", str(raised.exception.code))

    REFUSED = (
        "[Branding]\nAppId=FrontAPC\n",
        "[KeelCon]\nAccountButton=true\n",
        "[KeelCon]\nAccountButton=maybe\n",
        "[KeelCon]\n; AccountButton=false\n",
        "[KeelCon]\nAccountButton=\"false\"\n",
        "[DEFAULT]\nAccountButton=false\n[KeelCon]\n",
        "[KeelCon]\nAccountButton:false\n",
        "[KeelCon]\nAccountButton=false\n%U0041ccountButton=true\n",
        "[KeelCon]\n\u00a0AccountButton=false\n",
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
                self.check(NOSIGNIN_CORE, self.branding(text))
        for text in self.ACCEPTED:
            with self.subTest(text=text):
                self.check(NOSIGNIN_CORE, self.branding(text))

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
    CheckDeckFiles() reminder."""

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

    def test_fingerprints_come_from_the_stage_not_the_inputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source, lua = self.stage_deck(root, b"[KeelCon]\nAccountButton=false\n", NOSIGNIN_CORE)
            # Another build refreshes the deploy directory after stage(): the archive still holds the staged copies.
            (source / "keeldeck_core.dll").write_bytes(NOSIGNIN_CORE + b"newer")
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
            source, lua = self.stage_deck(root, b"[KeelCon]\nAccountButton=true\n", NOSIGNIN_CORE)
            (source / "branding.ini").write_bytes(b"[KeelCon]\nAccountButton=false\n")  # too late
            with self.assertRaises(SystemExit):
                builder.write_deck_fingerprints(root / "stage", lua)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source, lua = self.stage_deck(root, b"[KeelCon]\nAccountButton=false\n", b"MZ old core")
            (source / "keeldeck_core.dll").write_bytes(NOSIGNIN_CORE)  # too late
            with self.assertRaises(SystemExit):
                builder.write_deck_fingerprints(root / "stage", lua)

    def test_source_tree_has_empty_fingerprints_and_no_certutil(self):
        text = builder.INSTALL_LUA.read_text(encoding="utf-8")
        self.assertIn('local DECK_BRANDING_FINGERPRINT = ""', text)
        self.assertIn('local DECK_CORE_FINGERPRINT = ""', text)
        self.assertNotIn("certutil", text)


class PortPlanTest(unittest.TestCase):
    """The shipped seeds give FrontAPC 7840, 7841, and fs01 on 7845 (not KeelHost's automatic range)."""

    def test_shipped_seeds_follow_the_plan(self):
        plan = builder.port_plan(builder.HOST_CONFIG_SEED)
        self.assertEqual(plan, builder.PORT_PLAN)
        self.assertEqual(plan, {"control": 7840, "events": 7841, "fs01 RPC": 7845})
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
