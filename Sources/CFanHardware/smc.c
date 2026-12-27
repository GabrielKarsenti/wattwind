#include "CFanHardware.h"
#include <IOKit/IOKitLib.h>
#include <launch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

// The message AppleSMC expects: 80 bytes, the same in both directions.
typedef struct {
    uint32_t key;
    uint8_t version[8];
    uint8_t limits[16];
    uint32_t size, type;
    uint8_t attributes, padding[3];
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} message_t;
_Static_assert(sizeof(message_t) == 80, "AppleSMC expects 80 bytes");
_Static_assert(offsetof(message_t, result) == 40, "result sits at byte 40");
_Static_assert(offsetof(message_t, bytes) == 48, "data sits at byte 48");

enum { CALL = 2, READ = 5, WRITE = 6, DESCRIBE = 9 };

static uint32_t code(const char *s) {
    return (uint32_t)(uint8_t)s[0] << 24 | (uint32_t)(uint8_t)s[1] << 16 | (uint32_t)(uint8_t)s[2] << 8 | (uint8_t)s[3];
}

static bool ask(mb_smc_t smc, const message_t *in, message_t *out) {
    size_t length = sizeof *out;
    memset(out, 0, sizeof *out);
    return IOConnectCallStructMethod(smc, CALL, in, sizeof *in, out, &length) == kIOReturnSuccess && out->result == 0;
}

static bool describe(mb_smc_t smc, const char *key, uint32_t *type, uint32_t *size) {
    if (!smc || !key || strlen(key) != 4) return false;
    message_t in = { .key = code(key), .command = DESCRIBE }, out;
    if (!ask(smc, &in, &out) || out.size == 0 || out.size > sizeof out.bytes) return false;
    *type = out.type;
    *size = out.size;
    return true;
}

mb_smc_t mb_smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return 0;
    io_connect_t connection = 0;
    kern_return_t opened = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    return opened == kIOReturnSuccess ? connection : 0;
}

void mb_smc_close(mb_smc_t smc) { if (smc) IOServiceClose(smc); }

bool mb_smc_read(mb_smc_t smc, const char *key, double *value) {
    uint32_t type, size;
    if (!value || !describe(smc, key, &type, &size)) return false;
    message_t in = { .key = code(key), .size = size, .command = READ }, out;
    if (!ask(smc, &in, &out)) return false;
    const uint8_t *b = out.bytes;
    if (type == code("flt ") && size == 4) { float f; memcpy(&f, b, 4); *value = f; }
    else if (type == code("ui8 ") && size == 1) *value = b[0];
    else if (type == code("ui16") && size == 2) *value = b[0] << 8 | b[1];
    else if (type == code("fpe2") && size == 2) *value = (b[0] << 8 | b[1]) / 4.0;            // fans on Intel Macs
    else if (type == code("sp78") && size == 2) *value = (int16_t)(b[0] << 8 | b[1]) / 256.0; // temperatures on Intel Macs
    else return false;
    return isfinite(*value);
}

bool mb_smc_write(mb_smc_t smc, const char *key, double value) {
    uint32_t type, size;
    if (!isfinite(value) || value < 0 || !describe(smc, key, &type, &size)) return false;
    message_t in = { .key = code(key), .size = size, .command = WRITE }, out;
    if (type == code("flt ") && size == 4) { float f = (float)value; memcpy(in.bytes, &f, 4); }
    else if (type == code("ui8 ") && size == 1 && value <= 255) in.bytes[0] = (uint8_t)value;
    else if (type == code("fpe2") && size == 2 && value < 16384) {
        uint16_t raw = (uint16_t)(value * 4);
        in.bytes[0] = raw >> 8; in.bytes[1] = raw & 0xff;
    } else return false;
    return ask(smc, &in, &out);
}

int mb_launchd_sockets(const char *name, int *out, int capacity) {
    int *found = NULL;
    size_t count = 0;
    if (launch_activate_socket(name, &found, &count) != 0) return -1;
    int kept = 0;
    for (size_t i = 0; i < count && kept < capacity; i++) out[kept++] = found[i];
    free(found);
    return kept;
}
