# MacLounge

[라운지 #32 · 합성 데모 실행과 검증](lounge/README.md)

I was using an iPhone on my desk for automated tests and hands-on validation of autonomous workflows. Between runs, I hated seeing that screen sit blank. The phone was already plugged into my Mac, so I gave its screen a job between tests.

MacLounge turns a spare iPhone into a live Mac system monitor and a quiet place for a cat to rest. At a glance, I can see what the CPU has been doing or whether the Mac is under memory pressure. The Mac Actions menu puts everyday actions, like opening my Downloads folder, within reach.

The [MIT-licensed source](LICENSE) is open so you can build MacLounge in Xcode, change it to suit your setup, and have some fun giving a spare phone a new job.

<p>
  <img src="docs/images/desk-setup.jpg" alt="MacLounge running on a USB-connected iPhone 13 in the creator's desk setup during an automation test" width="290">
  <img src="docs/images/iphone-lounge.png" alt="MacLounge on an iPhone 13 showing live CPU, memory, and disk readings above a white cat sleeping on a Terracotta cushion" width="235">
</p>

The photo shows my desk during an automation run. The screenshot shows an earlier lounge with live USB readings on an iPhone 13. [Current companion artwork](docs/cat-companion-art.md) · [Earlier dial layout](docs/images/iphone-dashboard.gif)

[Build from source](#build-and-connect) · [See what was tested](#project-status) · [Share feedback](https://github.com/Two-Weeks-Team/maclounge/issues)

## What it does

- **Inspect disk space on your Mac.** Open **Inspect Disk Space…** from the MacLounge window or menu bar. Compare downloads, review storage categories, or estimate compression savings. [Disk Space](docs/disk-space.md) works without pairing. Live scans require Python 3.14 from python.org or Homebrew.

- **Check the living room.** On a tall iPhone in portrait, the TV shows live history once a compatible Mac connects. Tap the food bowl for CPU or water for memory. Each number shows usage and each bowl holds the percentage left. A dash means the reading is unavailable. Tap the cat to get its attention, stroke it for a purring animation, or tap the yarn to draw its gaze.
- **Watch the light change.** The room follows your Mac’s appearance. iPhone display brightness subtly affects the room. The window estimates daylight and the Moon’s position and phase for Seoul without requesting your location.
- **Switch dashboards.** Choose **Classic Dashboard** from the iPhone menu for your decorated layout. Choose **Living Room** to return. Landscape, short screens, text sizes above the system default and older Macs use Classic automatically. In Classic the iPhone switches between CPU and memory graphs every five seconds by default. Tap **Auto** below the graph and choose **Keep CPU** or **Keep Memory** to follow one live graph. The iPhone remembers your choice when you reopen the app. Tap **CPU** or **Memory** and choose **Automatic** to resume switching. Choose a 10-, 30-, or 60-minute view. Both current readings and macOS Memory Pressure (Normal, Warning, or Critical) stay visible. Gaps show periods without readings. Reduce Motion turns off the crossfade.
- **Decorate the classic lounge.** On the Mac, open **Decorate Lounge…** and choose Terracotta or Sage. Drag the cushion, paper box and yarn ball to swap their places, or use **Move to…**. Click **Save**. The Mac shows **Applied on iPhone** once the phone confirms the layout. Tap the cat to pet it, or tap the ball twice to play. Choose **Invite to Your Mac** to send the cat across the desk. To keep the cat on your iPhone, open **Settings → Cat Visits** on your Mac and turn on **Keep Cat Visits Quiet**.
- **Find large files.** Turn on **Show Disk Space on iPhone** on your Mac. On your iPhone, tap the disk reading, then **Review Files**. Select a file from your favorite folder and tap **Show in Finder**. To move it, review the selected file and destination drive before confirming.
- **Switch folders.** Choose a new **Favorite Folder** on your Mac. The previous file list and any open move confirmation close on your iPhone at the next update. Tap **Review Files** for the new folder. A move already in progress continues.
- **Get a low space alert.** Choose a free space threshold on your Mac. If space stays below it for two minutes, tap the storage alert on your iPhone to open the same file review.
- **Run a Mac action.** Open **Mac Actions** from the menu to choose **Open Folder**, **Show All Windows**, or **Capture Screen**. Use the Mac app to choose the folder that **Open Folder** opens.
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

### Bring the cat to your desktop

Choose **Invite to Your Mac** on the iPhone. Click and hold to pet the cat, touch its tail, or drag and release it. Right-click for **Feed**, **Play with Pointer**, **Show All Moves** and other [activities](docs/cat-companion-art.md). Click to stop pointer play. To end the visit, choose **Go Home** or tap **Call Home** on the iPhone. The typing animation uses time since the last key press and reads no key content.

### Ask the MacLounge cat

Install Codex CLI on the Mac, run `codex login`, then open **Mac Agent…**. Ask a question or try “Move Safari to the left half of the screen.” To ask from your registered iPhone, turn on **Allow iPhone requests** and choose **… → Mac Agent** on the phone. Quitting MacLounge turns this off.

Each request sends your text and the cat’s current visit status to Codex. The cat lives on the iPhone and works on the Mac. Use **Invite to Your Mac** on the phone to start a visit.

Review the target window or the entire AppleScript before pressing **Run on Mac** or **Run & Share Result**. Scripts run with your Mac account’s permissions. Cancel anything you don’t understand. Window control needs **Accessibility** and macOS may ask for **Automation** access to individual apps. For phone requests, the reply or a short preview of the result goes back to the registered iPhone.

### If readings stop

Keep MacLounge open on both devices and your iPhone unlocked. Tap the question mark next to the iPhone menu for **Connection Help**. Reconnect with a USB data cable or join the same Wi-Fi network. If Wi-Fi fails, check Local Network access for MacLounge on iPhone and on macOS where available. Your registration survives a disconnect. **Updates Paused** shows when the last readings arrived and whether they came over USB or Wi-Fi. Keep **Connection Help** open to see when live readings return. Mac actions become available again when live readings resume.

## Permissions and data

- The Mac sends readings to the registered iPhone over USB or local Wi-Fi. Turn on **Show Disk Space on iPhone** to show **Disk Free / Total** for the Mac's home volume.
- With sharing on, **Review Files** requests the favorite folder name, the names, sizes and modification dates of up to eight files, and available destination drive details. Even small files can be included. The iPhone also receives the results of Finder and move requests. **Inspect Disk Space…** runs separately on the Mac and keeps its scan results there.
- If MacLounge can’t confirm the Finder selection, open **System Settings → Privacy & Security → Automation** on your Mac. Turn on **Finder** under **MacLounge**, then tap **Show in Finder** again on your iPhone.
- To have the cat point to the selected file, open **Settings → Cat Visits** on your Mac. Under **Point to Files in Finder**, check Accessibility access. Keep Finder in front while the cat points. Switching to another app ends the pointing visit. **Show in Finder** works even if you leave this off.
- To use **Capture Screen**, open **Screen Recording Settings…** in the Mac app and click **Open Screen Recording Settings**. Enable MacLounge in System Settings and reopen it if macOS asks. Captures stay on the Mac in **Pictures/MacLounge**.

<details>
<summary>Mac dashboard and screen recording guide</summary>

<img src="docs/images/mac-settings.png" alt="The MacLounge Mac window showing the USB connection, current CPU usage, memory pressure and screen recording settings button" width="360">
<img src="docs/images/mac-screen-recording.png" alt="MacLounge's Screen Recording guide with the button that opens macOS privacy settings" width="360">

</details>

## Project status

On a MacBook Pro and iPhone 13, one 60-minute USB run recorded 3,383 authenticated updates. We also verified Mac actions and tested unplugging to switch to Wi-Fi on the same network, then reconnecting the cable to return to USB. [USB test results](https://github.com/Two-Weeks-Team/maclounge/pull/2) · [Wi-Fi and USB recovery results](https://github.com/Two-Weeks-Team/maclounge/pull/3)

MacLounge is available to [build from source](#build-and-connect). The first GitHub Release, a notarized Mac download, TestFlight, and clean-device installation verification are pending in [M3](https://github.com/Two-Weeks-Team/maclounge/milestone/3).

See the [roadmap](docs/ROADMAP.md) and [GitHub milestones](https://github.com/Two-Weeks-Team/maclounge/milestones) for planned work and acceptance criteria.

Run `swift test` for package tests. The **MacLoungePhone** scheme also has simulator UI tests.

[Maintainer release procedure](docs/RELEASE.md)

MacLounge is an independent open-source project. Mac, macOS, and iPhone are trademarks of Apple Inc.
