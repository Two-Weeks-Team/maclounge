# Build and verify a release

Use one Git commit for both apps. Record the full SHA, marketing version, build number, and Xcode version in the release notes or verification record. Confirm the iPhone version and build number in App Store Connect before uploading.

The checkout uses the MIT license. The screenshots come from MacLounge, and the iPhone icon was created for this project with image generation. [iPhone icon artwork](../Apps/iPhone/Assets.xcassets/AppIcon.appiconset/AppIcon.png)

## Mac archive and notarization

Generate the project from a clean checkout. Archive the **MacLoungeMac** Release scheme with the distribution team selected. In Xcode Organizer, choose **Developer ID** distribution and export the Developer ID Application–signed app. Use a keychain profile configured for the authorized Apple developer team. [Apple Developer ID](https://developer.apple.com/developer-id/)

From the directory containing the exported app, verify the signature, submit the ZIP, and attach the accepted notarization ticket before creating the download. The archive contains `MacLoungeMac.app`, with the bundle display name MacLounge. Set `maclounge_app` to the exported filename and replace `MacLounge-Notary` with the existing keychain profile for the team.

```sh
maclounge_app=MacLoungeMac.app
codesign --verify --strict --verbose=2 "$maclounge_app"
ditto -c -k --sequesterRsrc --keepParent "$maclounge_app" MacLounge-submission.zip
xcrun notarytool submit MacLounge-submission.zip --keychain-profile MacLounge-Notary --wait
```

After the service reports `Accepted`, staple and validate the app. Record the notarization submission and status.

```sh
xcrun stapler staple "$maclounge_app"
xcrun stapler validate "$maclounge_app"
ditto -c -k --sequesterRsrc --keepParent "$maclounge_app" MacLounge-macOS.zip
shasum -a 256 MacLounge-macOS.zip
```

Check the final download on a clean Mac under its default security settings. [Apple notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

## iPhone archive and TestFlight

Archive the **MacLoungePhone** Release scheme on a generic iOS device destination. Upload the build to the `org.maclounge.phone` app record using an App Store Connect account with upload permission. Wait for processing and confirm the version and build number. [Apple build upload guide](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)

Add the processed build and authorized testers to the appropriate TestFlight group. Verify that a tester receives the invitation and installs that build on the iPhone. [TestFlight internal testing](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/) · [TestFlight external testing](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/)

## Verify a clean installation

Have a tester with an unused Mac environment and an iPhone without a saved MacLounge registration follow the [installation steps](../README.md#install-the-beta). Capture the USB registration, Wi-Fi reconnection after cable removal, and the Downloads folder opening from the iPhone. Record both devices' OS versions and the release identifiers. Keep a short recording that omits device identifiers, registration codes, and personal data.

During the same session, record the history graph switching from **CPU Usage** to **Memory Usage** and back at five-second intervals. Check **10 min**, **30 min**, and **1 hr**, and verify that the selected range carries over between metrics. Briefly leave and reopen the app to verify that rotation resumes from CPU. Confirm that both graphs leave gaps during interruptions and that the current **Memory Pressure** label and memory capacity stay visible. With sharing on, compare **Disk Free** and **Disk Total** against the Mac's home volume. Turn off **Show Disk Space on iPhone** on the Mac and verify that both rows disappear after the next update. Return sharing to its initial setting.

On the Mac, capture the time, an interval CPU reading in percent, and the current memory pressure flags alongside the iPhone observations. The second `top` CPU report covers one sampling interval. Compare `100 − idle` with the iPhone's whole-percent reading from the corresponding interval. The macOS pressure flags use 1 for normal, 2 for warning, and 4 for critical.

```sh
date -u
top -l 2 -s 1 -n 0 | awk '/^CPU usage:/ { reading = $0 } END { print reading }'
sysctl -n kern.memorystatus_vm_pressure_level
```

Read both capacities from the same filesystem and use the app's decimal byte formatter to match the visible units and rounding.

```sh
swift - <<'SWIFT'
import Foundation

let volume = try FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
for (label, key) in [("Disk Free", FileAttributeKey.systemFreeSize), ("Disk Total", .systemSize)] {
    if let bytes = (volume[key] as? NSNumber)?.int64Value {
        print("\(label) \(bytes) bytes (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)))")
    }
}
SWIFT
```

Record the exact step, result, and message for any failure. Once the prerequisite is available, resume at that step and record the new result.
