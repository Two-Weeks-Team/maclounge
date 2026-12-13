"""Exercise the release checks with small, unsigned app fixtures."""

import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Scripts"))
from check_archives import check_archives, check_project, check_icons


MAC = b"MH_MAGIC_64 X86_64 ALL 0x00 EXECUTE 55 6592 PIE\nMH_MAGIC_64 ARM64 ALL 0x00 EXECUTE 56 6768 PIE\n"
MAC_SLICE = b"Load command 11\n cmd LC_BUILD_VERSION\n platform MACOS\n minos 14.0\n"
MAC_TARGET = MAC_SLICE * 2
PHONE = b"MH_MAGIC_64 ARM64 ALL 0x00 EXECUTE 47 5624 PIE\n"
IOS_TARGET = b"Load command 11\n cmd LC_BUILD_VERSION\n platform IOS\n minos 17.0\n"


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        for target, platform, minimum, version in [
            ("Mac", "macosx", "LSMinimumSystemVersion", "14.0"),
            ("Phone", "iphoneos", "MinimumOSVersion", "17.0"),
        ]:
            name = "MacLounge" + target
            app = self.root / (name + ".xcarchive") / "Products/Applications" / (name + ".app")
            info = dict(CFBundleIdentifier="org.maclounge." + target.lower(),
                        CFBundleShortVersionString="0.1.0", CFBundleVersion="9",
                        CFBundleExecutable=name, DTPlatformName=platform, DTXcodeBuild="27B52")
            info[minimum] = version
            info["CFBundleSupportedPlatforms"] = ["MacOSX" if target == "Mac" else "iPhoneOS"]
            if target == "Mac":
                app = app / "Contents"
                self.mac = app
                executable = app / "MacOS" / name
            else:
                self.phone = app
                executable = app / name
                info["UIDeviceFamily"] = [1]
                info["CFBundleIcons"] = {"CFBundlePrimaryIcon": {
                    "CFBundleIconName": "AppIcon", "CFBundleIconFiles": ["AppIcon60x60"]}}
            executable.parent.mkdir(parents=True)
            executable.write_bytes(b"binary")
            executable.chmod(0o755)
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            archive = self.root / (name + ".xcarchive")
            properties = {key: info[key] for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString")}
            properties["ApplicationPath"] = f"Applications/{name}.app"
            properties["Architectures"] = ["x86_64", "arm64"] if target == "Mac" else ["arm64"]
            (archive / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": properties}))
        (self.phone / "Assets.car").write_bytes(b"assets")
        (self.phone / "AppIcon60x60@2x.png").write_bytes(b"icon")
        root = Path(__file__).resolve().parents[2]
        resources = self.mac / "Resources"
        self.disk = resources / "MacLounge_MacFreeSpace.bundle" / "Contents"
        self.engine = self.disk / "Resources" / "Engine"
        shutil.copytree(root / "Sources/MacFreeSpace/Engine", self.engine,
                        ignore=shutil.ignore_patterns("__pycache__", ".DS_Store"))
        (self.disk / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundlePackageType": "BNDL", "CFBundleName": "MacLounge_MacFreeSpace",
        }))
        for folder, dest in [("Mac", resources), ("iPhone", self.phone)]:
            shutil.copyfile(root / "Apps" / folder / "PrivacyInfo.xcprivacy", dest / "PrivacyInfo.xcprivacy")

    def check(self, header=PHONE, target=IOS_TARGET, icon_error=None):
        with patch("check_archives.subprocess.check_output", side_effect=[MAC, MAC_TARGET, header, target]), \
             patch("check_archives.check_icons", side_effect=icon_error):
            return check_archives(self.root, "0.1.0", "9")

    def test_matches_both_archives(self):
        self.assertEqual(self.check(), "27B52")

    def test_rejects_missing_disk_bundle(self):
        self.disk.parent.rename(self.root / "unbundled")
        with self.assertRaisesRegex(ValueError, "MacFreeSpace"):
            self.check()

    def test_rejects_wrong_disk_bundle_type(self):
        (self.disk / "Info.plist").write_bytes(plistlib.dumps({"CFBundlePackageType": "APPL"}))
        with self.assertRaisesRegex(ValueError, "MacFreeSpace"):
            self.check()

    def test_disk_files_must_be_the_candidates_own_files(self):
        for name in ("report.py", "disk_audit.py", "example.json"):
            with self.subTest(name=name):
                path = self.engine / name
                original = path.read_bytes()
                path.write_bytes(b"stale")
                with self.assertRaisesRegex(ValueError, name):
                    self.check()
                path.write_bytes(original)

    def test_rejects_extra_importable_code(self):
        (self.engine / "json.py").write_bytes(b"# unexpected")
        with self.assertRaisesRegex(ValueError, "Engine"):
            self.check()

    def test_rejects_linked_disk_engine(self):
        external = self.engine.rename(self.root / "external")
        self.engine.symlink_to(external, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symbolic link"):
            self.check()

    def test_rejects_disk_resources_on_iphone(self):
        for name in ("MacLounge_MacFreeSpace.bundle", "report.py", "REPORT.PYC"):
            with self.subTest(name=name):
                item = self.phone / "Resources" / name
                item.parent.mkdir(exist_ok=True)
                if name.endswith(".bundle"):
                    item.mkdir()
                else:
                    item.write_bytes(b"Mac only")
                with self.assertRaisesRegex(ValueError, "iPhone"):
                    self.check()
                if item.is_dir():
                    item.rmdir()
                else:
                    item.unlink()

    def test_privacy_manifests_match_each_app_even_after_plist_conversion(self):
        for dest in (self.mac / "Resources", self.phone):
            with self.subTest(dest=dest):
                path = dest / "PrivacyInfo.xcprivacy"
                original = plistlib.loads(path.read_bytes())
                path.write_bytes(plistlib.dumps({"NSPrivacyAccessedAPITypes": []}))
                with self.assertRaisesRegex(ValueError, "PrivacyInfo"):
                    self.check()
                path.write_bytes(plistlib.dumps(original, fmt=plistlib.FMT_BINARY))
                self.assertEqual(self.check(), "27B52")

    def test_rejects_inconsistent_archive_metadata(self):
        for name in ("MacLoungeMac", "MacLoungePhone"):
            path = self.root / (name + ".xcarchive") / "Info.plist"
            original = path.read_bytes()
            metadata = plistlib.loads(original)
            for key in metadata["ApplicationProperties"]:
                with self.subTest(name=name, key=key):
                    changed = {**metadata["ApplicationProperties"], key: "different"}
                    path.write_bytes(plistlib.dumps({"ApplicationProperties": changed}))
                    with self.assertRaises(ValueError):
                        self.check()
            path.write_bytes(plistlib.dumps({}))
            with self.assertRaises(ValueError):
                self.check()
            path.write_bytes(original)

    def test_rejects_missing_mac_slice(self):
        with patch("check_archives.subprocess.check_output",
                   side_effect=[PHONE, MAC_SLICE, PHONE, IOS_TARGET]), \
             patch("check_archives.check_icons"), self.assertRaisesRegex(ValueError, "Architectures"):
            check_archives(self.root, "0.1.0", "9")

    def test_rejects_invalid_shared_toolchain(self):
        for value in (True, ["27B52"], "   "):
            with self.subTest(value=value):
                for bundle in (self.mac, self.phone):
                    path = bundle / "Info.plist"
                    info = plistlib.loads(path.read_bytes())
                    path.write_bytes(plistlib.dumps({**info, "DTXcodeBuild": value}))
                with self.assertRaisesRegex(ValueError, "DTXcodeBuild"):
                    self.check()

    def test_rejects_external_products(self):
        for product in (self.phone / "AppIcon60x60@2x.png", self.phone / "Assets.car",
                        self.mac / "MacOS", self.phone / "Info.plist", self.phone):
            with self.subTest(product=product.name):
                moved = product.rename(self.root / product.name)
                product.symlink_to(moved)
                try:
                    with self.assertRaises(ValueError):
                        self.check()
                finally:
                    product.unlink()
                    moved.rename(product)

    def test_rejects_wrong_phone_metadata(self):
        path = self.phone / "Info.plist"
        original = plistlib.loads(path.read_bytes())
        for key, value in [("CFBundleVersion", "10"), ("CFBundleShortVersionString", "0.2"),
                           ("MinimumOSVersion", "18.0"), ("DTPlatformName", "iphonesimulator"),
                           ("CFBundleSupportedPlatforms", ["iPhoneSimulator"]),
                           ("DTXcodeBuild", "other"), ("CFBundleIdentifier", "org.example.app"),
                           ("CFBundleIcons", {}), ("UIDeviceFamily", [2]), ("UIDeviceFamily", [True]),
                           ("UIDeviceFamily", "1")]:
            with self.subTest(key=key):
                path.write_bytes(plistlib.dumps({**original, key: value}))
                with self.assertRaises(ValueError):
                    self.check()

    def test_rejects_missing_iphone_device_family(self):
        path = self.phone / "Info.plist"
        info = plistlib.loads(path.read_bytes())
        del info["UIDeviceFamily"]
        path.write_bytes(plistlib.dumps(info))
        with self.assertRaises(ValueError):
            self.check()

    def test_missing_or_empty_product(self):
        for name in ["MacLoungePhone", "AppIcon60x60@2x.png", "Assets.car"]:
            with self.subTest(name=name):
                path = self.phone / name
                path.write_bytes(b"")
                with self.assertRaises(ValueError):
                    self.check()
                path.write_bytes(b"restored")

    @patch("check_archives.subprocess.check_output")
    def test_checks_the_mac_target_instead_of_its_dependencies(self, settings):
        settings.return_value = b'[{"target":"Library","buildSettings":{"ENABLE_HARDENED_RUNTIME":"YES"}}]'
        with self.assertRaises(ValueError):
            check_project()
        settings.return_value = b'[{"target":"MacLoungeMac","buildSettings":{"ENABLE_HARDENED_RUNTIME":"NO"}}]'
        with self.assertRaises(ValueError):
            check_project()
        settings.return_value = b'[{"target":"MacLoungeMac","buildSettings":{"ENABLE_HARDENED_RUNTIME":"YES"}}]'
        check_project()

    def test_missing_execution_permission(self):
        for binary in (self.phone / "MacLoungePhone", self.root /
                       "MacLoungeMac.xcarchive/Products/Applications/MacLoungeMac.app/Contents/MacOS/MacLoungeMac"):
            with self.subTest(name=binary.name):
                binary.chmod(0o644)
                with self.assertRaises(ValueError):
                    self.check()
                binary.chmod(0o755)

    @patch("check_archives.require_file")
    @patch("check_archives.subprocess.check_output")
    @patch("check_archives.subprocess.run")
    def test_compiled_icon_validation(self, run, command, require_file):
        png = b"format: png\npixelWidth: 120\npixelHeight: 120"
        catalog = (b'[{"Platform":"ios"},{"Name":"AppIcon","Idiom":"phone","AssetType":"Icon Image",'
                   b'"PixelWidth":1024,"PixelHeight":1024}]')
        for info, assets in [(b"", catalog), (png.replace(b"120", b"60"), catalog), (png, b"[]"), (png, b"broken"),
                             (png, catalog.replace(b"phone", b"pad")), (png, catalog.replace(b"ios", b"macos"))]:
            with self.subTest(info=info, assets=assets):
                command.side_effect = [info, assets]
                with self.assertRaises(ValueError):
                    check_icons(self.phone)
        command.side_effect = [png, catalog]
        check_icons(self.phone)
        run.side_effect = subprocess.CalledProcessError(1, "sips")
        command.side_effect = [png, catalog]
        with self.assertRaises(subprocess.CalledProcessError):
            check_icons(self.phone)

    def test_rejects_missing_decoded_icon(self):
        png = b"format: png\npixelWidth: 120\npixelHeight: 120"
        with patch("check_archives.subprocess.check_output", return_value=png), \
             patch("check_archives.subprocess.run"), self.assertRaisesRegex(ValueError, "decoded.png"):
            check_icons(self.phone)

    def test_archive_rejects_failed_icon_decode(self):
        with self.assertRaises(subprocess.CalledProcessError):
            self.check(icon_error=subprocess.CalledProcessError(1, "sips"))

    def test_rejects_incompatible_second_mac_slice(self):
        for second in (MAC_SLICE.replace(b"MACOS", b"IOS"), MAC_SLICE.replace(b"14.0", b"15.0")):
            with self.subTest(second=second), \
                 patch("check_archives.subprocess.check_output",
                       side_effect=[MAC, MAC_SLICE + second, PHONE, IOS_TARGET]), \
                 patch("check_archives.check_icons"), \
                 self.assertRaisesRegex(ValueError, r"Expected MACOS 14\.0 in every architecture"):
                check_archives(self.root, "0.1.0", "9")

    def test_macho_matches_all_slices(self):
        for header, target in [(b"", b""), (MAC, MAC_TARGET),
                               (PHONE.replace(b"ARM64", b"X86_64"), IOS_TARGET),
                               (PHONE, IOS_TARGET.replace(b"IOS", b"IOSSIMULATOR")),
                               (PHONE, IOS_TARGET.replace(b"17", b"18")),
                               (PHONE.replace(b"EXECUTE", b"DYLIB"), IOS_TARGET),
                               (PHONE * 2, IOS_TARGET),
                               (PHONE * 2, IOS_TARGET + IOS_TARGET.replace(b"IOS", b"MACOS"))]:
            with self.subTest(header=header, target=target), self.assertRaises(ValueError):
                self.check(header, target)
