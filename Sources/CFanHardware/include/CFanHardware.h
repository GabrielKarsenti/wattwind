#ifndef CFANHARDWARE_H
#define CFANHARDWARE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// One open connection to the Mac's system management controller.
typedef uint32_t mb_smc_t;

/// Returns 0 when the controller can't be opened.
mb_smc_t mb_smc_open(void);
void mb_smc_close(mb_smc_t smc);
/// Reads a four-letter key as a number. False when it's missing or has a type we don't read.
bool mb_smc_read(mb_smc_t smc, const char *key, double *value);
/// Writes a number in the key's own type. Needs root.
bool mb_smc_write(mb_smc_t smc, const char *key, double value);

/// Takes over the sockets launchd opened for this job. Returns how many, or -1.
int mb_launchd_sockets(const char *name, int *out, int capacity);
#endif
