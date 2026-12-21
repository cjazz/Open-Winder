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
| `SimulatedWinderTransport` | A fake winder that speaks the text protocol (`dir`, `rpm`, `turns`, `space`, `shape`, `defcal`, `start`, `pause`, `resume`, `stop`, `stat`, `help`), with time advanced by `tick()` or `startTicking()`; see below |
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
- The traverse sweeps a 10 mm window with the firmware's default soft zone and chaos, and the selected shape.

The **Sim speed** control runs it at 1× or 10×. At 1×, 8,000 turns at 500 rpm takes a little over 16 minutes. Tension readings are made up, and there are no taps or faults. The timing has not been compared with a real machine.

`Motion.instant`, the default elsewhere (`owterm`, most tests), skips the ramps and waiting.

## The app

```bash
sh scripts/make-app.sh && open ".build/Open Winder.app"
```

Pick **Simulator** (or a serial port), then **Connect**, **Calibrate (defcal)** and **Start**. The screen shows state, turns, rpm, traverse position, limits, a tension chart and a log, with Pause, Resume, Clear fault and Stop (⌘.). `swift run OpenWinderApp` also works.

- Connecting sends nothing. Calibrate and Start move a real machine.
- Start sends `dir`, `rpm`, `turns` and `space` first, and sends `start` only if all are accepted and Stop was not pressed meanwhile. These override the rpm and space that `defcal` loaded.
- The app's Stop is not an emergency stop. Use the power switch.
- The state is unknown right after connecting to a real winder until it prints something that reveals it; Calibrate is available then, so check the machine is idle first.
- The bundle is unsigned and not sandboxed, for local use.

### Coil shape

The **Coil shape** tab designs how the coil builds up across the bobbin: flat, hump or heavy ends, with an amount and a peak (or thinnest) position. It draws the predicted side view from the job's turns and space plus a winding width and wire diameter you enter (those two only feed the preview).

**Start** sends the selected shape to the winder with the other job settings, which needs firmware with the `shape` command. On older firmware a flat coil still starts; a shaped one is not started. The preview shows where turns land, not how the wire settles, and leaves out soft zones and chaos.

`CoilShape.pitchScale` and `shapePitchScale` in the firmware are the same function; change them together.

### Trackpad capture

The **Capture** tab records your own traverse movement. Drag side to side on the pad: while you hold, turns count at the job's RPM, and the guide follows your finger at up to 2.5 mm per turn (at the winding width set on the Coil shape tab). Lifting pauses; the next drag carries on. A minute at 500 RPM is 500 turns.

It shows the newest part of the trace, turns per pass, turnaround positions, how many reversals the pattern would cause over the job, and the predicted coil. The job is filled by playing the recording forwards then backwards, repeating, so it never jumps. **Save…** and **Open…** use a JSON file holding one position (0 = bottom, 1 = top) per turn:

```json
{"version": 1, "positions": [0.1, 0.22, 0.35]}
```

Nothing on this tab is sent to the winder. Playback needs firmware support and should wait until the machine has passed a fast-reversing drift test, as hand patterns reverse far more often than even layering.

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

69 tests: framing, parsing, the connection and view model against the simulator, and the serial layer against a pseudo-terminal, the coil shape math, and pattern recording and files. None of them need hardware.

## Next steps

- Record real transcripts and compare them with `SimulatedWinderTransport` and the parser tests.
- Parse the `stat`, `saved` and `recipes` reports into typed values (today they come back as plain lines).
- App: recipes and saved settings, a manual calibration walkthrough (`cal`, jog, `savet`, `saveb`), taps, and fuller fault display.
