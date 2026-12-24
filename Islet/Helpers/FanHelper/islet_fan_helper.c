// IsletFanHelper — a tiny privileged tool that writes fan-control keys to the Apple SMC.
//
// Writing SMC keys requires root (the kernel returns kIOReturnNotPrivileged otherwise), so this is
// installed setuid-root by the app after one admin prompt, and invoked with simple arguments:
//
//   IsletFanHelper set <fanIndex> <rpm>   force a fan to a constant RPM (clamped to its min/max)
//   IsletFanHelper auto <fanIndex>        return a fan to automatic control
//   IsletFanHelper autoall <count>        return all fans to automatic control
//
// It only ever touches F<i>Md (mode: 0 auto, 1 forced) and F<i>Tg (target RPM), validates the fan
// index, and clamps the RPM to the fan's own reported F<i>Mn..F<i>Mx so it can't be driven out of
// range. Nothing else is writable through it.

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mach/mach.h>
#include <IOKit/IOKitLib.h>

typedef struct { char major, minor, build, reserved[1]; unsigned short release; } SMCVers;
typedef struct { unsigned short version, length; unsigned int cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { unsigned int dataSize; unsigned int dataType; char dataAttributes; } SMCKeyInfo;
typedef struct {
    unsigned int key;
    SMCVers vers;
    SMCPLimit pLimit;
    SMCKeyInfo keyInfo;
    char result, status, data8;
    unsigned int data32;
    unsigned char bytes[32];
} SMCKeyData;

static io_connect_t conn;

static unsigned int fourcc(const char *s) {
    return ((unsigned int)s[0] << 24) | ((unsigned int)s[1] << 16) | ((unsigned int)s[2] << 8) | (unsigned int)s[3];
}

static kern_return_t smc_call(SMCKeyData *in, SMCKeyData *out) {
    size_t isz = sizeof(SMCKeyData), osz = sizeof(SMCKeyData);
    return IOConnectCallStructMethod(conn, 2 /* kSMCHandleYPCEvent */, in, isz, out, &osz);
}

// Reads a key's value; returns the byte count (and fills info+bytes), or -1.
static int smc_read(const char *key, SMCKeyInfo *info, unsigned char *bytes) {
    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key);
    in.data8 = 9; // read key info
    if (smc_call(&in, &out) != kIOReturnSuccess || out.keyInfo.dataSize == 0 || out.keyInfo.dataSize > 32) return -1;
    *info = out.keyInfo;

    SMCKeyData in2 = {0}, out2 = {0};
    in2.key = fourcc(key);
    in2.keyInfo.dataSize = out.keyInfo.dataSize;
    in2.data8 = 5; // read bytes
    if (smc_call(&in2, &out2) != kIOReturnSuccess) return -1;
    memcpy(bytes, out2.bytes, out.keyInfo.dataSize);
    return (int)out.keyInfo.dataSize;
}

// Writes `bytes` to a key, using the key's own size/type as reported by the SMC.
static int smc_write(const char *key, const unsigned char *bytes) {
    SMCKeyInfo info;
    unsigned char tmp[32];
    if (smc_read(key, &info, tmp) < 0) return -1;

    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key);
    in.data8 = 6; // write bytes
    in.keyInfo.dataSize = info.dataSize;
    in.keyInfo.dataType = info.dataType;
    memcpy(in.bytes, bytes, info.dataSize);
    return smc_call(&in, &out) == kIOReturnSuccess ? 0 : -1;
}

static int read_float(const char *key, float *out) {
    SMCKeyInfo info;
    unsigned char b[32];
    if (smc_read(key, &info, b) != 4) return -1;
    memcpy(out, b, 4);
    return 0;
}

static void set_mode(int idx, unsigned char mode) {
    char k[8];
    snprintf(k, sizeof(k), "F%dMd", idx);
    smc_write(k, &mode);
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: set <idx> <rpm> | auto <idx> | autoall <count>\n"); return 2; }

    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) { fprintf(stderr, "AppleSMC not found\n"); return 3; }
    kern_return_t r = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (r != kIOReturnSuccess) { fprintf(stderr, "IOServiceOpen failed: 0x%x\n", r); return 4; }

    int rc = 0;
    if (strcmp(argv[1], "set") == 0 && argc >= 4) {
        int idx = atoi(argv[2]);
        float rpm = atof(argv[3]);
        if (idx < 0 || idx > 7) { fprintf(stderr, "bad fan index\n"); rc = 5; goto done; }
        // NaN would slip past the min/max clamp below.
        if (!isfinite(rpm)) { fprintf(stderr, "bad rpm\n"); rc = 6; goto done; }

        char k[8];
        float mn = 0, mx = 100000;
        snprintf(k, sizeof(k), "F%dMn", idx); read_float(k, &mn);
        snprintf(k, sizeof(k), "F%dMx", idx); read_float(k, &mx);
        if (mx > 0 && mn >= 0 && mx >= mn) {
            if (rpm < mn) rpm = mn;
            if (rpm > mx) rpm = mx;
        }
        set_mode(idx, 1); // forced
        unsigned char b[4];
        memcpy(b, &rpm, 4);
        snprintf(k, sizeof(k), "F%dTg", idx);
        if (smc_write(k, b) != 0) { fprintf(stderr, "write target failed\n"); rc = 7; goto done; }
        printf("fan %d forced to %.0f rpm (range %.0f..%.0f)\n", idx, rpm, mn, mx);
    } else if (strcmp(argv[1], "auto") == 0 && argc >= 3) {
        int idx = atoi(argv[2]);
        if (idx < 0 || idx > 7) { fprintf(stderr, "bad fan index\n"); rc = 5; goto done; }
        set_mode(idx, 0);
        printf("fan %d -> auto\n", idx);
    } else if (strcmp(argv[1], "autoall") == 0) {
        int n = argc >= 3 ? atoi(argv[2]) : 2;
        if (n < 1 || n > 8) n = 2;
        for (int i = 0; i < n; i++) set_mode(i, 0);
        printf("all fans -> auto\n");
    } else {
        fprintf(stderr, "bad arguments\n");
        rc = 6;
    }

done:
    IOServiceClose(conn);
    return rc;
}
