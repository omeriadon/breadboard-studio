# Troubleshooting

## Simulation messages
| Message | What to do |
| --- | --- |
| No ground symbol: using the negative terminal of … as 0 V | Add a **Ground** part |
| Floating node: no DC path to ground | Connect that side of the circuit to ground, directly or through a large resistor |
| … is wired straight across a supply with no current-limiting resistor | Add a series resistor |
| … is reverse polarised | Turn the electrolytic capacitor round |
| … is in contention with … on the same net | Stop two outputs driving one net |
| … is below dropout | Raise the regulator's input |
| … has floating inputs | Tie unused logic inputs to ground or supply |
| … is switched by a transistor with no flyback diode | Add a diode across the coil or motor, cathode to the supply |
| Readings are approximate | Look for shorted supplies or a loop with no resistance, add ground, and reset (⇧⌘K) |
| A fuse is blown | Fix the overload, reset the fuse in the inspector, then reset the simulation |

## Building
- **Toolchain errors:** you need Xcode 27.3 (Swift 6.4). Set `DEVELOPER_DIR`.
- **`bundle-app.sh` cannot find Xcode:** set `DEVELOPER_DIR`; the default path is the 27.3 release candidate.
- `CircuitCanvas` is built without optimisation in release, on purpose, to avoid a Swift 6.4 compiler crash.

## Quick Look shows generic icons
Previews come only from the built app, not `swift run`.
```sh
./scripts/bundle-app.sh
qlmanage -r && qlmanage -r cache && killall Finder
pluginkit -m -v | grep -i breadboard
```

## AI assistant
- **Not signed in:** run the provider's sign-in command in Terminal (see [AI](MCP-and-AI)).
- **Tool not found:** paste the output of `which claude` (or `codex`, `agy`) into the custom path in **Settings → AI**.
- **MCP cannot connect:** open the app, and check that port 47892 is free.

## Live Sync does not find the other device
Both need to be on the same local network, with local network access allowed and a circuit open. To join someone else's circuit, they must turn on **Allow Nearby Requests**. Your own devices need a build with the iCloud entitlement to recognise each other.

## Reporting a bug
Open a [GitHub issue](https://github.com/omeriadon/breadboard-studio/issues) with your macOS version, the steps, and a small `.breadboard` file that shows it. The repository is public, so check the file holds nothing private.
