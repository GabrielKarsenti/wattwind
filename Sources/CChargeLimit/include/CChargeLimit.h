#ifndef C_CHARGE_LIMIT_H
#define C_CHARGE_LIMIT_H
#include <stdbool.h>

/// macOS's own charge limit, the one in System Settings under Battery.
/// Each call asks a system service and waits for it, so keep them off the main thread.

/// The limits this Mac offers, in order. Returns how many were written, 0 if it has none.
int WWChargeLimitChoices(int *limits, int capacity);
/// The limit now, 100 if there is none, or -1 if it can't be read.
int WWChargeLimitGet(void);
/// Sets the limit and reads it back. True only if macOS kept it.
bool WWChargeLimitSet(int percent);
#endif
