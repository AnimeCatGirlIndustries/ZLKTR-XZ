# Browser controls

The running map is [control_map.zig](../../../../src/deck/links/control_map.zig).
Offsets below are in the normalized records returned by our link driver. Each
button is high while pressed; the decoder treats a first reply or a sequence gap
as a level, never as a new press.

| Control | Field | Evidence and limits |
|---|---|---|
| MENU | mixer byte 16, mask 0x08 | Three isolated presses and releases on 2026-11-25. Candidate; no separate repeat was performed |
| BROWSE button | mixer byte 16, mask 0x01 | Three isolated presses and releases on 2026-11-25. Candidate; distinct from the rotary selector |
| Rotary selector push | mixer byte 19, mask 0x01 | Three isolated presses in the marked 2026-11-23 capture, 1441–1444 s. Bit 7 also changes transiently; it is not used as the held key. Candidate, also agrees with the firmware review |
| Rotary selector rotation | mixer bytes 20–21, big-endian count | The same capture, 1449–1461 s: five clockwise detents increase the count by five, then five anticlockwise detents restore it. Earlier xzii mapping supplies the 16-bit field. Wrap is covered by synthetic tests |
| LOAD 1 / LOAD 2 | mixer byte 17, masks 0x10 / 0x20 | Existing validated rows in the map |
| Touch position and pressure | TSC2007 evdev `ABS_X`, `ABS_Y`, `ABS_PRESSURE`, `BTN_TOUCH`, `SYN_REPORT` | Already migrated in `links/touch.zig`; calibration and pressure limit in `config.touch`. The navigator uses the existing calibrated touch points |

Evidence in the vault, relative to the main checkout:

- `../xz-vault/sittings/20261125-ninep-browser/links-chart.log`: all five links
  opened and answered. MENU changes only bit 3 of byte 16, apart from the mixer's
  transient state bit in byte 0. The BROWSE interval changes bit 0 of byte 16.
  No missed records or failed checks were reported.
- `../xz-vault/sittings/20261123-first-trip-zlktr/links-chart-20261123-2120.log`:
  the mark at 1421.194 s identifies rotary push and the two rotation directions.
  This is the previous finding, reused rather than recaptured.
- Firmware review branch `review/firmware-inventory-20261124`, commit
  `f58c022`, `docs/components/deck/notes/controller-protocol-fields.md`,
  “Mixer receive fields”: source-derived confirmation of rotary push at 19.0.

The second mark in the newer capture says “BROWSE push ... detents”, but Colin
confirmed in this session that he pressed the labelled BROWSE button. There are
no rotation changes in that interval. The last MENU-repeat mark was written
without another action; it is not a repeat's evidence.

Touch's measured calibration is recorded in xzii's
`docs/components/bench/reference/touch-calibration-2026-11-14.json`; its event
mapping is specified in `docs/components/deck/spec/input.md`, “Touch”. Pressure
is decoded and retained in each held report. The controls currently use its
valid-contact filtering and the calibrated position, with actions on touch-down;
a separate harder-press action is not part of this navigator.
