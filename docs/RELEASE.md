# Maintainer release procedure

Follow this procedure to prepare a distribution candidate and verify it on clean devices. The [README](../README.md#build-and-connect) gives the current source installation steps.

Use one Git commit for both apps. Record the full SHA, marketing version, build number, and Xcode version. Check the iPhone version and build number against the App Store Connect record before uploading.

The README shows MacLounge receiving live readings from a Mac over USB on an iPhone 13. The Mac images show the app and its screen recording guide. The iPhone icon was created for this project with image generation. [MIT license](../LICENSE) · [iPhone icon artwork](../Apps/iPhone/Assets.xcassets/AppIcon.appiconset/AppIcon.png)

## Build both Release archives locally

Start from a clean checkout of the candidate commit. Replace the sample version and build number below before building both unsigned archives. Keep this shell open for verification.

```sh
maclounge_version=0.1.0
maclounge_build=1
maclounge_archives=$(mktemp -d) && (
set -e
echo "$maclounge_archives"
git rev-parse HEAD
xcodebuild -version
xcodegen generate
xcodebuild -project MacLounge.xcodeproj -scheme MacLoungeMac -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$maclounge_archives/MacLoungeMac.xcarchive" \
  MARKETING_VERSION="$maclounge_version" CURRENT_PROJECT_VERSION="$maclounge_build" CODE_SIGNING_ALLOWED=NO archive
xcodebuild -project MacLounge.xcodeproj -scheme MacLoungePhone -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$maclounge_archives/MacLoungePhone.xcarchive" \
  MARKETING_VERSION="$maclounge_version" CURRENT_PROJECT_VERSION="$maclounge_build" CODE_SIGNING_ALLOWED=NO archive
cd "$maclounge_archives"
shasum -a 256 MacLoungeMac.xcarchive/Products/Applications/MacLoungeMac.app/Contents/MacOS/MacLoungeMac \
  MacLoungePhone.xcarchive/Products/Applications/MacLoungePhone.app/MacLoungePhone > executables.sha256
)
```

Once both archive commands succeed, run these checks from the same checkout and shell.

```sh
(cd "$maclounge_archives" && shasum -a 256 -c executables.sha256) &&
python3 -B -m unittest discover -s Tests/Release &&
python3 Scripts/check_archives.py "$maclounge_archives" --version "$maclounge_version" --build "$maclounge_build"
```

Keep the original executable hashes with the commit SHA and build logs. The script compares the executable and dSYM UUIDs for every architecture. A matching pair alone cannot establish which commit produced the files. The script also checks identifiers, versions, deployment targets, platforms, declared architectures, Xcode build numbers, all 32 shared cat frames, 32 animation strips, room backgrounds and props, the 15 iPhone living room images, the iPhone icon and the generated Mac Release project's Hardened Runtime setting. Verify the exported app signature, notarization, TestFlight processing and clean installation separately.

Review the [API reasons](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) whenever data use changes. Both apps use private preferences and elapsed time. The iPhone checks file identity inside its app container during cleanup retries. The Mac displays disk space, checks available capacity before copying and uses file metadata to verify local comparisons and moves. The checker compares the declared reasons against the expected sets. Review the data flows separately.

- Confirm that **Show Disk Space on iPhone** starts off. Enable it only for the same person's paired iPhone over USB or local Wi-Fi. Check the capacity readings and low-space alert.
- Use a test account with disposable files in Downloads and a separate favorite folder. With live readings, tap the free space reading on the iPhone to open the storage page. Verify that **Review Files** is available before a low-space alert. To test the alert separately, set the threshold above available space (maximum 100 GB) and keep readings live for two minutes. If the test volume has too much free space, record the alert check as pending and use a suitable test Mac. Avoid filling a disk to force an alert.
- Attach a writable external APFS or Mac OS Extended drive with sufficient space **before** requesting the list. Use **Review Files** on the storage page. Repeat the scan after changing the destination drive or favorite folder. Check the folder name, file names and sizes for both Downloads and the chosen folder. Use **Show in Finder** and verify the selected file. After Finder confirms the selection, check the modification date and destination details in the move confirmation. Only move a disposable copy. Verify the result, record unavailable cases separately and restore the original settings. Review whether the permission and declared reasons cover each use before distributing.
- Turn sharing off and check the first poll **created on the Mac after that change**. A poll already in transit can still arrive. Capacity, suggestions, file lists, selections, names and detailed measurements should disappear. New requests should be refused. An already accepted move can still report its request status and a result without file details.
- **Inspect Disk Space…** is independent of sharing. Confirm that the local comparisons, inspection reports and Finder paths stay on the Mac.

The Mac also checks ownership and permissions along the Python installation path and rechecks the executable’s identity and change time before launching an interpreter. This automatic local integrity check reaches outside the selected folder. Neither folder selection nor displaying dates explains that use. Record it separately alongside the internal disk inventory when reviewing the Developer ID build. The [required reason API guidance](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) describes submission requirements for other platforms. The Mac manifest comparison verifies the recorded declarations only. Resolve any applicable additional disclosure requirements before distribution. The iPhone does not include this runtime or engine.

Run the checker from the checkout that built both archives. It compares each app's privacy manifest with its source and checks the Mac's bundled [Disk Space](disk-space.md) engine and sample against that checkout. The iPhone app must exclude the Mac bundle and Python files. If a resource differs, confirm the checkout and rebuild both archives before signing. When changing the engine file set, review the list in `Scripts/check_archives.py` alongside the packaging change.

## Prepare signed archives

Use the same clean commit and candidate values for distribution. Command-line overrides above do not persist in the generated project. After generating it, select the authorized team and set **Version** and **Build** in both app targets to the recorded values. Do this again after any regeneration. Use the Release schemes and generic destinations, with signing enabled. Record the paths of the new archives from Organizer.

Before exporting or uploading, rerun the product and resource checks on the signed archives. Replace both paths with absolute paths and set `maclounge_team` to the ten-character Team ID from the authorized developer account, independently of these products. Use the same shell, checkout and version variables as above. Stop on any mismatch. Disable automatic version and build number changes during distribution. Verify the team, signing identity, version and build shown by Organizer.

```sh
check_candidate() (
  set -eu
  plist="$1/Info.plist"
  if [ "$2" = org.maclounge.mac ]; then plist="$1/Contents/Info.plist"; fi
  test "$(plutil -extract CFBundleIdentifier raw "$plist")" = "$2" || exit 1
  test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "${maclounge_version:?}" || exit 1
  test "$(plutil -extract CFBundleVersion raw "$plist")" = "${maclounge_build:?}" || exit 1
  printf '%s\n' "${maclounge_team:?}" | grep -Eq '^[A-Z0-9]{10}$' || exit 1
  codesign --verify --deep --strict --verbose=2 "$1" || exit 1
  codesign --verify -R="anchor apple generic and identifier \"$2\" and certificate leaf[subject.OU] = \"$maclounge_team\"" "$1" || exit 1
  if [ "$2" = org.maclounge.mac ]; then
    slices=$(lipo -archs "$1/Contents/MacOS/MacLoungeMac") || exit 1
    test -n "$slices" || exit 1
    for cpu in $(printf '%s' "$slices"); do
      details=$(codesign --display --arch "$cpu" --verbose=2 "$1" 2>&1) || exit 1
      printf '%s\n' "$details" | grep -Eq '^CodeDirectory .*flags=.*\([^)]*runtime[),]' || exit 1
    done
  fi
)
maclounge_team=REPLACE_WITH_TEAM_ID
mac_archive="/path/to/signed/MacLoungeMac.xcarchive"
phone_archive="/path/to/signed/MacLoungePhone.xcarchive"
signed_pair=$(mktemp -d) &&
ln -s "$mac_archive" "$signed_pair/MacLoungeMac.xcarchive" &&
ln -s "$phone_archive" "$signed_pair/MacLoungePhone.xcarchive" &&
python3 -B Scripts/check_archives.py "$signed_pair" --version "$maclounge_version" --build "$maclounge_build" &&
check_candidate "$mac_archive/Products/Applications/MacLoungeMac.app" org.maclounge.mac &&
check_candidate "$phone_archive/Products/Applications/MacLoungePhone.app" org.maclounge.phone
```

## Mac archive and notarization

In Xcode Organizer, select the verified **MacLoungeMac** archive, choose **Developer ID** distribution and export the Developer ID Application–signed app. Use a keychain profile configured for the authorized Apple developer team. [Apple Developer ID](https://developer.apple.com/developer-id/)

From the same release checkout and shell, set `maclounge_app` to the absolute path of the export. Check its UUIDs against the signed archive, its required resources against source and its [Developer ID Application requirement](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/Procedures/Procedures.html) in addition to the team and Hardened Runtime. The checker requires a Finder automation usage description and the Apple Events entitlement on every exported architecture. Test Finder consent and selection on the clean Mac separately. The checker verifies the Bonjour service and local network usage description on both platforms. Use the archive's Xcode version to reproduce the iPhone icon, compressed PNG and named background renditions. Replace `MacLounge-Notary` with the existing keychain profile for the team. Start without an existing submission ZIP.

```sh
maclounge_app="/path/to/export/MacLoungeMac.app"
test ! -e MacLounge-submission.zip &&
python3 -B Scripts/check_archives.py "$signed_pair" --version "$maclounge_version" --build "$maclounge_build" --mac-export "$maclounge_app" &&
check_candidate "$maclounge_app" org.maclounge.mac &&
codesign --verify -R='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$maclounge_app" &&
ditto -c -k --sequesterRsrc --keepParent "$maclounge_app" MacLounge-submission.zip &&
xcrun notarytool submit MacLounge-submission.zip --keychain-profile MacLounge-Notary --wait
```

After the service reports `Accepted`, staple and validate the app. Record the notarization submission and status.

```sh
xcrun stapler staple "$maclounge_app"
xcrun stapler validate "$maclounge_app"
ditto -c -k --sequesterRsrc --keepParent "$maclounge_app" MacLounge-macOS.zip
shasum -a 256 MacLounge-macOS.zip > MacLounge-macOS.zip.sha256
shasum -a 256 -c MacLounge-macOS.zip.sha256
```

Publish the archive and checksum together on the same [GitHub release](https://github.com/Two-Weeks-Team/maclounge/releases). Check the final download on a clean Mac under its default security settings. [Apple notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

## iPhone archive and TestFlight

The local **MacLoungePhone** archive may carry a development signature. In Organizer, choose App Store Connect distribution. Verify the authorized team, Apple Distribution signing identity and distribution profile in the signing summary before proceeding. Upload to the `org.maclounge.phone` app record using an account with upload permission. Wait for processing and confirm the version and build number. [Apple build upload guide](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)

MacLounge uses CryptoKit AES-GCM to encrypt and authenticate traffic between the Mac and iPhone. In App Store Connect, open the iOS build under **TestFlight** and have the person responsible for export compliance answer the questions for the app's actual use of encryption and planned distribution. If Apple requires documentation, follow the instructions to attach it. Confirm the build has cleared **Missing Compliance** before assigning it to testers. [Apple export compliance overview](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance) · [TestFlight export compliance](https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-export-compliance-information-for-beta-builds)

Add the processed build and authorized testers to the appropriate TestFlight group. Verify that a tester receives the invitation and installs that build on the iPhone. [TestFlight internal testing](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/) · [TestFlight external testing](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/)

## Verify a clean installation

When the signed Mac download and processed TestFlight build are available, have a tester use a clean Mac environment and an iPhone without a saved MacLounge registration.

1. Download the Mac ZIP and checksum from the same release. Run `shasum -a 256 -c MacLounge-macOS.zip.sha256` in their download directory. Unzip the app, move it to **Applications**, and open it under the Mac's default security settings.
2. Install the invited build from TestFlight. Connect the iPhone with a data-capable USB cable, trust the Mac if asked, and open both apps.
3. Tap **Show Registration Code** on the iPhone. Select the USB device on the Mac, enter the six-digit code, and click **Register**. Tap the cable icon on the iPhone and confirm **Connected via USB** in **Connection Help**.
4. Allow local network access when prompted. With both apps open on the same Wi-Fi network, unplug the cable and wait for **Connected via Wi-Fi** in **Connection Help**. Tap **Done** and check that the room shows a Wi-Fi icon with a checkmark. Confirm **Readings received** keeps increasing on the Mac. On the iPhone, open the **…** menu, choose **Mac Actions**, then tap **Open Folder** once. The action runs immediately. Confirm that Finder opens **Downloads** on the Mac and that the iPhone reports success. If another folder opens, record the mismatch. Use **Reset to Downloads** on the Mac and repeat the action. A clean install should open Downloads without this step. Reconnect the cable and confirm the return to USB.

Record both devices' OS versions, the release identifiers, and a short recording of the connection and first action. Keep device identifiers, registration codes, and personal data out of the recording.

### Check Disk Space on a clean Mac

Test the optional Mac utility separately so that installing its runtime cannot affect the first registration test.

1. Before installing any developer tools, open **Inspect Disk Space…** from the Mac window. Choose **Explore a sample** and confirm the **Sample data · not a live scan** label and category list. Click the home icon to return to the start. Repeat from the menu bar.
2. Create an unsynced folder directly under your home folder, such as `~/MacLounge-Test`. Save a short line of text in a new file there and duplicate it in Finder. Leave only those two nonempty files in the folder. Content comparisons skip paths with names such as `orca`, `workspaces`, `Library`, `Dropbox` and `OneDrive`. Other sync folders can contain downloaded files that will be read. Use **Choose a folder**, select your test folder, choose **Duplicates** and click **Inspect**. If Python 3.14 is missing, record the guidance. Click **Back to start** and confirm that the sample still opens.
3. For a live check, use a [supported Python 3.14 installation](disk-space.md). Repeat the folder check and verify that the two files form one group. Use **Show in Finder** to confirm the paths. Leave both files intact. Record the runtime version and result without including paths in shared logs.

### Check live readings

Check the living room after pairing, in portrait and landscape and at the largest text size. Relaunch with the Mac disconnected and confirm the room, not the registration screen, appears first, in the look the Mac last sent. Change the Mac appearance and confirm the room follows it. Verify that the food and water levels fall as CPU and memory usage rise. Record the TV switching between CPU and memory history every five seconds; the bowl readings and **Memory Pressure** stay visible throughout. Tap the TV title, choose **Keep CPU**, relaunch and confirm the choice holds; choose **Automatic** to resume. With disk sharing enabled, tap the drive to open the storage page.

Check **10 min**, **30 min**, and **1 hr**. Confirm that the range carries over between CPU and memory. Leave the app briefly and return to verify that the rotation resumes. Confirm gaps in the history after interruptions and **Updates Paused** when readings stop.

Enable **Show Disk Space on iPhone** and compare the drive's **Disk Free** reading (free / total) against the Mac's home volume. Turn sharing off and verify that the drive's reading disappears after the next update. Restore the tester's initial setting.

On the Mac, capture the time, an interval CPU reading in percent, and the current memory pressure flags alongside the iPhone observations. The second `top` CPU report covers one sampling interval. Compare `100 − idle` with the iPhone's whole-percent reading from the corresponding interval. The macOS pressure flags use 1 for normal, 2 for warning, and 4 for critical.

```sh
date -u
top -l 2 -s 1 -n 0 | awk '/^CPU usage:/ { reading = $0 } END { print reading }'
sysctl -n kern.memorystatus_vm_pressure_level
```

Read both capacities from the same filesystem. The built-in JavaScript interpreter uses Foundation's decimal byte formatter to match the app's units and rounding.

```sh
/usr/bin/osascript -l JavaScript <<'JXA'
ObjC.import('Foundation')
const volume = $.NSFileManager.defaultManager.attributesOfFileSystemForPathError(
  $.NSHomeDirectory(), null
)
const capacities = [
  ['Disk Free', $.NSFileSystemFreeSize],
  ['Disk Total', $.NSFileSystemSize],
]
for (const [label, key] of capacities) {
  const bytes = ObjC.unwrap(volume.objectForKey(key))
  const formatted = ObjC.unwrap($.NSByteCountFormatter.stringFromByteCountCountStyle(
    bytes, $.NSByteCountFormatterCountStyleDecimal
  ))
  console.log(label + ' ' + bytes + ' bytes (' + formatted + ')')
}
JXA
```

Record the exact step, result, and message for any failure. Once the prerequisite is available, resume at that step and record the new result.
