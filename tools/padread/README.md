# padread — read a USB controller's raw HID reports on the Mac

Answers "what does this pad actually send?" in about a minute, with **no FPGA board
and no synthesis run**. Built after two sessions of RTL guessing were settled in one
reading (#32, `docs/captures/pad_usb_hid_2026-09-28.md`).

```sh
clang -O2 -o padread padread.c -framework IOKit -framework CoreFoundation
./padread 45          # seconds to read; press one direction at a time
```

Edit `VID`/`PID` at the top for a different controller (`ioreg -c IOHIDDevice -r -l`
lists them; the values there are decimal).

It prints one line per report change, the raw bytes, X/Y, and the `joy[3:0]` nibble
FPGA-Companion's `hid.c` would emit for it — so the answer is directly comparable with
what the RTL receives.

**Why it beats a JTAG capture for this question:** axis values are self-describing
(X=0x00 is left whatever the clock says), so nothing has to be correlated between a
human pressing buttons and a sample index. That correlation is exactly what produced a
false "one-bit rotation" and two wrong RTL wirings.

**Byte offsets are per-descriptor.** This pad is `ReportID, 2 constant bytes, X, Y`.
Another controller will differ — decode its report descriptor from `ioreg` first
(worked example in the capture document above) rather than assuming these offsets.
