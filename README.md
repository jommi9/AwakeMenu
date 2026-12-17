# AwakeMenu

AwakeMenu is a native macOS menu bar app. Click the cup icon to see the current sessions and controls.

<img src="docs/menu.png" alt="The AwakeMenu menu, showing Caffeinate and Doorstopper controls" width="286">

- **Caffeinate** offers **Prevent Idle Sleep** and **Keep Display Awake** for 15 minutes, 30 minutes, 1 hour, 2 hours, or until stopped. Choose **Stop Caffeinate** or quit AwakeMenu to release the power assertion.
- **Doorstopper** offers **Keep Awake with Lid Closed** for 30 minutes, 1 hour, 2 hours, 4 hours, or until stopped. Starting or stopping a session requests administrator authorization. On battery power at 20% or below, the app blocks new sessions and the helper ends an active one at its next check.
- **Open at Login** controls whether macOS starts AwakeMenu when you sign in. If the menu asks for approval, select that item to open Login Items in System Settings.

Requires macOS 13 or later. Works on Apple silicon and Intel Macs.

## Install

1. Download `AwakeMenu.zip` from the [latest release](https://github.com/jommi9/AwakeMenu/releases/latest) and unzip it.
2. Drag `AwakeMenu.app` into your **Applications** folder.
3. The app is not notarized by Apple, so macOS blocks the first launch. To allow it, do one of the following:
   - Open it once, then go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to the AwakeMenu message.
   - Or run `xattr -dr com.apple.quarantine /Applications/AwakeMenu.app` in Terminal, then open it normally.

The cup icon appears in the menu bar. AwakeMenu has no Dock icon.

## Build from source

Run `./build.sh` with the Xcode Command Line Tools installed (`xcode-select --install`). The script writes a universal, ad-hoc-signed app to `build/AwakeMenu.app`. Copy the app to its permanent location before enabling **Open at Login**.

If the Command Line Tools compiler does not match its SDK, point the build at a swift.org toolchain instead: `SWIFTC=~/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swiftc SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ./build.sh`.

To run the Caffeinate tests:

```bash
xcrun swiftc -parse-as-library -o /tmp/coffeetests Coffee.swift tests/CoffeeTests.swift && /tmp/coffeetests
```

## Doorstopper helper

Starting Doorstopper installs the system LaunchDaemon at `/Library/LaunchDaemons/com.awakemenu.doorstopper.plist`. Its script and recovery state live in `/private/var/db/com.awakemenu.doorstopper`. The helper remains installed after the session ends and runs independently of AwakeMenu. While a session is active, it checks about every 15 seconds for the deadline (if the session has one), battery cutoff, or a reboot, and restores normal sleep when it detects any of them.

### Remove the helper

1. Choose **Stop Doorstopper** if a session is active, then quit AwakeMenu. If stopping failed and `/private/var/db/com.awakemenu.doorstopper/active` still exists, run `sudo /usr/bin/pmset -a disablesleep 0` to restore system sleep. In that case, confirm that `/usr/bin/pmset -g` shows `SleepDisabled 0` before proceeding.
2. Run `sudo /bin/launchctl bootout system/com.awakemenu.doorstopper` if that service is loaded. Use `sudo /bin/launchctl print system/com.awakemenu.doorstopper` to confirm that the service cannot be found before deleting its files.
3. Remove the helper files with `sudo /bin/rm -f /Library/LaunchDaemons/com.awakemenu.doorstopper.plist` and `sudo /bin/rm -r /private/var/db/com.awakemenu.doorstopper`.

## License

MIT. See [LICENSE](LICENSE).
