# PortSwitch

PortSwitch is a native macOS utility for switching monitor inputs, changing display scaling, and managing the MacBook’s built-in display. It is a universal app for Apple silicon and Intel Macs running macOS 13 or later.

## Use PortSwitch

Double-click `PortSwitch.app` to open the controls. Click the version button for About PortSwitch. Close the window to keep the app running, or double-click it again to reopen it.

In the menu bar, expand **Displays** and choose a monitor for its brightness, contrast, and resolution controls. Open **Display Layout** to choose **Extend Displays** or **Mirror Displays**. Either choice turns on the built-in screen and turns off automatic screen blanking. **Inputs** gives quick access to the monitor assigned to the input shortcuts, and **Appearance** controls icon visibility.

- **Monitor Inputs** lists all reported inputs and marks the currently selected port. Use **Set Shortcut** to assign or remove a shortcut for the selected monitor input. **Previous Input** returns to the preceding input PortSwitch observed.
- **Displays** opens on the screen you are using. Pick a connected display and choose one of the visual scaling presets from **Larger Text** to **More Space**, or use **Other Resolutions** for the full mode list. **Keep** retains the preview. Cancel it or let the countdown expire to restore the previous mode. Mirrored displays share a mode.
- **Brightness** adjusts hardware brightness on a supported display. Tap a MacBook sun button for one step or hold it for continuous adjustment. The buttons follow the pointer when displays are extended, and can adjust a mirrored external display. PortSwitch temporarily maps the two buttons while an external display supports hardware brightness control. Brightness Settings can turn this off. On systems where the keyboard mapping is unavailable, Brightness Settings offers the macOS permission-based listener.
- **Contrast** adjusts supported external monitors through DDC/CI. The built-in screen uses software contrast where supported. Set it to **50%** to restore the original contrast.
- **Appearance** lets you independently show the menu bar and Dock icons. With both icons hidden, double-click the app to reopen its controls.
- **Open at Login** in the main window starts PortSwitch in the background after you sign in.
- **Shortcuts** in the app window edits the global bindings. The defaults are **⌃⌥⌘1** for the previous input, **⌃⌥⌘2** for Monitor Inputs, **⌃⌥⌘3** to switch between two observed inputs or open the picker when the destination is ambiguous, and **⌃⌥⌘0** to restore the MacBook screen and turn off automatic screen blanking.

Under the built-in display, **Turn Off Automatically** blanks the MacBook's backlight after PortSwitch confirms the selected monitor is showing this Mac. The built-in display stays online, which preserves the display layout and its Spaces. PortSwitch restores the backlight when the monitor is unplugged or switched away and before system sleep. After wake, it waits for the external connection to settle. **Turn On Built-in Screen** restores the backlight and turns off automatic blanking.

**Disconnect Built-in Display** explicitly removes the panel from the macOS display layout and may move Spaces. If an external monitor removes itself from macOS on an input change, macOS may still move windows.

## Compatibility and build

Monitor input commands use DDC/CI over the video connection. PortSwitch lists the inputs advertised by the monitor and marks the input it reads as selected. An advertised input's signal status may be unknown. If the monitor does not advertise an input list, PortSwitch can still show its current input when it can read it. Nonstandard input codes appear by number when PortSwitch cannot identify their connector type. Use the monitor's front-panel menu to return if DDC/CI stops responding after a switch. Display scaling uses the modes exposed by macOS, independently of DDC/CI.

The Apple silicon backend uses native code from [m1ddc](https://github.com/waydabber/m1ddc) under its MIT license. The Intel backend uses IOKit framebuffer I²C. Built-in display disconnection depends on the display connection API exposed by macOS.

Run `./build.sh` with Xcode or Command Line Tools selected to produce an ad hoc signed universal app. An optional output directory is accepted as the first argument. Run `xcrun swift Assets/GenerateIcons.swift` from the source directory to regenerate the app and menu bar icons.


## Builds and releases

GitHub Actions builds a universal app on pushes to `main`, pull requests to
`main`, and manual runs. Each run stores the ZIP and SHA-256 checksum under
**Artifacts** for 30 days. A new `CFBundleShortVersionString` on `main`
publishes a matching tag and release. A pushed matching version tag or a
manual run with **Publish the version in Info.plist** also publishes the
verified files. Published releases keep their original assets.

The build uses ad hoc signing. Its release archives do not include Apple
Developer ID signing or notarization.
