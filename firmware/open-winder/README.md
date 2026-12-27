# Open Winder Firmware

Target: Teensy 4.1, built with Arduino IDE + Teensyduino.

`open_winder_public.ino` is the current public firmware (public release r2, 2026-10-11, based on rev 2026-09-16b). See `../CHANGELOG.md`.

## Before your first run

- Set `TRAV_LEAD_UM_PER_REV` to your traverse lead screw in microns per revolution. The default is 5000 (5 mm/rev, the reference machine). Lead x 1000 / `TRAV_STEPS_PER_REV` must be a whole number of nanometres; the build stops with a message if it is not.
- Set `WINDER_STEPS_PER_REV` and `TRAV_STEPS_PER_REV` to match the DM542T DIP switches on each drive (the defaults assume 400 steps/rev: SW5 OFF, SW6 ON, SW7 ON, SW8 ON).
- The `defcal` window constants (`DEFAULT_PROFILE_*`, `DEFAULT_CAL_OFF*`) came from the reference machine. Run `cal`, set your bounds with `jogt`/`jogb`/`savet`/`saveb`, send `donecal`, then `save`. The window is stored in EEPROM and `defcal` uses it from then on, so there is nothing to paste into the sketch. (Copying the `stat` values into the constants still works if you prefer.)
- Calibrate tension once (`zero`, then `tare <grams>`), then `save`. After later power-ups send `rezero` with nothing on the sensor; the tare scale is kept.

## Running a wind

Commands are typed over USB serial at 115200 baud. Send `help` for the full list. A minimal job:

```
dir cw
rpm 500
turns 8000
space 1.0
defcal
start
```

For a bass pickup, load a recipe instead of typing the job (run `defcal` first, since it reloads rpm and space):

```
defcal
recipe pbass        (or pbass-rw, jbass-neck, jbass-bridge; send recipes for the list)
wire 43 hf          (optional: a different wire sets space to its outside diameter)
turns 9500          (optional: your own turn count)
saverecipe my-pbass
start
```

The built-in turn counts are rough starting points. Adjust them to your bobbin and target DC resistance.

Wiring for every pin used here is in `../../hardware/wiring/open_winder_wiring.csv`.

See `../../docs/bugs-and-fixes.md` for known issues and `../../docs/rebuild-architecture.md` for the planned ISR-based rewrite.

## Local features

If `local_features.h` is present in this folder it is compiled into the sketch; it is ignored by Git. It supplies the `feature...` functions listed beside the include in the sketch: a traverse pitch multiplier, extra serial commands, and storage with saved settings and recipes from EEPROM address 1600 up. Without it they do nothing.
