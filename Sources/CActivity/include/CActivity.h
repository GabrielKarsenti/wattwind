// One pass a minute over the whole Mac: load, CPU, GPU, memory, heat, fans, power, battery, network, disk and every process.
#ifndef CACTIVITY_H
#define CACTIVITY_H
#include <stdint.h>
struct sqlite3;

typedef struct {            // running totals macOS keeps for one of the user's own processes
    int pid;
    uint64_t started;       // with the pid, tells two processes apart
    uint64_t user_time, system_time, idle_wakeups, interrupt_wakeups, disk_read, disk_written, billed_energy, serviced_energy;
} ActivityProcess;

typedef struct {
    int64_t time;
    double cpu_percent;
    int battery_percent, plugged_in;  // -1 when there is no battery
    double battery_mv, battery_ma;    // 0 when there is no battery; amps are negative while it drains
    const ActivityProcess *processes; // good until the next reading
    int process_count;
} ActivityReading;

/// Takes a reading. The first one only sets a starting point. With `look`, it also spends about 6 seconds on network use by app
/// and on the memory of system processes. Returns 0, or -1 when the list of processes couldn't be read.
int activity_read(int look, ActivityReading *out);
/// Adds the latest reading to the activity_samples table, and once a day removes rows older than 90 days.
int activity_save(struct sqlite3 *db);
/// Adds a file of readings from the stand-alone tracker. Returns how many were added, or -1.
long activity_import(struct sqlite3 *db, const char *path);
/// Writes the log pages for now and today into a folder.
void activity_write_pages(struct sqlite3 *db, const char *folder);
#endif
