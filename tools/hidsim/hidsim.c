// Run FPGA-Companion's OWN hidparser against this pad's REAL report descriptor,
// on the Mac, with no board and no firmware build.
//
// The question (#32): the firmware is not setting btn_extra 0x08 for Start, even
// though the map row says btn_start = 9 and the pad demonstrably reports Start in
// byte 6 bit 5. Either the parser puts index 9 somewhere else, or it doesn't.
// This answers that by running the real code, not by reading it.
//
// The descriptor and the report bytes below are transcribed from
// docs/captures/pad_usb_hid_2026-09-28.md (read off the device via ioreg/IOKit).
//
// Build: see run.sh -- it compiles hidparser.c straight out of the firmware tree,
// unmodified, with only debug.h/menu.h satisfied.
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdbool.h>

#include "hidparser.h"

// Mirrors hid.c's own macro, so the harness asks the question the firmware asks.
#define READ_BUTTON_IDX(idx_) \
  ((idx_) < 0 ? 0 : ((buffer[report->joystick_mouse.button[(idx_)].byte_offset] & \
                      report->joystick_mouse.button[(idx_)].bitmask) ? 1 : 0))

// 0x0810 / 0xE501 / 0x0106, "usb gamepad"
static uint8_t desc[] = {
  0x05,0x01, 0x09,0x04, 0xa1,0x01, 0x85,0x01, 0xa1,0x02,
  0x75,0x08, 0x95,0x02, 0x15,0x00, 0x26,0xff,0x00, 0x35,0x00, 0x46,0xff,0x00,
  0x95,0x02, 0x81,0x01,
  0x95,0x02, 0x09,0x30, 0x09,0x31, 0x81,0x02,
  0x65,0x00, 0x75,0x01, 0x95,0x04, 0x25,0x01, 0x45,0x01, 0x81,0x01,
  0x75,0x01, 0x95,0x0a, 0x25,0x01, 0x45,0x01, 0x05,0x09, 0x19,0x01, 0x29,0x0a, 0x81,0x02,
  0x75,0x01, 0x95,0x02, 0x81,0x01,
  0x06,0x00,0xff, 0x75,0x01, 0x95,0x08, 0x25,0x01, 0x45,0x01, 0x09,0x01, 0x81,0x02,
  0xc0, 0xc0
};

// Measured reports. Byte 0 is the report ID.
static uint8_t rest[]   = { 0x01,0x80,0x80,0x7f,0x7f,0x0f,0x00,0x00 };
static uint8_t select_[]= { 0x01,0x80,0x80,0x7f,0x7f,0x0f,0x10,0x00 };
static uint8_t start_[] = { 0x01,0x80,0x80,0x7f,0x7f,0x0f,0x20,0x00 };

static int probe(hid_report_t *report, uint8_t *buffer, int idx) {
    return READ_BUTTON_IDX(idx);
}

int main(void) {
    hid_report_t rep;
    memset(&rep, 0, sizeof(rep));

    printf("=== fix_report_descriptor(0x0810, 0xE501, 0x0106, ...) ===\n");
    uint8_t before[sizeof(desc)];
    memcpy(before, desc, sizeof(desc));
    fix_report_descriptor(0x0810, 0xE501, 0x0106, desc, sizeof(desc));
    if (memcmp(before, desc, sizeof(desc)) == 0)
        printf("descriptor UNCHANGED by the fixup\n");
    else {
        printf("descriptor PATCHED by the fixup:\n");
        for (unsigned i = 0; i < sizeof(desc); i++)
            if (before[i] != desc[i])
                printf("  byte %u: %02x -> %02x\n", i, before[i], desc[i]);
    }

    printf("\n=== parse_report_descriptor ===\n");
    uint16_t rbytes = 0;
    bool ok = parse_report_descriptor(desc, sizeof(desc), &rep, &rbytes);
    printf("returned %s, report bytes = %u\n", ok ? "TRUE" : "FALSE", rbytes);
    if (!ok) { printf("\nPARSE FAILED -- that alone would explain a dead button.\n"); return 1; }

    printf("type=%u report_id_present=%u report_id=%u report_size=%u\n",
           rep.type, rep.report_id_present, rep.report_id, rep.report_size);

    printf("\n=== axes ===\n");
    for (int a = 0; a < MAX_AXES; a++)
        if (rep.joystick_mouse.axis[a].size)
            printf("  axis[%d] offset=%u size=%u index=%d logical %u..%u\n", a,
                   rep.joystick_mouse.axis[a].offset, rep.joystick_mouse.axis[a].size,
                   rep.joystick_mouse.axis[a].index,
                   rep.joystick_mouse.axis[a].logical.min, rep.joystick_mouse.axis[a].logical.max);

    printf("\n=== button table the firmware built ===\n");
    for (int b = 0; b < 16; b++)
        if (rep.joystick_mouse.button[b].bitmask)
            printf("  button[%2d]  byte_offset=%u  bitmask=0x%02x\n", b,
                   rep.joystick_mouse.button[b].byte_offset,
                   rep.joystick_mouse.button[b].bitmask);

    printf("\n=== what the firmware would READ, per measured report ===\n");
    printf("(offsets are relative to the report with its ID byte stripped)\n");
    printf("map row: btn_back(Select)=8, btn_start(Start)=9\n\n");
    struct { const char *name; uint8_t *buf; } cases[] = {
        { "resting     ", rest }, { "SELECT held ", select_ }, { "START held  ", start_ },
    };
    for (unsigned c = 0; c < 3; c++) {
        hid_report_t *report = &rep;
        // The parser's offsets are relative to the report WITHOUT its ID byte:
        // report_id_present=1, and the two axes come out at bit offsets 16/24,
        // i.e. bytes 2/3 of the stripped report (which is where X/Y measurably
        // are). So the firmware indexes past the ID, and so must this harness.
        uint8_t *buffer = cases[c].buf + 1;
        int s8 = probe(report, buffer, 8), s9 = probe(report, buffer, 9);
        unsigned char btn_extra = 0;
        if (s8) btn_extra |= 0x04;   // hid.c: btn_back  -> bit 2
        if (s9) btn_extra |= 0x08;   // hid.c: btn_start -> bit 3
        printf("  %s idx8=%d idx9=%d  -> btn_extra=0x%02x  (console[2]=%d console[3]=%d)\n",
               cases[c].name, s8, s9, btn_extra, (btn_extra>>2)&1, (btn_extra>>3)&1);
    }

    printf("\nVERDICT: Start is correct only if 'START held' gives idx9=1 and btn_extra=0x08.\n");
    return 0;
}
