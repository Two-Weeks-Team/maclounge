"""Check the two unsigned Release archives against the intended app version."""

import argparse
import json
import plistlib
import subprocess
from pathlib import Path


def require_file(path):
    if not path.is_file() or path.stat().st_size == 0:
        raise ValueError(f"Missing or empty file {path}")


def check_archives(root, version, build):
    xcode = None
    for target, platform, minimum, deployment in [
        ("Mac", "macosx", "LSMinimumSystemVersion", "14.0"),
        ("Phone", "iphoneos", "MinimumOSVersion", "17.0"),
    ]:
        name = "MacLounge" + target
        app = root / (name + ".xcarchive") / "Products/Applications" / (name + ".app")
        bundle = app / "Contents" if target == "Mac" else app
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        if not isinstance(info, dict):
            raise ValueError(f"Invalid Info.plist in {name}")
        expected = {
            "CFBundleIdentifier": "org.maclounge." + target.lower(),
            "CFBundleExecutable": name,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
            "DTPlatformName": platform,
            minimum: deployment,
        }
        if not info.get("DTXcodeBuild"):
            raise ValueError(f"{name} is missing DTXcodeBuild")
        if xcode is None:
            xcode = info["DTXcodeBuild"]
        expected["DTXcodeBuild"] = xcode
        for key, value in expected.items():
            if info.get(key) != value:
                raise ValueError(f"{name} {key} expected {value!r}, found {info.get(key)!r}")
        if target == "Mac":
            require_file(bundle / "MacOS" / name)
        else:
            require_file(bundle / name)
            require_file(bundle / "Assets.car")
            icons = info.get("CFBundleIcons")
            icon = icons.get("CFBundlePrimaryIcon") if isinstance(icons, dict) else None
            if not isinstance(icon, dict) or icon.get("CFBundleIconName") != "AppIcon":
                raise ValueError("Missing primary iPhone AppIcon")
            files = icon.get("CFBundleIconFiles")
            if not isinstance(files, list) or "AppIcon60x60" not in files:
                raise ValueError("Missing primary iPhone AppIcon")
            require_file(bundle / "AppIcon60x60@2x.png")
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
    args = parser.parse_args()
    try:
        xcode = check_archives(args.directory, args.version, args.build)
        check_project()
    except (ValueError, OSError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Release check failed. {error}\n")
    print(f"Both archives match {args.version} ({args.build}), Xcode build {xcode}.")
    print("Mac Release project setting ENABLE_HARDENED_RUNTIME=YES.")
    print("Signing, notarization, TestFlight and installation require separate verification.")


if __name__ == "__main__":
    main()
