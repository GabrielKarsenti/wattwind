// Read-only sensor readings. Nothing here needs admin access or changes a setting.
#include <stdint.h>
#include <sys/types.h>
#define NA (-1.0) // "this Mac didn't give a reading"
typedef struct {
    double gpu_mem_mb;                      // MB in use
    double watts, gpu_w;                    // whole Mac, and the GPU's part
    double cpu_c, cpu_hot, gpu_c, ssd_c, batt_c; // temperatures; cpu_hot is the hottest spot
    double fan_rpm, fan_max; int fans;      // fastest fan
    double fan[2]; int fans_set;            // the first two fans, and whether a program sets their speed instead of macOS
    int heat;                               // macOS's own level: 0 normal ... 4 sleeping
    double net_in, net_out, disk_r, disk_w; // MB per second over the interval
    double swap_in, swap_out;               // MB per second
    double pcore, ecore;                    // % busy, performance and efficiency cores
    double app_mb, wired_mb, cached_mb;     // memory split
    int batt_pct, batt_cycles, plugged, charging; // -1 when there's no battery
    double batt_mv, batt_ma;                // the battery's own volts and amps, in thousandths; amps are negative while it drains
    double uptime_h;
} Sensors;
typedef struct { int pid; double v; } PidVal;
void sensors_start(void);
void sensors_read(Sensors *s);                    // rates cover the time since the previous call
int  gpu_by_pid(PidVal **out);                    // GPU seconds used by each process since the previous call; free(*out)
