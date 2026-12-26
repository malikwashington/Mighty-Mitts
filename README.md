## Mighty Mitts LR

A fork of [codyd51/Mighty-Mitts](https://github.com/codyd51/Mighty-Mitts) that labels the two halves.
The original assumes the readings always arrive left half first. This version reads the description ZMK
attaches to the peripheral half's level ("Peripheral 0") and shows `L 91%  R 100%`.

It assumes the left half is the peripheral and the right half is the central, as on a Charybdis with the
trackball on the right. If yours is the other way round, swap `leftLevel` and `rightLevel` in `AppDelegate.m`.
`--` means there is no reading: the half is asleep, off or disconnected.

Percentages are green above 70, yellow from 41 to 70, orange from 21 to 40 and red at 20 or below. A notification
goes out when a half reaches 20%, and again at 10%; turn that off with "Notify When a Battery Is Low".

The menu shows whether each half is connected and, if not, when it was last seen. It can also send a
notification when a half has been gone for 30 seconds; turn that off with "Notify When a Half Disconnects".
A half that falls asleep looks the same as one that is switched off or out of range. The left half is only
visible through the right one, so when the right half goes, both show as not connected.

Build it with Apple's command line tools (`xcode-select --install`), then copy the app to Applications:

```sh
./build.sh
ditto "build/Mighty Mitts LR.app" "/Applications/Mighty Mitts LR.app"
```

macOS asks for Bluetooth and notification permission on first launch, and may ask again after a rebuild.

The rest of this README is from the original project.

## Mighty Mitts

macOS uses the BLE Battery Service, and specifically the Battery Level characteristic, to display the battery level of BLE accessories like wireless keyboards. 

<img alt="macOS BLE Battery Levels" src="./readme_images/macOS_ble_battery.png" width="400">

Some keyboards, however, come in two halves that house individual batteries. 

<img alt="Phillip's Aurora Sweep" src="./readme_images/asweep.png" width="800">

These keyboards, when running [zmk](https://zmk.dev), can be [configured](https://zmk.dev/docs/config/battery#peripheral-battery-monitoring) to expose _two_ Battery Level characteristics over the Battery Service to convey the battery states of each half. 

However, macOS's native Bluetooth management UI will only display the battery level of the primary half. 

Mighty Mitts is a small app that lives in the menu bar and shows the battery state of each keyboard half. 

<img alt="Mighty Mitts Menu Bar UI" src="./readme_images/mighty_mitts_ui_v2.png" width="800">


<img alt="Mighty Mitts Keyboard Selection UI" src="./readme_images/mighty_mitts_keyboard_selection_v2.png" width="800">

### Running

For the original app, download, unzip, and double-click the [prebuilt release](https://github.com/codyd51/Mighty-Mitts/releases/tag/v1.0). 

Alternatively, open the project in Xcode, build, and run. 

### License 

MIT license.
