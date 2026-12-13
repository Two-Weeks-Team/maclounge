"""Check both Release archives against the checkout and intended app version."""

import argparse
import json
import os
import plistlib
import re
import subprocess
import tempfile
from pathlib import Path
from xml.parsers.expat import ExpatError


ROOT = Path(__file__).resolve().parents[1]
DISK_BUNDLE = "MacLounge_MacFreeSpace.bundle"
ENGINE_FILES = {
    "archive_review.py", "developer_audit.py", "disk_audit.py", "duplicates.py",
    "example.json", "policy.py", "preview.py", "report.py",
}
REACH = {f"reach-{i}.webp" for i in range(4)}
LOUNGE = {f"{pose}-{i}.webp" for pose, count in (("repose", 6), ("rise", 4), ("walk", 6))
          for i in range(count)} | {"repose-breath.webp", "repose-ear.webp"}
ROOM = {
    "lounge-art.json", "prop-box-front.webp", "prop-box.webp", "prop-cushion.webp",
    "prop-yarn.webp", "room-sunlit-sage.jpg", "room-sunlit-terracotta.jpg",
}


def require_file(path, archive=None):
    if archive is not None:
        # These Xcode products are regular files, including their plist and icon inputs.
        current = archive
        for component in path.relative_to(archive).parts:
            # Bundle lookups are case sensitive even on the default Mac filesystem.
            if not current.is_dir() or component not in os.listdir(current):
                raise ValueError(f"Missing or incorrectly named component {component} in {path}")
            current = current / component
            if current.is_symlink():
                raise ValueError(f"Unexpected symbolic link in archive product {current}")
    if not path.is_file() or path.stat().st_size == 0:
        raise ValueError(f"Missing or empty file {path}")
    return path


def check_manifest(resources, archive, platform):
    path = require_file(resources / "PrivacyInfo.xcprivacy", archive)
    source = require_file(ROOT / "Apps" / platform / path.name)
    # Xcode can serialize the same manifest as a binary plist.
    actual = plistlib.loads(path.read_bytes())
    expected = plistlib.loads(source.read_bytes())
    if not isinstance(actual, dict) or plistlib.dumps(actual) != plistlib.dumps(expected):
        raise ValueError(f"{platform} PrivacyInfo.xcprivacy differs from the release checkout")
    required = {"SystemBootTime": {"35F9.1"}, "UserDefaults": {"CA92.1"}}
    if platform == "Mac":
        required.update(DiskSpace={"85F4.1", "E174.1"}, FileTimestamp={"3B52.1", "DDA9.1"})
    elif (ROOT / "Sources/MacLoungeKit/LoungeLayout.swift").is_file():
        # Cleanup retries check the identity of files inside the iPhone app container.
        required["FileTimestamp"] = {"C617.1"}
    entries = actual.get("NSPrivacyAccessedAPITypes")
    if not isinstance(entries, list) or not all(isinstance(item, dict) for item in entries):
        raise ValueError(f"Invalid {platform} PrivacyInfo.xcprivacy categories")
    for category, reasons in required.items():
        values = [item.get("NSPrivacyAccessedAPITypeReasons") for item in entries
                  if item.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategory" + category]
        if (len(values) != 1 or not isinstance(values[0], list)
                or not all(isinstance(code, str) for code in values[0]) or sorted(values[0]) != sorted(reasons)):
            raise ValueError(f"Check {platform} PrivacyInfo.xcprivacy reasons for {category}")
    if len(entries) != len(required):
        raise ValueError(f"Unexpected {platform} PrivacyInfo.xcprivacy category")


def shared_art():
    return (ROOT / "Apps/Shared/Cat").is_dir()


def compare_resources(source, destination, names, archive):
    for name in sorted(names):
        path = require_file(destination / name, archive)
        if path.read_bytes() != require_file(source / name).read_bytes():
            raise ValueError(f"{path} differs from the release checkout")


def check_art(resources, archive, platform):
    if shared_art():
        shared = ROOT / "Apps/Shared"
        compare_resources(shared / "Cat", resources, REACH | LOUNGE, archive)
        compare_resources(shared / "LoungeArt", resources / "LoungeArt", ROOM, archive)
    else:
        frames = REACH if platform == "Mac" else LOUNGE
        compare_resources(ROOT / "Apps" / platform / "Cat", resources, frames, archive)


def check_disk_bundle(resources, archive):
    contents = resources / DISK_BUNDLE / "Contents"
    info = plistlib.loads(require_file(contents / "Info.plist", archive).read_bytes())
    if (not isinstance(info, dict) or info.get("CFBundlePackageType") != "BNDL"
            or info.get("CFBundleName") != Path(DISK_BUNDLE).stem):
        raise ValueError(f"Invalid {DISK_BUNDLE} metadata")
    engine = contents / "Resources" / "Engine"
    compare_resources(ROOT / "Sources/MacFreeSpace/Engine", engine, ENGINE_FILES, archive)
    # Inspector puts this directory first on Python's import path.
    if {item.name for item in engine.iterdir()} != ENGINE_FILES:
        raise ValueError(f"Unexpected files in {engine}")


def check_phone_resources(bundle):
    def fail(error):
        raise error

    for parent, folders, files in os.walk(bundle, onerror=fail):
        for name in folders + files:
            if name.casefold() == DISK_BUNDLE.casefold() or name.casefold().endswith((".py", ".pyc", ".pyo")):
                raise ValueError(f"Mac-only resource in iPhone app: {Path(parent) / name}")


def catalog_info(path):
    assets = json.loads(subprocess.check_output(["xcrun", "assetutil", "--info", str(path)]))
    if not isinstance(assets, list) or not all(isinstance(asset, dict) for asset in assets):
        raise ValueError("Invalid Assets.car metadata")
    return assets


def room_digest(assets, name):
    matches = [asset.get("SHA1Digest") for asset in assets if asset.get("Name") == name
               and asset.get("AssetType") == "Image" and asset.get("Idiom") in ("phone", "universal")]
    if len(matches) != 1 or not isinstance(matches[0], str) or not matches[0].strip():
        raise ValueError(f"Expected one identifiable {name} background")
    return matches[0]


def icon_digest(assets):
    matches = [asset.get("SHA1Digest") for asset in assets
               if asset.get("Name") == "AppIcon" and asset.get("AssetType") == "Icon Image"
               and asset.get("Idiom") in ("phone", "universal")
               and asset.get("PixelWidth") == asset.get("PixelHeight") == 1024]
    if len(matches) != 1 or not isinstance(matches[0], str) or not matches[0].strip():
        raise ValueError("Expected one identifiable 1024x1024 iPhone AppIcon")
    return matches[0]


def check_icons(app):
    icon = app / "AppIcon60x60@2x.png"
    with tempfile.TemporaryDirectory() as tmp:
        decoded = Path(tmp) / "decoded.png"
        info = subprocess.check_output([
            "sips", "-g", "format", "-g", "pixelWidth", "-g", "pixelHeight", str(icon),
        ]).decode().splitlines()
        subprocess.run(["sips", "-s", "format", "png", str(icon), "--out", str(decoded)],
                       check=True, stdout=subprocess.DEVNULL)
        require_file(decoded)
    if not {"format: png", "pixelWidth: 120", "pixelHeight: 120"}.issubset(line.strip() for line in info):
        raise ValueError(f"Unreadable or incorrectly sized iPhone icon {icon}")
    assets = catalog_info(app / "Assets.car")
    if not any(asset.get("Platform") == "ios" for asset in assets):
        raise ValueError("Expected an iOS asset catalog")
    actual_icon = icon_digest(assets)
    source = ROOT / "Apps/iPhone/Assets.xcassets"
    rooms = () if shared_art() else ("LoungeSage", "LoungeTerracotta")
    if rooms:
        # Xcode currently stores these two JPEG renditions without transcoding.
        catalog = (app / "Assets.car").read_bytes()
        for name in rooms:
            room_digest(assets, name)
            room = source / (name + ".imageset") / "room.jpg"
            if not room.is_file() or not room.stat().st_size or room.read_bytes() not in catalog:
                raise ValueError(f"Cannot verify {name} against its source JPEG")
    # Compare named renditions and the standalone optimized PNG with the same toolchain.
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["xcrun", "actool", str(source), "--compile", tmp, "--platform", "iphoneos",
                        "--minimum-deployment-target", "17.0", "--target-device", "iphone",
                        "--compress-pngs", "--app-icon", "AppIcon",
                        "--output-partial-info-plist", str(Path(tmp) / "Info.plist")],
                       check=True, stdout=subprocess.DEVNULL)
        reference = catalog_info(Path(tmp) / "Assets.car")
        if actual_icon != icon_digest(reference) or icon.read_bytes() != (Path(tmp) / icon.name).read_bytes():
            raise ValueError("The iPhone AppIcon differs from the release checkout")
    for name in rooms:
        if room_digest(assets, name) != room_digest(reference, name):
            raise ValueError(f"Wrong background for {name}")


def slice_uuids(path, architectures):
    output = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", str(path)])
    uuids = {}
    for line in output.decode().splitlines():
        match = re.match(r"^UUID: ([\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}) \((\w+)\) ", line)
        if not match or match[2] in uuids:
            raise ValueError(f"Invalid or duplicate UUID record in {path}")
        uuids[match[2]] = match[1].lower()
    if sorted(uuids) != architectures:
        raise ValueError(f"Missing or unexpected UUID architecture in {path}")
    return uuids


def macho_slices(binary, kind):
    header = subprocess.check_output(["xcrun", "otool", "-arch", "all", "-hv", str(binary)])
    slices = [line.split() for line in header.decode().splitlines() if line.lstrip().startswith("MH_")]
    if not slices or any(len(row) < 5 or row[0] != "MH_MAGIC_64" or row[4] != kind
                         for row in slices):
        raise ValueError(f"Expected 64-bit Mach-O {kind} in {binary}")
    return sorted(row[1].lower() for row in slices)


def check_symbols(binary, symbols, architectures):
    if macho_slices(symbols, "DSYM") != architectures:
        raise ValueError(f"Wrong dSYM architectures in {symbols}")
    if slice_uuids(binary, architectures) != slice_uuids(symbols, architectures):
        raise ValueError(f"{binary.name} executable and dSYM UUIDs differ")
    for arch in architectures:
        commands = subprocess.check_output(["xcrun", "otool", "-arch", arch, "-l", str(symbols)])
        section = re.search(rb"sectname __debug_info\s+segname __DWARF\s+addr 0x[0-9a-fA-F]+\s+size (0x[0-9a-fA-F]+)\s", commands)
        if not section or not int(section[1], 16):
            raise ValueError(f"Missing __DWARF __debug_info for {arch} in {symbols}")


def check_binary(binary, platform, deployment):
    slices = macho_slices(binary, "EXECUTE")
    supported = {"arm64"} if platform == "IOS" else {"arm64", "x86_64"}
    if any(cpu not in supported for cpu in slices):
        raise ValueError(f"Unsupported {platform} architecture in {binary}")

    builds = subprocess.check_output(["xcrun", "vtool", "-show-build", str(binary)])
    commands = builds.decode().split("Load command ")[1:]
    expected = [["cmd", "LC_BUILD_VERSION"], ["platform", platform], ["minos", deployment]]
    if len(commands) != len(slices):
        raise ValueError(f"Expected one build version per architecture in {binary}")
    for command in commands:
        fields = [line.split() for line in command.splitlines()]
        if [row for row in fields if row and row[0] in ("cmd", "platform", "minos")] != expected:
            raise ValueError(f"Expected {platform} {deployment} in every architecture of {binary}")
    return slices


def check_wifi(info):
    if info.get("NSBonjourServices") != ["_maclounge-wifi._tcp"]:
        raise ValueError("Expected the MacLounge Wi-Fi service in NSBonjourServices")
    description = info.get("NSLocalNetworkUsageDescription")
    if not isinstance(description, str) or not description.strip():
        raise ValueError("Missing NSLocalNetworkUsageDescription for Wi-Fi reconnection")


def check_finder_description(info):
    description = info.get("NSAppleEventsUsageDescription")
    if not isinstance(description, str) or not description.strip():
        raise ValueError("Missing NSAppleEventsUsageDescription for Finder selection")


def check_mac_export(app, expected, symbols, architectures):
    contents = app / "Contents"
    info = plistlib.loads(require_file(contents / "Info.plist", app).read_bytes())
    if not isinstance(info, dict) or any(info.get(k) != v for k, v in expected.items()):
        raise ValueError("Mac export metadata differs from the checked archive")
    check_wifi(info)
    check_finder_description(info)
    binary = require_file(contents / "MacOS" / expected["CFBundleExecutable"], app)
    if (not os.access(binary, os.X_OK)
            or check_binary(binary, "MACOS", expected["LSMinimumSystemVersion"]) != architectures):
        raise ValueError("Mac export executable differs from the checked archive")
    check_symbols(binary, symbols, architectures)
    for arch in architectures:
        raw = subprocess.check_output(["codesign", "-d", "--arch", arch, "--entitlements", "-", "--xml", str(app)])
        try:
            rights = plistlib.loads(raw)
        except (ValueError, plistlib.InvalidFileException, ExpatError) as error:
            raise ValueError(f"Unreadable Mac export entitlements for {arch}") from error
        if not isinstance(rights, dict) or rights.get("com.apple.security.automation.apple-events") is not True:
            raise ValueError(f"Missing Finder automation entitlement for {arch}")
    resources = contents / "Resources"
    check_manifest(resources, app, "Mac")
    check_art(resources, app, "Mac")
    check_disk_bundle(resources, app)


def check_archives(root, version, build, mac_export=None):
    xcode = None
    for target, platform, minimum, deployment in [
        ("Mac", "macosx", "LSMinimumSystemVersion", "14.0"),
        ("Phone", "iphoneos", "MinimumOSVersion", "17.0"),
    ]:
        name = "MacLounge" + target
        archive = root / (name + ".xcarchive")
        metadata = plistlib.loads(require_file(archive / "Info.plist", archive).read_bytes())
        properties = metadata.get("ApplicationProperties") if isinstance(metadata, dict) else None
        if not isinstance(properties, dict):
            raise ValueError(f"Missing ApplicationProperties in {archive}")
        app_path = f"Applications/{name}.app"
        if properties.get("ApplicationPath") != app_path:
            raise ValueError(f"Expected {app_path} in {archive}")
        app = archive / "Products" / app_path
        bundle = app / "Contents" if target == "Mac" else app
        info = plistlib.loads(require_file(bundle / "Info.plist", archive).read_bytes())
        if not isinstance(info, dict):
            raise ValueError(f"Invalid Info.plist in {name}")
        check_wifi(info)
        expected = {
            "CFBundleIdentifier": "org.maclounge." + target.lower(),
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
        }
        for key, value in expected.items():
            if properties.get(key) != value:
                raise ValueError(f"{name} archive {key} expected {value!r}, found {properties.get(key)!r}")
        expected.update({"CFBundleExecutable": name, "DTPlatformName": platform, minimum: deployment})
        expected["CFBundlePackageType"] = "APPL"
        expected["CFBundleSupportedPlatforms"] = ["MacOSX" if target == "Mac" else "iPhoneOS"]
        toolchain = info.get("DTXcodeBuild")
        if not isinstance(toolchain, str) or not toolchain.strip():
            raise ValueError(f"{name} has an invalid DTXcodeBuild")
        if xcode is None:
            xcode = toolchain
        expected["DTXcodeBuild"] = xcode
        for key, value in expected.items():
            if info.get(key) != value:
                raise ValueError(f"{name} {key} expected {value!r}, found {info.get(key)!r}")
        binary = bundle / "MacOS" / name if target == "Mac" else bundle / name
        require_file(binary, archive)
        if not os.access(binary, os.X_OK):
            raise ValueError(f"Missing execute permission on {binary}")
        actual = check_binary(binary, "MACOS" if target == "Mac" else "IOS", deployment)
        declared = properties.get("Architectures")
        if (not isinstance(declared, list) or not all(isinstance(cpu, str) for cpu in declared)
                or sorted(declared) != actual or len(set(actual)) != len(actual)):
            raise ValueError(f"{name} archive Architectures {declared!r} do not match {actual!r}")
        symbols = archive / "dSYMs" / (name + ".app.dSYM") / "Contents/Resources/DWARF" / name
        require_file(symbols, archive)
        check_symbols(binary, symbols, actual)
        resources = bundle / "Resources" if target == "Mac" else bundle
        folder = "Mac" if target == "Mac" else "iPhone"
        check_manifest(resources, archive, folder)
        check_art(resources, archive, folder)
        if target == "Mac":
            check_finder_description(info)
            check_disk_bundle(resources, archive)
            if mac_export is not None:
                check_mac_export(mac_export, expected, symbols, actual)
        else:
            check_phone_resources(bundle)
            family = info.get("UIDeviceFamily")
            if family != [1] or type(family[0]) is not int:
                raise ValueError("UIDeviceFamily must target only iPhone")
            require_file(bundle / "Assets.car", archive)
            icons = info.get("CFBundleIcons")
            icon = icons.get("CFBundlePrimaryIcon") if isinstance(icons, dict) else None
            if not isinstance(icon, dict) or icon.get("CFBundleIconName") != "AppIcon":
                raise ValueError("Missing primary iPhone AppIcon")
            files = icon.get("CFBundleIconFiles")
            if not isinstance(files, list) or "AppIcon60x60" not in files:
                raise ValueError("Missing primary iPhone AppIcon")
            require_file(bundle / "AppIcon60x60@2x.png", archive)
            check_icons(bundle)
    return xcode


def check_project():
    settings = subprocess.check_output([
        "xcodebuild", "-project", "MacLounge.xcodeproj", "-scheme", "MacLoungeMac",
        "-configuration", "Release", "-destination", "generic/platform=macOS",
        "-showBuildSettings", "-json",
    ])
    mac = [row["buildSettings"] for row in json.loads(settings) if row.get("target") == "MacLoungeMac"]
    if len(mac) != 1 or mac[0].get("ENABLE_HARDENED_RUNTIME") != "YES":
        raise ValueError("Expected ENABLE_HARDENED_RUNTIME=YES on the MacLoungeMac Release target")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--mac-export", type=Path, help="Also match an exported Mac app to this archive pair")
    args = parser.parse_args()
    try:
        xcode = check_archives(args.directory, args.version, args.build, args.mac_export)
        check_project()
    except (ValueError, OSError, ExpatError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Release check failed. {error}\n")
    print(f"Both archives match {args.version} ({args.build}), Xcode build {xcode}.")
    if args.mac_export is not None:
        print("Mac export UUIDs match the archive symbols and required resources match the checkout.")
    print("Mac Release project setting ENABLE_HARDENED_RUNTIME=YES.")
    print("Signing, notarization, TestFlight and installation require separate verification.")


if __name__ == "__main__":
    main()
