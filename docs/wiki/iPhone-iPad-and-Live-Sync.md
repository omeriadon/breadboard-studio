# iPhone, iPad and Live Sync

## iPhone and iPad
Open `iOS/BreadboardStudioiOS.xcodeproj` in Xcode, choose your signing team and run. It needs iOS 17 or later and opens the same `.breadboard` files.

What you can do depends on the window size, not the device:

| Window | Mode |
| --- | --- |
| Regular width, at least 680 points wide and 480 tall | Full editor |
| Anything smaller, such as an iPhone | View, simulate and probe; switches and knobs still work |

The editor shows both sidebars from 1000 points wide. Files open from the Files app and are edited in place.

## Live Sync
Live Sync keeps a circuit that is open on several devices in step over the local network. It is on by default (Settings → General on the Mac).

- **Your own devices** signed in to the same iCloud account recognise each other. This needs a build with the iCloud key-value entitlement; without it each device keeps its own secret and they reject each other.
- **Other people** can ask to join a circuit when you turn on **Allow Nearby Requests**. You approve or decline each request. The name shown is whatever the other device says it is, so only accept requests you expect.
- Traffic is encrypted. The circuit identifier is not broadcast.
- Undo only reverts edits made on your own device.

Open the sync button in the toolbar to see connected devices, look for nearby circuits and join one. A joined circuit is saved as its own file and stays after the session ends.

Live Sync works on the local network only.
