# MacLounge

MacLounge started as a way to give a spare iPhone a new job. It turns the phone into a live performance dashboard and control dial for your Mac. Open a favorite folder, show all windows, or take a screenshot on the Mac.

We published the source under the [MIT license](LICENSE) so anyone with a Mac and a spare iPhone can build and use it, see how it works, and adapt it to their setup.

<img src="docs/images/iphone-dashboard.gif" alt="MacLounge on an iPhone 13 connected over USB, cycling between live ten-minute CPU and memory graphs above the action dial" width="288">

The GIF uses consecutive screenshots from an iPhone 13 receiving live USB readings. The status bar is cropped. [CPU still](docs/images/iphone-dashboard-cpu.png) · [Memory still](docs/images/iphone-dashboard-memory.png)

## What it does

- **See what your Mac is doing.** Every five seconds, the iPhone switches between CPU and memory cards with their current readings and history graphs. Choose a 10-, 30-, or 60-minute view. The other metric's current reading and macOS Memory Pressure (Normal, Warning, or Critical) stay visible. Gaps show periods without readings. Reduce Motion turns off the crossfade.
- **Run a Mac action.** Pick a favorite with the dial or the three shortcuts, then press **Run**. Use the Mac app to choose the folder that **Open Folder** opens.
- **Stay connected.** Register once over USB. With local network access and both devices on the same Wi-Fi network, MacLounge can switch to Wi-Fi when you unplug and return to USB when you plug back in. The iPhone labels the active connection and marks paused updates.
- **See readings on the Mac too.** The MacLounge window and menu bar menu show the connection status, current CPU usage, and memory pressure.

## Build and connect

To run MacLounge today, build from source with macOS 14 or later, an iPhone with iOS 17 or later, Xcode, XcodeGen, and a data-capable USB cable.

```sh
git clone https://github.com/Two-Weeks-Team/maclounge.git
cd maclounge
xcodegen generate
open MacLounge.xcodeproj
```

1. Run the **MacLoungeMac** scheme on your Mac.
2. In the **MacLoungePhone** target's **Signing & Capabilities**, select your development team. Connect and trust the iPhone, turn on Developer Mode, and run **MacLoungePhone** from Xcode with the iPhone selected.
3. Tap **Show Registration Code** on the iPhone. On the Mac, select the USB device, enter the code, and click **Register**.
4. For Wi-Fi fallback, allow local network access when prompted and keep both devices on the same network. USB works with local network access off.

## Permissions and data

- The Mac sends readings to the registered iPhone over USB or local Wi-Fi. Turn on **Show Disk Space on iPhone** to show **Disk Free / Total** for the Mac's home volume.
- To use **Capture Screen**, open **Screen Recording Settings…** in the Mac app and click **Open Screen Recording Settings**. Enable MacLounge in System Settings and reopen it if macOS asks. Captures stay on the Mac in **Pictures/MacLounge**.

<details>
<summary>Mac dashboard and screen recording guide</summary>

<img src="docs/images/mac-settings.png" alt="The MacLounge Mac window showing the USB connection, current CPU usage, memory pressure and screen recording settings button" width="360">
<img src="docs/images/mac-screen-recording.png" alt="MacLounge's Screen Recording guide with the button that opens macOS privacy settings" width="360">

</details>

## Project status

USB readings and Mac actions were verified on a MacBook Pro and iPhone 13. MacLounge switched to Wi-Fi on the same network when the cable was unplugged and returned to USB when reconnected. [USB testing](https://github.com/Two-Weeks-Team/maclounge/pull/2) · [Wi-Fi and USB recovery testing](https://github.com/Two-Weeks-Team/maclounge/pull/3)

Today you can build and run MacLounge from source in Xcode. The first GitHub Release, a notarized Mac download, TestFlight, and clean-device installation verification are pending in M3. [Build from source](#build-and-connect) · [GitHub Releases](https://github.com/Two-Weeks-Team/maclounge/releases) · [M3 milestone](https://github.com/Two-Weeks-Team/maclounge/milestone/3)

See the [roadmap](docs/ROADMAP.md) and [GitHub milestones](https://github.com/Two-Weeks-Team/maclounge/milestones) for planned work and acceptance criteria.

Run `swift test` for package tests. The **MacLoungePhone** scheme also has simulator UI tests.

[Maintainer release procedure](docs/RELEASE.md)
