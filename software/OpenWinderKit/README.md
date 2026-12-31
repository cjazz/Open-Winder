# OpenWinderKit

A Swift package for talking to the Open Winder from a Mac: the serial link to the Teensy, line framing, a parser for what the firmware prints, and a simulated winder to develop against without hardware. It also contains a first SwiftUI app built on those layers.

It has no dependencies beyond Apple's frameworks. Requires macOS 13+ and Swift 6 (Xcode 16 or later).

**Status:** the serial layer is tested against a virtual serial port (a pseudo-terminal) and the parser against lines built from the firmware source. It has **not** been run against a real Teensy or a real wind yet. Check the first real transcripts against the parser and simulator before building on them.

## Layers

| Piece | What it does |
| --- | --- |
| `WinderTransport` | A byte link: `incoming` (an `AsyncStream<Data>`), `send`, `close`. Everything above works on any transport |
| `SerialTransport` | A real serial port (termios, raw 8N1, 115200). Opened exclusively, so the Arduino Serial Monitor cannot hold the port at the same time |
| `SerialPortDiscovery` | Lists `/dev/cu.usbmodem*` and `/dev/cu.usbserial*` devices |
| `SimulatedWinderTransport` | A fake winder that speaks the text protocol (`dir`, `rpm`, `turns`, `space`, `defcal`, `start`, `pause`, `resume`, `stop`, `stat`, `help`), with time advanced by `tick()` or `startTicking()`; see below |
| `LineFramer` | Splits bytes into lines (LF or CRLF), replaces bad UTF-8, caps line length |
| `WinderParser` | Classifies a line as `ok`, `error`, `status`, `tensionPlot`, `event` (`RECAL_DRIFT`, `FAULTSNAP`) or `info` |
| `WinderStatus` | The `STATUS …` line as typed fields (state, turns, rpm, traverse position, limits, tension) |
| `WinderConnection` | An actor that owns a transport: broadcasts lines (`lines(replay:)`), `send`, `request` (one `OK`/`ERR` reply) and `collect` (multi-line replies) |

## Using it

```swift
import OpenWinderKit

let port = SerialPortDiscovery.candidatePorts().first!
let winder = WinderConnection(transport: try SerialTransport(path: port))

// Commands with a single OK/ERR reply
try await winder.request("dir cw")
try await winder.request("rpm 500")

// Commands that print a report
let report = try await winder.collect("stat")

// Live status while winding
for await line in await winder.lines() {
    if case .status(let s) = line.message { print(s.turns, s.rpmNow, s.tension) }
}
```

For development without hardware, swap the transport:

```swift
let sim = SimulatedWinderTransport()
sim.startTicking()                       // one simulated second per real second
let winder = WinderConnection(transport: sim)
```

### Things to know

- **The firmware is not request/response.** STATUS and plot lines arrive by themselves, and `stat`, `help`, `saved` and `recipes` print many lines with no closing `OK`. `request` takes the first `OK`/`ERR` that arrives as the reply, so do not issue it while something else is commanding the winder. Overlapping requests throw `requestInProgress`.
- **Errors you can match on:** `WinderError.device(text)` for an `ERR` reply, `.timeout`, `.disconnected` (the cable was pulled), `.invalidCommand` (a newline in the command).
- **Disconnects:** `lines()` streams finish and `isConnected` turns false. A winder that loses its USB link keeps winding, so show a clear "disconnected" state in the UI. Never make stopping the machine depend on the link.
- **DTR:** the Teensy only talks while the host holds DTR. macOS asserts it when the port opens.
- **App Sandbox:** a sandboxed app needs the `com.apple.security.device.serial` entitlement to open the port.

## The simulator

`SimulatedWinderTransport(motion: .realistic)`, which the app uses, behaves roughly like the winder over time:

- The spindle ramps at 75 rpm per second, so pause and stop take effect once it has stopped.
- Calibration takes 40 seconds (an estimate), and Start first moves the carriage to the bottom.
- It recalibrates every 2,000 turns.
- The traverse sweeps a 10 mm window with the firmware's default soft zone and chaos.
- It has the built-in recipes and 8 slots for saved ones, which last until you disconnect.

The **Sim speed** control runs it at 1× or 10×. At 1×, 8,000 turns at 500 rpm takes a little over 16 minutes. Tension readings are made up, and there are no taps or faults. The timing has not been compared with a real machine.

`Motion.instant`, the default elsewhere (`owterm`, most tests), skips the ramps and waiting.

## The app

```bash
sh scripts/make-app.sh && open ".build/Open Winder.app"
```

Pick **Simulator** (or a serial port), then **Connect**, **Calibrate (defcal)** and **Start**. The screen shows state, turns, rpm, traverse position, limits, a tension chart and a log, with Pause, Resume, Clear fault and Stop (⌘.). `swift run OpenWinderApp` also works.

- Connecting sends only `recipes`, to fill the Recipe menu. Calibrate and Start move a real machine.
- Choosing a recipe loads it on the winder and copies its settings into the job fields. **Save as…** stores the fields on the winder, and **Delete** removes a saved recipe. Start reloads the chosen recipe for its chaos and taps, then applies the fields. The menu is hidden if the firmware has no recipes.
- Start sends `dir`, `rpm`, `turns` and `space` first, and sends `start` only if all are accepted and Stop was not pressed meanwhile. These override the rpm and space that `defcal` loaded.
- The app's Stop is not an emergency stop. Use the power switch.
- The state is unknown right after connecting to a real winder until it prints something that reveals it; Calibrate is available then, so check the machine is idle first.
- The bundle is unsigned and not sandboxed, for local use.

### Extending the app

Another package can add to the app without changing this one: conform to `WinderExtension` for extra tabs and commands sent before `start`, and to `SimulatorExtension` to teach the simulator about them. Then show `ContentView(extensions:)` from your own app target.

`OpenWinderUI` holds the view (`ContentView`), its `WinderViewModel` and the `Dashboard` state built from the winder's lines.

## `owterm`: a terminal and transcript recorder

```bash
swift run owterm ports                          # list USB serial devices
swift run owterm monitor                        # first device found; typed lines are sent
swift run owterm monitor /dev/cu.usbmodem1401 --log ~/winder-session.log
swift run owterm send /dev/cu.usbmodem1401 stat # one command, print the reply
swift run owterm monitor sim                    # try it against the simulator, no hardware
```

`--log` appends a timestamped transcript (`<` received, `>` sent). During bench bring-up, record the first power-up, `stat`, a calibration and a short wind. Those transcripts become the parser's test data and show where the simulator differs from the real firmware.

## Tests

```bash
swift test
```

50 tests: framing, parsing, the connection and view model against the simulator, and the serial layer against a pseudo-terminal. None of them need hardware.

## Next steps

- Record real transcripts and compare them with `SimulatedWinderTransport` and the parser tests.
- Parse the `stat`, `saved` and `recipes` reports into typed values (today they come back as plain lines).
- App: recipes and saved settings, a manual calibration walkthrough (`cal`, jog, `savet`, `saveb`), taps, and fuller fault display.
