# hidsim — run the companion's own HID parser on the Mac

Answers "what would the firmware make of this pad?" **without a board, without a
firmware build, and without the UART console** — which on this board is not available
anyway (`pico_enable_stdio_usb(0)`, `pico_enable_stdio_uart(1)`, so `usb_debugf` goes to
the Pico's UART pins).

```sh
./run.sh
```

It copies `hidparser.c` out of the firmware tree **byte-identical** (the copy's md5 is
checked against the source and the run aborts if they differ), compiles it for the host,
and feeds it a real report descriptor plus real report bytes captured from the device.
Two host-only accommodations, neither touching parser logic: `CONTROLLERDB_ATTR` is
emptied because its ELF section attribute is invalid on mach-o, and a stub `menu.h` sits
beside the copy because the real one pulls in `osd.h` -> `spi.h` -> `FreeRTOS.h`.

The firmware tree it reads is `$HOME/FPGA-Companion/src` — edit
`SRC` in `run.sh` for another checkout.

## What it prints

- whether `fix_report_descriptor` patches the descriptor for this VID/PID
- the parse result, report id/size, and the axis table
- **the `button[]` table the parser builds** — byte offset and bitmask per index
- for each captured report, what `READ_BUTTON_IDX` returns for the map row's
  `btn_back`/`btn_start`, and the resulting `btn_extra`

## For a different pad

Replace `desc[]` with that device's report descriptor (`ioreg -c IOHIDDevice -r -l`, the
`ReportDescriptor` property) and the report arrays with lines from `tools/padread`. Keep
the report ID byte in the arrays: the harness strips it, because the parser's offsets are
relative to the report **without** it.

## Result on the 0x0810/0xE501 pad, 2026-09-28 (#32)

Descriptor unchanged by the fixup; `button[8]` = byte 5 mask `0x10`, `button[9]` = byte 5
mask `0x20`; SELECT gives `btn_extra=0x04`, START gives `btn_extra=0x08`. So the firmware
**does** set bit 3 for Start — the parser, the map row and the packing are all correct,
and Run's fault lies elsewhere.
