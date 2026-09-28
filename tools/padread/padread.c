// Read raw HID input reports from the 0x0810/0xE501 "usb gamepad" and print
// them the way FPGA-Companion's hid.c would see them.
//
// Why raw reports: the companion parses the report bytes, so this shows exactly
// what it has to work with. X/Y are self-describing (0x00 vs 0xFF), so unlike a
// timed JTAG capture this needs no correlation between a clock and a human.
//
// clang -O2 -o padread padread.c -framework IOKit -framework CoreFoundation
#include <IOKit/hid/IOHIDManager.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <string.h>

#define VID 0x0810
#define PID 0xE501

// hid.c: AX_HIGH 0xC0, AX_LOW 0x40; dpad_axis_left=0 (X), dpad_axis_up=1 (Y)
#define AX_HIGH 0xC0
#define AX_LOW  0x40
#define DIR_RIGHT 0x01
#define DIR_LEFT  0x02
#define DIR_DOWN  0x04
#define DIR_UP    0x08

static uint8_t buf[64];
static uint8_t last[64];
static int have_last = 0;

static void report_cb(void *ctx, IOReturn res, void *sender, IOHIDReportType type,
                      uint32_t reportID, uint8_t *rpt, CFIndex len) {
    (void)ctx; (void)res; (void)sender; (void)type; (void)reportID;
    if (len <= 0) return;
    if (have_last && len == (CFIndex)sizeof(last) && !memcmp(rpt, last, len)) return;
    if (have_last && !memcmp(rpt, last, len < 64 ? len : 64)) return;
    memcpy(last, rpt, len < 64 ? len : 64);
    have_last = 1;

    printf("report[%ld]:", (long)len);
    for (CFIndex i = 0; i < len; i++) printf(" %02x", rpt[i]);

    // Descriptor (decoded from ioreg): ReportID, 2 constant bytes, X, Y, ...
    // The report ID is NOT stripped: rpt[0]=ID, rpt[1..2]=constant 0x80 0x80, rpt[3]=X, rpt[4]=Y.
    if (len >= 5) {
        uint8_t x = rpt[3], y = rpt[4];
        unsigned char dpad = 0;
        if (x > AX_HIGH) dpad |= DIR_RIGHT;
        if (x < AX_LOW)  dpad |= DIR_LEFT;
        if (y > AX_HIGH) dpad |= DIR_DOWN;
        if (y < AX_LOW)  dpad |= DIR_UP;
        printf("   X=%02x Y=%02x  -> firmware joy[3:0]=%d%d%d%d (%s%s%s%s)",
               x, y,
               (dpad>>3)&1, (dpad>>2)&1, (dpad>>1)&1, dpad&1,
               (dpad&DIR_UP)?"UP ":"", (dpad&DIR_DOWN)?"DOWN ":"",
               (dpad&DIR_LEFT)?"LEFT ":"", (dpad&DIR_RIGHT)?"RIGHT":"");
    }
    printf("\n");
    fflush(stdout);
}

int main(int argc, char **argv) {
    double secs = (argc > 1) ? atof(argv[1]) : 30.0;
    IOHIDManagerRef mgr = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    int vid = VID, pid = PID;
    CFNumberRef v = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &vid);
    CFNumberRef p = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pid);
    const void *keys[] = { CFSTR(kIOHIDVendorIDKey), CFSTR(kIOHIDProductIDKey) };
    const void *vals[] = { v, p };
    CFDictionaryRef match = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    IOHIDManagerSetDeviceMatching(mgr, match);

    if (IOHIDManagerOpen(mgr, kIOHIDOptionsTypeNone) != kIOReturnSuccess) {
        fprintf(stderr, "FAIL  could not open the HID manager (Input Monitoring permission?)\n");
        return 1;
    }
    CFSetRef devs = IOHIDManagerCopyDevices(mgr);
    CFIndex n = devs ? CFSetGetCount(devs) : 0;
    fprintf(stderr, "matched %ld device(s) for %04x:%04x\n", (long)n, VID, PID);
    if (n == 0) { fprintf(stderr, "FAIL  pad not found\n"); return 2; }

    IOHIDDeviceRef *list = malloc(sizeof(IOHIDDeviceRef) * n);
    CFSetGetValues(devs, (const void **)list);
    for (CFIndex i = 0; i < n; i++) {
        IOHIDDeviceOpen(list[i], kIOHIDOptionsTypeNone);
        IOHIDDeviceRegisterInputReportCallback(list[i], buf, sizeof(buf), report_cb, NULL);
        IOHIDDeviceScheduleWithRunLoop(list[i], CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    }
    fprintf(stderr, "reading for %.0fs -- press one direction at a time\n", secs);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, secs, false);
    fprintf(stderr, "done\n");
    return 0;
}
