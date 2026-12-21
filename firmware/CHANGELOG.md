# Firmware Changelog

## Coil shape -- 2026-12-21 (unreleased, on top of pickup recipes)
- `shape flat | hump <0-200> [peak] | ends <0-200> [peak]` varies the traverse pitch across the window so the coil builds thicker in the middle or at the ends. A pass takes the same number of turns as a flat one. Combines with the soft zone and chaos.
- `save` and `saverecipe` store the shape, in separate records so that settings and recipes saved earlier stay valid and load as `flat`. `stat`, `saved` and `recipes` show it.
- `flat` winds as before.
- Compiles clean for Teensy 4.1 (Teensy core 1.62.0, all warnings on). Stepping simulated off-board. Not yet confirmed on the machine.

## Pickup recipes -- 2026-11-29 (unreleased, on top of saved settings)
- `recipe <name>` loads a job preset (dir, rpm, turns, space, chaos, taps) and marks the four required settings entered. Built-ins: `pbass`, `pbass-rw`, `jbass-neck`, `jbass-bridge` (42 AWG single build, 400 rpm). Their turn counts are rough starting points, not factory specs.
- `saverecipe <name>` stores the current job in one of 8 EEPROM slots; `delrecipe <name>` removes one; `recipes` lists built-in and saved recipes.
- `wire <41-44> [pe|poly|sf|hf]` sets `space` to the wire's typical outside diameter and, with a valid window, prints turns per layer and the layer count.
- Recipe changes are refused while moving or with a wind paused. Each slot has its own magic number, CRC-32 and range checks.
- Compiles clean for Teensy 4.1 (Teensy core 1.62.0, all warnings on). Not yet confirmed on the machine.

## Saved settings -- 2026-11-29 (unreleased, on top of public r2)
- New `save` command (alias `saveprofile`) writes the winding window (insets, offsets, soft zone, chaos, ramp), the job settings (dir, rpm, turns, space, taps), `driftcomp` and the tension calibration (zero + tare scale) to the Teensy 4.1 EEPROM. They load automatically at power-up.
- `defcal` and `reset` use the saved window and settings when present instead of the code constants; their reply ends `(source=saved)` or `(source=code defaults)`.
- `saved` shows what is stored; `clearsaved` forgets it (back to the code constants).
- `rezero` takes a new unloaded tension zero but keeps the tare scale, so the reference mass does not have to be re-hung after a power cycle.
- The record has a version, size, CRC-32 and range checks; a bad record is ignored with a message. A saved window is skipped if the traverse step size (lead screw / DIP setting) has changed since it was saved.
- Saving and clearing are refused while anything moves (flash writes can stall step generation).
- Required settings are still required: power-up loads the values but a manual `cal` still wants `dir` / `rpm` / `turns` / `space` entered; `defcal` marks them entered as before.
- Compiles clean for Teensy 4.1 (arduino-cli 1.6.0, Teensy core 1.62.0, all warnings on). Not yet confirmed on the machine.

## Public release r2 -- 2026-10-11 (traverse lead screw 5 mm/rev)
- `TRAV_LEAD_UM_PER_REV` 4000 -> 5000. The reference machine's traverse lead screw is 5 mm/rev; the 4 mm value was an error, so every traverse distance typed in mm moved the carriage 1.25x what it said (`space 1.0` actually wound at 1.25 mm/turn).
- The traverse drive stays at 400 steps/rev, so no DIP switch change. One step is now 12.5 um. Step <-> distance math runs in nanometres (`TRAV_STEP_NM`), so a lead and steps/rev pair that is not a whole micron per step now builds. The whole-micron `static_assert` became a whole-nanometre one.
- Now true millimetres: `space`, `offtop`, `offbottom`, `softdist`, `mid`, `nudget` / `nudgeb`, and the calibration back-off (5.5 mm; it was 6.875 mm on the machine).
- The `defcal` window lands in the same physical place: insets stay 1621 / 214 steps, and `DEFAULT_CAL_OFFTOP_UM` becomes 4063 (the same 325 steps that 3250 meant before).
- Unchanged on the machine: everything counted in steps (hard limits, insets, saved bounds, `driftcomp`) and every speed set in rpm (calibration, jog, nudge). Their mm readouts in `stat` go up 1.25x.
- Most pitch the traverse can deliver: 400 x 12.5 um = 5.0 mm per spindle turn.
- To repeat a coil wound on the previous public build, multiply `space` and `softdist` by 1.25 (`space 1.25`, `softdist 0.625`).
- Compiles clean for Teensy 4.1 (arduino-cli, Teensy core 1.62.0, all warnings on). Not yet confirmed on the machine.

## Public release (from 2026-09-16b)
- Product-specific winding presets removed; jobs are set up with dir / rpm / turns / space and optional taps
- File renamed to `open_winder_public.ino`
- Wiring table added: `../hardware/wiring/open_winder_wiring.csv`

## 2026-09-16b
- Ported August-audit fixes: stop-over-pause priority, decel anticipation (taps/total land exactly on target), single pending tap, chained-fault guard, jog limit stop, zero/tare refused while moving, spin ramps, in-flight step counted, tension baseline decay fix, 500 ns HX711 pulses, watchdog optional (off by default)
- Not yet confirmed on the machine. Note: taps/total now land on the exact number rather than ~28 turns past it.

## 2026-09-16
- Idle-freeze micros()-wrap re-seed fix (dead-motor bug -- see ../docs/bugs-and-fixes.md)
- Winder set to 400 steps/rev (bench-verified, was assumed 1600)
- HX711 moved to pins 30/31 (was 22/23)
- Run-permit and snag-fault checks compiled out (not wired on this build)
- reset now preserves tare
- RECAL_DRIFT report added at every auto-recalibration
- driftcomp <steps> <turns> command added
- Confirmed working on the machine ("works well")
