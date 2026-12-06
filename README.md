# MacLounge

MacLounge turns a spare iPhone into a USB dashboard and controller for your Mac. The iPhone shows CPU and memory usage history, current memory pressure, memory used and total memory, and free and total disk space. Use the dial to open your favorite folder, show all Mac windows, or capture the Mac screen.

<img src="docs/images/iphone-dashboard.png" alt="The MacLounge CPU card in an iPhone 13 simulator with CPU history, current memory usage, a combined disk summary, and the action dial" width="270">
<img src="docs/images/mac-settings.png" alt="MacLounge on macOS showing its USB connection, favorite folder, and screen capture settings" width="380">

The iPhone screenshot captures the CPU phase in an iPhone 13 simulator with sample readings and a simulated USB connection. The Mac screenshot shows the English app connected over USB on a Mac with a Korean system locale.

## Run the USB Dashboard

You need macOS 14 or later, iOS 17 or later, Xcode, and XcodeGen. From the repository checkout, generate and open the Xcode project.

```sh
xcodegen generate
open MacLounge.xcodeproj
```

1. Run the **MacLoungeMac** scheme on your Mac and leave its window open.
2. In the **MacLoungePhone** target, choose a development team in Xcode’s **Signing & Capabilities** settings. Connect the iPhone with a data-capable USB cable, trust the Mac, and enable Developer Mode. Select the iPhone in Xcode and run the **MacLoungePhone** scheme.
3. On the iPhone, tap **Show Registration Code**. On the Mac, select the USB device, enter the six-digit code, and click **Register**. Turn on **Show Disk Space on iPhone** to share both free space and total capacity for the Mac’s home volume.
4. Choose a favorite on the iPhone with the dial or the three favorite buttons, then press **Run**. To change where **Open Folder** goes, click **Choose Folder…** in the Mac app. Before taking a screenshot, choose **Screen Recording Settings…** in the Mac app and click **Open Screen Recording Settings**. Turn on MacLounge in System Settings and reopen it if macOS asks. Screenshots stay on the Mac in **Pictures/MacLounge**.

The dashboard alternates between CPU and memory cards every five seconds. Each card brings its current reading and history graph into view together. Current memory pressure stays visible with either card. The other metric keeps its current reading visible above the disk row. When disk sharing is on, **Disk Free / Total** shows free and total capacity together. Both graphs use a 0% to 100% scale and share the selected range of 10 minutes, 30 minutes, or one hour. Periods without readings appear as gaps. With Reduce Motion enabled, the cards switch without a fade. **Updates Paused** marks the last known readings when the connection stops.

After USB registration, allow local network access and keep both devices on the same Wi-Fi network. With MacLounge open, the dashboard reconnects over Wi-Fi when you unplug the cable and returns to USB when you plug it back in. The dashboard shows the active connection. You can still use USB if local network access is off.

## Development

Run `swift test` for protocol compatibility, Mac action dispatch, metrics history, and disk-space sharing. Run the **MacLoungePhone** scheme on an iPhone simulator to test USB registration with a test peer, chart rotation, English labels under a Korean system locale, interrupted updates, foreground recovery, and the controls at larger text sizes.

- [Roadmap and milestone acceptance](docs/ROADMAP.md)
- [Development goal and completion criteria](docs/GOAL.md)
- [GitHub milestones](https://github.com/Two-Weeks-Team/maclounge/milestones)
- [MIT license](LICENSE)
