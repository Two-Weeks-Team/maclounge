# MacLounge

MacLounge turns a spare iPhone into a USB dashboard and controller for your Mac. The iPhone shows CPU and memory usage history, current memory pressure, memory used and total memory, and free and total disk space. Use the dial to open your favorite folder, show all Mac windows, or capture the Mac screen.

<img src="docs/images/iphone-dashboard.png" alt="The MacLounge dashboard in an iPhone simulator with a CPU history graph, current memory pressure, free and total disk space, and the action dial" width="270">
<img src="docs/images/mac-settings.png" alt="MacLounge on macOS showing its USB connection, favorite folder, and screen capture settings" width="380">

The iPhone screenshot captures the CPU phase in an iPhone 16 simulator with sample readings and a simulated USB connection. The Mac screenshot shows the English app connected over USB on a Mac with a Korean system locale.

## Install the beta

You need macOS 14 or later, iOS 17 or later, a data-capable USB cable, and a Wi-Fi network shared by both devices.

1. When the beta is published, open its entry on [GitHub Releases](https://github.com/Two-Weeks-Team/maclounge/releases). Download **MacLounge-macOS.zip** and **MacLounge-macOS.zip.sha256** from the same release.
2. In Terminal, open the folder containing both downloads and verify the archive.

   ```sh
   shasum -a 256 -c MacLounge-macOS.zip.sha256
   ```

   When the command reports `MacLounge-macOS.zip: OK`, unzip the archive, move the MacLounge app to **Applications**, and open it.
3. Open the beta invitation on the iPhone and install MacLounge through TestFlight. Open MacLounge on both devices.

## Register and use the dashboard

1. Connect the iPhone with a data-capable USB cable. Keep it unlocked and trust the Mac if the iPhone asks.
2. On the iPhone, tap **Show Registration Code**. On the Mac, select the USB device, enter the six-digit code, and click **Register**. The iPhone should show **Connected via USB**.
3. Allow local network access if prompted. With both apps open on the same Wi-Fi network, unplug the cable and wait for **Connected via Wi-Fi**. Choose **Open Folder** on the iPhone and press **Run**. The Mac opens **Downloads** by default.
4. To change the folder, click **Choose Folder…** in the Mac app. Use **Show Disk Space on iPhone** to share both free space and total capacity for the Mac’s home volume. Before taking a screenshot, choose **Screen Recording Settings…** in the Mac app and click **Open Screen Recording Settings**. Turn on MacLounge in System Settings and reopen it if macOS asks. Screenshots stay on the Mac in **Pictures/MacLounge**.

The graph alternates between CPU and memory usage every five seconds and shows each as a percentage from 0% to 100%. The same range applies to both. It starts at 10 minutes, with options for 30 minutes or one hour. Periods without readings appear as gaps. Current memory pressure and memory used and total are shown separately. **Updates Paused** marks the last known readings when the connection stops.

The dashboard shows the active connection and returns to USB when you plug the cable back in. You can still use USB if local network access is off.

## Development

To build from source, install Xcode and XcodeGen, then generate the project from the checkout.

```sh
xcodegen generate
open MacLounge.xcodeproj
```

Run **MacLoungeMac** on the Mac. To run **MacLoungePhone** on an iPhone from Xcode, select your development team in **Signing & Capabilities**, enable Developer Mode on the iPhone, and select it as the run destination.

Run `swift test` for protocol compatibility, Mac action dispatch, metrics history, and disk-space sharing. Run the **MacLoungePhone** scheme on an iPhone simulator to test USB registration with a test peer, chart rotation, English labels under a Korean system locale, interrupted updates, foreground recovery, and the controls at larger text sizes.

- [Build and verify a release](docs/RELEASE.md)
- [Roadmap and milestone acceptance](docs/ROADMAP.md)
- [Development goal and completion criteria](docs/GOAL.md)
- [GitHub milestones](https://github.com/Two-Weeks-Team/maclounge/milestones)
- [MIT license](LICENSE)
