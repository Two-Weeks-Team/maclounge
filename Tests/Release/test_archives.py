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
from check_archives import check_archives, check_project, check_icons, check_art


MAC = b"MH_MAGIC_64 X86_64 ALL 0x00 EXECUTE 55 6592 PIE\nMH_MAGIC_64 ARM64 ALL 0x00 EXECUTE 56 6768 PIE\n"
MAC_SLICE = b"Load command 11\n cmd LC_BUILD_VERSION\n platform MACOS\n minos 14.0\n"
MAC_TARGET = MAC_SLICE * 2
PHONE = b"MH_MAGIC_64 ARM64 ALL 0x00 EXECUTE 47 5624 PIE\n"
IOS_TARGET = b"Load command 11\n cmd LC_BUILD_VERSION\n platform IOS\n minos 17.0\n"
ARM = b"UUID: AAAAAAAA-1111-2222-3333-444444444444 (arm64) /app\n"
INTEL = b"UUID: BBBBBBBB-1111-2222-3333-444444444444 (x86_64) /app\n"
DEBUG_INFO = b"Section\n sectname __debug_info\n segname __DWARF\n addr 0x111\n size 0x0010\n"
ROOT = Path(__file__).resolve().parents[2]
SHARED = ROOT / "Apps/Shared"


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
                        CFBundleExecutable=name, CFBundlePackageType="APPL", DTPlatformName=platform, DTXcodeBuild="27B52")
            info[minimum] = version
            info["NSBonjourServices"] = ["_maclounge-wifi._tcp"]
            info["NSLocalNetworkUsageDescription"] = "Reconnect via Wi-Fi."
            info["CFBundleSupportedPlatforms"] = ["MacOSX" if target == "Mac" else "iPhoneOS"]
            if target == "Mac":
                info["NSAppleEventsUsageDescription"] = "Read the Finder selection."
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
            dwarf = archive / "dSYMs" / (name + ".app.dSYM") / "Contents/Resources/DWARF" / name
            dwarf.parent.mkdir(parents=True)
            dwarf.write_bytes(b"symbols")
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
            for frame in (SHARED / "Cat").glob("*.webp"):
                shutil.copyfile(frame, dest / frame.name)
            shutil.copytree(SHARED / "LoungeArt", dest / "LoungeArt")
        for image in (root / "Apps/iPhone/LivingArt").glob("*.webp"):
            shutil.copyfile(image, self.phone / image.name)

    def check(self, header=PHONE, target=IOS_TARGET, icon_error=None, mac_symbols=INTEL + ARM,
              phone_symbols=ARM, copied_executable=False, intel_info=DEBUG_INFO,
              export=None, export_ids=ARM + INTEL, intel_entitlements=None):
        def output(command):
            if command[0] == "codesign":
                self.assertEqual(command[-1], str(export))
                if command[command.index("--arch") + 1] == "x86_64" and intel_entitlements is not None:
                    return intel_entitlements
                return plistlib.dumps({"com.apple.security.automation.apple-events": True})
            exported = export is not None and export in Path(command[-1]).parents
            mac = "MacLoungeMac.xcarchive" in command[-1] or exported
            if command[1] == "otool":
                if "/dSYMs/" in command[-1]:
                    if "-l" in command:
                        return intel_info if command[3] == "x86_64" else DEBUG_INFO
                    if copied_executable and not mac:
                        return PHONE
                    return (MAC if mac else PHONE).replace(b"EXECUTE", b"DSYM")
                return MAC if mac else header
            if command[1] == "vtool":
                return MAC_TARGET if mac else target
            self.assertEqual(command[1:3], ["dwarfdump", "--uuid"])
            if exported:
                return export_ids
            if "/dSYMs/" in command[-1]:
                return mac_symbols if mac else phone_symbols
            return ARM + INTEL if mac else ARM

        with patch("check_archives.subprocess.check_output", side_effect=output), \
             patch("check_archives.check_icons", side_effect=icon_error):
            if export is None:
                return check_archives(self.root, "0.1.0", "9")
            return check_archives(self.root, "0.1.0", "9", mac_export=export)

    def test_matches_both_archives(self):
        self.assertEqual(self.check(), "27B52")

    def test_export_matches_the_checked_mac_archive(self):
        export = self.root / "Exported.app"
        shutil.copytree(self.mac.parent, export)
        self.assertEqual(self.check(export=export), "27B52")
        with self.assertRaisesRegex(ValueError, "UUID"):
            self.check(export=export, export_ids=INTEL + ARM.replace(b"AAAA", b"CCCC"))
        for path in [self.engine / "report.py", self.mac / "Resources/reach-0.webp",
                     self.mac / "Resources/PrivacyInfo.xcprivacy", self.mac / "Info.plist"]:
            other = export / path.relative_to(self.mac.parent)
            original = other.read_bytes()
            other.write_bytes(plistlib.dumps({}) if path.suffix in (".plist", ".xcprivacy") else b"old")
            with self.subTest(path=path), self.assertRaises(ValueError):
                self.check(export=export)
            other.write_bytes(original)

    def test_export_requires_finder_automation_on_every_architecture(self):
        export = self.root / "Exported.app"
        shutil.copytree(self.mac.parent, export)
        key = "com.apple.security.automation.apple-events"
        for data in (b"", b"broken", plistlib.dumps({}), plistlib.dumps({key: False}),
                     plistlib.dumps({key: 1}), plistlib.dumps({key: "true"})):
            with self.subTest(data=data), self.assertRaisesRegex(ValueError, "x86_64"):
                self.check(export=export, intel_entitlements=data)

    def test_usage_description_required_in_mac_archive_and_export(self):
        export = self.root / "Exported.app"
        shutil.copytree(self.mac.parent, export)
        for path in (export / "Contents/Info.plist", self.mac / "Info.plist"):
            original = path.read_bytes()
            info = plistlib.loads(original)
            info["NSAppleEventsUsageDescription"] = "  "
            path.write_bytes(plistlib.dumps(info))
            with self.subTest(path=path), self.assertRaisesRegex(ValueError, "NSAppleEventsUsageDescription"):
                self.check(export=export)
            path.write_bytes(original)

    def test_wifi_settings_required_for_both_apps_and_export(self):
        export = self.root / "Exported.app"
        shutil.copytree(self.mac.parent, export)
        for folder in (self.phone, self.mac, export / "Contents"):
            path = folder / "Info.plist"
            original = path.read_bytes()
            for key, value in (("NSBonjourServices", ["_other._tcp"]), ("NSLocalNetworkUsageDescription", " ")):
                info = plistlib.loads(original)
                info[key] = value
                path.write_bytes(plistlib.dumps(info))
                with self.subTest(path=path, key=key), self.assertRaisesRegex(ValueError, key):
                    self.check(export=export)
                path.write_bytes(original)

    def test_phone_family_cannot_include_ipad(self):
        path = self.phone / "Info.plist"
        info = plistlib.loads(path.read_bytes())
        info["UIDeviceFamily"] = [1, 2]
        path.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, "UIDeviceFamily"):
            self.check()

    def test_rejects_missing_disk_bundle(self):
        self.disk.parent.rename(self.root / "unbundled")
        with self.assertRaisesRegex(ValueError, "MacFreeSpace"):
            self.check()

    def test_rejects_wrong_disk_bundle_type(self):
        path = self.disk / "Info.plist"
        original = plistlib.loads(path.read_bytes())
        for key, value in [("CFBundlePackageType", "APPL"), ("CFBundleName", "Wrong")]:
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "MacFreeSpace"):
                path.write_bytes(plistlib.dumps({**original, key: value}))
                self.check()

    def test_rejects_unrelated_or_partial_symbols(self):
        for symbols in [ARM, ARM * 2, INTEL + ARM * 2, INTEL + ARM.replace(b"AAAA", b"CCCC"), b""]:
            with self.subTest(symbols=symbols), self.assertRaisesRegex(ValueError, "UUID"):
                self.check(mac_symbols=symbols)
        with self.assertRaisesRegex(ValueError, "UUID"):
            self.check(phone_symbols=ARM.replace(b"AAAA", b"DDDD"))

    def test_rejects_missing_symbols(self):
        next(self.root.glob("MacLoungePhone.xcarchive/dSYMs/*/Contents/Resources/DWARF/*")).unlink()
        with self.assertRaisesRegex(ValueError, "DWARF"):
            self.check()

    def test_rejects_executable_in_place_of_matching_symbols(self):
        with self.assertRaisesRegex(ValueError, "DSYM"):
            self.check(copied_executable=True)

    def test_rejects_missing_or_empty_debug_section_in_one_slice(self):
        for info in (b"", DEBUG_INFO.replace(b"0010", b"0000"), DEBUG_INFO.replace(b"__DWARF", b"__TEXT")):
            with self.subTest(info=info), self.assertRaisesRegex(ValueError, "debug_info"):
                self.check(intel_info=info)

    def test_app_bundle_type_is_required(self):
        for dest in (self.mac, self.phone):
            path = dest / "Info.plist"
            original = path.read_bytes()
            data = plistlib.loads(original)
            for kind in (None, "FMWK", "BNDL"):
                with self.subTest(dest=dest, kind=kind):
                    data.pop("CFBundlePackageType", None)
                    if kind:
                        data["CFBundlePackageType"] = kind
                    path.write_bytes(plistlib.dumps(data))
                    with self.assertRaisesRegex(ValueError, "CFBundlePackageType"):
                        self.check()
            path.write_bytes(original)

    def test_bundle_resources_have_case_sensitive_names(self):
        for item in (self.phone / "repose-0.webp", self.engine, self.disk.parent):
            with self.subTest(item=item):
                temporary = item.rename(item.with_name("intermediate"))
                changed = temporary.rename(item.with_name(item.name.swapcase()))
                try:
                    with self.assertRaisesRegex(ValueError, item.name):
                        self.check()
                finally:
                    changed.rename(temporary).rename(item)

    def test_cafe_art_in_both_apps(self):
        # Enumerate the checkout independently of the release checker's required names.
        files = sorted((SHARED / "LoungeArt").glob("cafe-*"))
        self.assertEqual(len(files), 29)
        for platform, resources in [("Mac", self.mac / "Resources"), ("iPhone", self.phone)]:
            check_art(resources, self.root, platform)
            for source in files:
                path = resources / "LoungeArt" / source.name
                other = next(item for item in files if item != source and item.suffix == source.suffix)
                try:
                    path.unlink()
                    with self.subTest(platform=platform, name=source.name, problem="missing"):
                        with self.assertRaisesRegex(ValueError, "Missing") as error:
                            check_art(resources, self.root, platform)
                        self.assertIn(str(path), str(error.exception))
                    shutil.copyfile(other, path)
                    with self.subTest(platform=platform, name=source.name, problem="stale"):
                        with self.assertRaisesRegex(ValueError, "differs from the release checkout") as error:
                            check_art(resources, self.root, platform)
                        self.assertIn(str(path), str(error.exception))
                finally:
                    shutil.copyfile(source, path)

    def test_rejects_missing_and_stale_art(self):
        paths = [self.phone / "repose-0.webp", self.mac / "Resources/reach-1.webp",
                 self.phone / "walk-15.webp", self.mac / "Resources/LoungeArt/cat-roll.webp",
                 self.phone / "LoungeArt/room-sunlit-sage.jpg", self.mac / "Resources/LoungeArt/prop-yarn.webp",
                 self.phone / "living-night.webp", self.phone / "living-mac-hello.webp",
                 self.phone / "living-box-curious.webp", self.phone / "living-bell-curious.webp",
                 self.phone / "living-sip.webp"]
        for path in paths:
            with self.subTest(path=path):
                original = path.read_bytes()
                path.unlink()
                with self.assertRaisesRegex(ValueError, path.name):
                    self.check()
                path.write_bytes(b"stale")
                with self.assertRaisesRegex(ValueError, path.name):
                    self.check()
                path.write_bytes(original)

    def test_rejects_missing_reasons_even_if_source_matches(self):
        checkout = self.root / "checkout"
        (checkout / "Apps").mkdir(parents=True)
        for folder in ("Mac", "iPhone"):
            shutil.copytree(ROOT / "Apps" / folder, checkout / "Apps" / folder)
        for name in ("Sources", "Apps/Shared"):
            (checkout / name).symlink_to(ROOT / name, target_is_directory=True)
        with patch("check_archives.ROOT", checkout):
            for folder, dest, key in [("iPhone", self.phone, "UserDefaults"),
                                      ("iPhone", self.phone, "FileTimestamp"),
                                      ("Mac", self.mac / "Resources", "DiskSpace"),
                                      ("Mac", self.mac / "Resources", "FileTimestamp")]:
                with self.subTest(folder=folder, key=key):
                    path = checkout / "Apps" / folder / "PrivacyInfo.xcprivacy"
                    original = path.read_bytes()
                    for mixed in (False, True):
                        data = plistlib.loads(original)
                        entry = next(item for item in data["NSPrivacyAccessedAPITypes"]
                                     if item["NSPrivacyAccessedAPIType"].endswith(key))
                        reasons = entry["NSPrivacyAccessedAPITypeReasons"]
                        reasons[:] = reasons + ["35F9.1"] if mixed else ["wrong"]
                        path.write_bytes(plistlib.dumps(data))
                        shutil.copyfile(path, dest / path.name)
                        with self.assertRaisesRegex(ValueError, key):
                            self.check()
                    path.write_bytes(original)
                    shutil.copyfile(path, dest / path.name)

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
                   b'"PixelWidth":1024,"PixelHeight":1024,"SHA1Digest":"ICON"}]')
        def compile_icon(args, **kwargs):
            if args[:2] == ["xcrun", "actool"]:
                self.assertIn("--compress-pngs", args)
                self.assertEqual(args[args.index("--app-icon") + 1], "AppIcon")
                (Path(args[args.index("--compile") + 1]) / icon.name).write_bytes(b"expected")

        icon = self.phone / "AppIcon60x60@2x.png"
        icon.write_bytes(b"expected")
        run.side_effect = compile_icon
        for info, assets in [(b"", catalog), (png.replace(b"120", b"60"), catalog), (png, b"[]"), (png, b"broken"),
                             (png, catalog.replace(b"phone", b"pad")), (png, catalog.replace(b"ios", b"macos"))]:
            with self.subTest(info=info, assets=assets):
                command.side_effect = [info, assets]
                with self.assertRaises(ValueError):
                    check_icons(self.phone)
        command.side_effect = [png, catalog, catalog]
        check_icons(self.phone)
        command.side_effect = [png, catalog.replace(b"ICON", b"OTHER"), catalog]
        with self.assertRaisesRegex(ValueError, "AppIcon"):
            check_icons(self.phone)
        icon.write_bytes(b"wrong")
        command.side_effect = [png, catalog, catalog]
        with self.assertRaisesRegex(ValueError, "AppIcon"):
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

    def test_unsupported_phone_cpu_even_when_metadata_matches(self):
        path = self.root / "MacLoungePhone.xcarchive/Info.plist"
        info = plistlib.loads(path.read_bytes())
        info["ApplicationProperties"]["Architectures"] = ["x86_64"]
        path.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, "Unsupported IOS architecture"):
            self.check(header=PHONE.replace(b"ARM64", b"X86_64"))

    def test_macho_matches_all_slices(self):
        for header, target in [(b"", b""), (MAC, MAC_TARGET),
                               (PHONE, IOS_TARGET.replace(b"IOS", b"IOSSIMULATOR")),
                               (PHONE, IOS_TARGET.replace(b"17", b"18")),
                               (PHONE.replace(b"EXECUTE", b"DYLIB"), IOS_TARGET),
                               (PHONE * 2, IOS_TARGET),
                               (PHONE * 2, IOS_TARGET + IOS_TARGET.replace(b"IOS", b"MACOS"))]:
            with self.subTest(header=header, target=target), self.assertRaises(ValueError):
                self.check(header, target)
