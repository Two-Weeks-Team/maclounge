# MacLounge

MacLounge turns a spare iPhone into a USB dashboard and controller for your Mac. The iPhone shows the Mac’s memory pressure, recent memory use, CPU, and free disk space. Use the dial to open your favorite folder, show all Mac windows, or capture the Mac screen.

<img src="docs/images/iphone-dashboard.png" alt="The satin-silver MacLounge dashboard on iPhone 13 with live USB readings, memory pressure history, and the action dial" width="270">
<img src="docs/images/mac-settings.png" alt="MacLounge on macOS showing its USB connection, favorite folder, and screen capture settings" width="380">

The iPhone and Mac apps are shown with an active USB connection. Both devices use a Korean system locale and display MacLounge in English.

## Run the USB Dashboard

You need macOS 14 or later, iOS 17 or later, Xcode, and XcodeGen. From the repository checkout, generate and open the Xcode project.

```sh
xcodegen generate
open MacLounge.xcodeproj
```

1. Run the **MacLoungeMac** scheme on your Mac and leave its window open.
2. In the **MacLoungePhone** target, choose a development team in Xcode’s **Signing & Capabilities** settings. Connect the iPhone with a data-capable USB cable, trust the Mac, and enable Developer Mode. Select the iPhone in Xcode and run the **MacLoungePhone** scheme.
3. On the iPhone, tap **Show Registration Code**. On the Mac, select the USB device, enter the six-digit code, and click **Register**. Turn on **Show Disk Space on iPhone** if you want the iPhone to show the Mac’s free disk space.
4. Choose a favorite on the iPhone with the dial or the three favorite buttons, then press **Run**. To change where **Open Folder** goes, click **Choose Folder…** in the Mac app. Before taking a screenshot, choose **Screen Recording Settings…** in the Mac app and click **Open Screen Recording Settings**. Turn on MacLounge in System Settings and reopen it if macOS asks. Screenshots stay on the Mac in **Pictures/MacLounge**.

The memory waveform and pressure history show the latest 10 minutes by default. You can switch to 30 minutes or one hour. The iPhone keeps readings in memory while the app runs. Gaps show periods without readings, and **Updates Paused** marks the last known readings when the connection stops.

After USB registration, allow local network access and keep both devices on the same Wi-Fi network. With MacLounge open, the dashboard reconnects over Wi-Fi when you unplug the cable and returns to USB when you plug it back in. The dashboard shows the active connection. You can still use USB if local network access is off.

## Development

Run `swift test` for the protocol, Mac action dispatch, and memory history tests. Run the **MacLoungePhone** Xcode scheme on an iPhone simulator to test signing into the USB dashboard with a test peer, English labels under a Korean device locale, history, loss of updates, and foreground recovery.

- [Roadmap and milestone acceptance](docs/ROADMAP.md)
- [Development goal and completion criteria](docs/GOAL.md)
- [GitHub milestones](https://github.com/Two-Weeks-Team/maclounge/milestones)
- [MIT license](LICENSE)
