// Everything the collector measures about the whole Mac, taken in one pass a minute, and the log pages made from it.
// Records app names and numbers only. Never reads command arguments, window titles or files.
// Run it at normal priority: at background priority macOS starves it exactly when the Mac is overloaded.
#include "CActivity.h"
#include "sensors.h"
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <poll.h>
#include <signal.h>
#include <sqlite3.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define TOP 8
#define KEEP_DAYS 90
#define NAME 48
#define MAXROWS 1600

extern char **environ;
static char folder[700]; // where the log pages go
static int ncpu = 1;
static mach_timebase_info_data_t tb;

// ---------- processes ----------
enum { MEM, CPU, GPU, DISK, POWER, NET, KINDS };          // MB, % of the Mac, % of the GPU, MB/s, watts, MB/s
typedef struct { int pid, ppid; double mem_mb; uint64_t cpu_ns, disk, nj; const char *path; } Proc;
typedef struct { int pid; uint64_t cpu_ns, disk, nj; } Prev;
typedef struct { char name[NAME]; double v[KINDS]; } App;

static Prev *prev; static int nprev; static uint64_t prev_at;
static ActivityProcess *seen; static int nseen; // the same process readings, for the per-app battery history
static uint64_t prev_busy, prev_total;

static int by_pid(const void *a, const void *b) { int x = *(const int *)a, y = *(const int *)b; return (x > y) - (x < y); }
static int sort_kind;
static int by_kind(const void *a, const void *b) { double x = ((const App *)a)->v[sort_kind], y = ((const App *)b)->v[sort_kind]; return (x < y) - (x > y); }

static char *run(char *const av[], size_t *len) { // output of a macOS tool, or NULL if it fails or takes over 30 seconds
    // The tool's input is a pipe that stays open and silent. With an empty input, nettop spins at full speed waiting for a key press.
    static int quiet[2] = {-1, -1}; if (quiet[0] < 0) { if (pipe(quiet)) return NULL; fcntl(quiet[0], F_SETFD, FD_CLOEXEC); fcntl(quiet[1], F_SETFD, FD_CLOEXEC); }
    int fd[2]; if (pipe(fd)) return NULL;
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, quiet[0], 0); posix_spawn_file_actions_adddup2(&fa, fd[1], 1);
    posix_spawn_file_actions_addclose(&fa, fd[0]); posix_spawn_file_actions_addclose(&fa, fd[1]);
    pid_t pid; int rc = posix_spawn(&pid, av[0], &fa, NULL, av, environ);
    posix_spawn_file_actions_destroy(&fa); close(fd[1]);
    if (rc) { close(fd[0]); return NULL; }
    size_t cap = 1 << 17, n = 0; char *buf = malloc(cap); uint64_t end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 30000000000ull;
    while (buf) {
        if (n + 1 >= cap) { cap *= 2; char *nb = realloc(buf, cap); if (!nb) { free(buf); buf = NULL; break; } buf = nb; }
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); struct pollfd p = {fd[0], POLLIN, 0};
        int k = now < end ? poll(&p, 1, (int)((end - now) / 1000000) + 1) : 0; if (k < 0 && errno == EINTR) continue;
        if (k <= 0) { fprintf(stderr, "%s took too long and was skipped\n", av[0]); free(buf); buf = NULL; break; }
        ssize_t r = read(fd[0], buf + n, cap - n - 1); if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
        n += (size_t)r;
    }
    if (!buf) kill(pid, SIGKILL);
    close(fd[0]); int st = 0; while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    if (buf) buf[n] = 0;
    *len = n; return buf;
}

// Two things need a helper tool, so they are read less often and remembered: network with every look, and system memory with
// every third, because top alone takes over 2 seconds of CPU and those programs' memory changes slowly:
// the full memory of system processes such as WindowServer (top), and network use by app over 5 seconds (nettop).
static PidVal *sysmem, *netuse; static int nsys, nnet;
static double lookup(const PidVal *a, int n, int pid) { const PidVal *p = n ? bsearch(&pid, a, (size_t)n, sizeof *a, by_pid) : NULL; return p ? p->v : -1; }
static void read_system_memory(void) {
    char *av[] = {"/usr/bin/top", "-l", "1", "-stats", "pid,mem", NULL}; size_t len = 0; char *txt = run(av, &len); if (!txt) return;
    char *p = strstr(txt, "\nPID"); int lines = 0; for (char *q = p; q && *q; q++) lines += *q == '\n';
    PidVal *N = p ? calloc((size_t)lines + 1, sizeof *N) : NULL; int n = 0; char *save = NULL;
    if (N) for (char *l = strtok_r(p, "\n", &save); l; l = strtok_r(NULL, "\n", &save)) {
        int pid, off = 0; if (sscanf(l, "%d%*[^0-9]%n", &pid, &off) != 1 || !off) continue;
        char *e; double v = strtod(l + off, &e); N[n].pid = pid; N[n++].v = *e == 'G' ? v * 1024 : *e == 'M' ? v : *e == 'K' ? v / 1024 : v / 1048576;
    }
    free(txt); if (!n) { free(N); return; }
    qsort(N, (size_t)n, sizeof *N, by_pid); free(sysmem); sysmem = N; nsys = n;
}
static void read_network(void) {
    free(netuse); netuse = NULL; nnet = 0;
    char *av[] = {"/usr/bin/nettop", "-P", "-d", "-x", "-t", "wifi", "-t", "wired", "-L", "2", "-s", "5", "-J", "bytes_in,bytes_out", NULL}; size_t len = 0; char *txt = run(av, &len); if (!txt) return;
    char *last = NULL; for (char *q = txt; (q = strstr(q, "bytes_in,bytes_out")); q++) last = q; // the second block holds only the last 5 seconds
    int lines = 0; for (char *q = last; q && *q; q++) lines += *q == '\n';
    netuse = last ? calloc((size_t)lines + 1, sizeof *netuse) : NULL; char *save = NULL; if (netuse) strtok_r(last, "\n", &save);
    if (netuse) for (char *l; (l = strtok_r(NULL, "\n", &save));) { // "name.pid,in,out,"
        char *c[3]; int k = 0; for (char *q = l + strlen(l); q > l && k < 3;) if (*--q == ',') c[k++] = q;
        if (k < 3) continue;
        *c[2] = 0; char *dot = strrchr(l, '.'); if (!dot) continue;
        double v = (atof(c[2] + 1) + atof(c[1] + 1)) / 5 / 1e6; if (v > 0) { netuse[nnet].pid = atoi(dot + 1); netuse[nnet++].v = v; }
    }
    if (nnet) qsort(netuse, (size_t)nnet, sizeof *netuse, by_pid);
    free(txt);
}

static uint64_t parse_time(const char *s) { // [[h:]m:]s.cc
    double t = 0; while (*s) { char *e; double v = strtod(s, &e); if (e == s) break; t = t * 60 + v; if (*e != ':') break; s = e + 1; }
    return (uint64_t)(t * 1e9);
}

static const char *leaf(const char *p) { const char *s = strrchr(p, '/'); return s && s[1] ? s + 1 : p; }
static int is_session(const char *p) { return !strcmp(leaf(p), "claude"); }

static void clean(char *out, const char *in, size_t len) {
    size_t n = 0;
    for (size_t i = 0; i < len && in[i] && n < NAME - 1; i++) {
        unsigned char c = (unsigned char)in[i];
        if (c < 32 || c == 127 || strchr("|[]<>*`#;=\\$~^%", c)) continue;
        out[n++] = (char)c;
    }
    while (n && ((unsigned char)out[n - 1] & 0xC0) == 0x80 && n == NAME - 1) n--; // don't cut a character in half
    if (n == NAME - 2 && (unsigned char)out[n - 1] >= 0xC0) n--;
    out[n] = 0; if (!n) strcpy(out, "Unknown");
}

static void app_name(char *out, const Proc *P, int n, const Proc *p, int *session_root) {
    int in_sim = 0, sess = 0, above = 0; const Proc *q = p;
    for (int d = 0; q && d < 64; d++) {
        if (is_session(q->path)) { if (q != p) above = 1; sess = 1; }
        if (!strcmp(leaf(q->path), "launchd_sim")) in_sim = 1;
        if (q->ppid <= 1 || q->ppid == q->pid) break;
        q = bsearch(&q->ppid, P, (size_t)n, sizeof *P, by_pid);
    }
    *session_root = is_session(p->path) && !above;
    if (sess) { strcpy(out, "Claude sessions"); return; }
    if (in_sim || strstr(p->path, "CoreSimulator")) { strcpy(out, "iPhone simulator"); return; }
    if (strstr(p->path, "/Python.app/")) { strcpy(out, "Python"); return; } // Apple's Python lives inside Xcode, but it isn't a build
    if (strstr(p->path, "/Xcode.app/Contents/Developer/")) { strcpy(out, "Xcode build tools"); return; }
    const char *a = strstr(p->path, ".app/");
    if (a) {
        const char *s = a; while (s > p->path && s[-1] != '/') s--;
        clean(out, s, (size_t)(a - s));
        if (!strcmp(out, "Claude")) strcpy(out, "Claude app");
        return;
    }
    clean(out, leaf(p->path), NAME * 2);
}

// ---------- one sample ----------
static int batt_health = -1; // macOS's own "Maximum Capacity"; the raw battery numbers give a slightly different answer
static void read_battery_health(void) {
    char *av[] = {"/usr/sbin/system_profiler", "SPPowerDataType", NULL}; size_t len = 0; char *txt = run(av, &len), *p = txt ? strstr(txt, "Maximum Capacity:") : NULL;
    if (p) batt_health = atoi(p + 17);
    free(txt);
}

typedef struct {
    time_t t; double load[3], cpu, swap, comp, disk; int freepct, sessions, sims, builds, procs;
    Sensors z; double gpu; App top[KINDS][TOP]; int ntop[KINDS];
} Sample;

enum { B_XCODE = 1, B_SWIFT = 2, B_TEST = 4, B_VIDEO = 8, B_COMPILE = 16 };
static int build_kind(const char *l) {
    if (!strcmp(l, "xcodebuild")) return B_XCODE;
    if (!strcmp(l, "swift-build")) return B_SWIFT;
    if (!strcmp(l, "swift-test") || !strcmp(l, "xctest")) return B_TEST;
    if (!strcmp(l, "ffmpeg")) return B_VIDEO;
    if (!strcmp(l, "swift-frontend") || !strcmp(l, "clang")) return B_COMPILE;
    return 0;
}
static const char *build_text(int b, char *o, size_t z) {
    o[0] = 0; const char *n[] = {"Xcode build", "Swift build", "tests", "video export", "compiling"};
    for (int i = 0; i < 5; i++) if (b & (1 << i)) { if (o[0]) strlcat(o, ", ", z); strlcat(o, n[i], z); }
    return o[0] ? o : "none";
}

static int take(Sample *s, int refresh) {
    memset(s, 0, sizeof *s); nseen = 0; static int looks; if (refresh) { read_network(); if (looks++ % 3 == 0) read_system_memory(); }
    s->t = time(NULL); if (getloadavg(s->load, 3) != 3) return -1;
    size_t z; struct xsw_usage sw; z = sizeof sw; if (!sysctlbyname("vm.swapusage", &sw, &z, NULL, 0)) s->swap = sw.xsu_used / 1048576.0;
    int lvl = 0; z = sizeof lvl; if (!sysctlbyname("kern.memorystatus_level", &lvl, &z, NULL, 0)) s->freepct = lvl;
    static mach_port_t host; if (!host) host = mach_host_self();
    vm_statistics64_data_t vm; mach_msg_type_number_t c = HOST_VM_INFO64_COUNT;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &c) == KERN_SUCCESS) s->comp = (double)vm.compressor_page_count * vm_kernel_page_size / 1048576.0;
    host_cpu_load_info_data_t cl; c = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&cl, &c) == KERN_SUCCESS) {
        uint64_t idle = cl.cpu_ticks[CPU_STATE_IDLE], busy = (uint64_t)cl.cpu_ticks[CPU_STATE_USER] + cl.cpu_ticks[CPU_STATE_SYSTEM] + cl.cpu_ticks[CPU_STATE_NICE];
        uint64_t total = idle + busy;
        if (prev_total && total > prev_total && busy >= prev_busy) s->cpu = 100.0 * (double)(busy - prev_busy) / (double)(total - prev_total);
        prev_busy = busy; prev_total = total;
    }
    struct statfs fs; if (!statfs("/System/Volumes/Data", &fs)) s->disk = (double)fs.f_bavail * fs.f_bsize / 1e9;
    sensors_read(&s->z); PidVal *gpu = NULL; int ng = gpu_by_pid(&gpu);

    char *av[] = {"/bin/ps", "-Axwwo", "pid=,ppid=,rss=,time=,comm=", NULL};
    size_t len = 0; char *txt = run(av, &len); if (!txt || !len) { free(txt); free(gpu); return -1; }
    int lines = 0; for (size_t i = 0; i < len; i++) lines += txt[i] == '\n';
    Proc *P = calloc((size_t)lines + 1, sizeof *P); App *A = calloc((size_t)lines + 1, sizeof *A); Prev *N = calloc((size_t)lines + 1, sizeof *N);
    ActivityProcess *S = realloc(seen, ((size_t)lines + 1) * sizeof *S); if (S) seen = S;
    if (!P || !A || !N || !S) { free(P); free(A); free(N); free(txt); free(gpu); return -1; }
    int n = 0; char *save = NULL;
    for (char *l = strtok_r(txt, "\n", &save); l && n < lines + 1; l = strtok_r(NULL, "\n", &save)) {
        long rss; char tm[40]; int off = 0; Proc *p = &P[n];
        if (sscanf(l, "%d %d %ld %39s %n", &p->pid, &p->ppid, &rss, tm, &off) < 4 || !off) continue;
        p->path = l + off; p->mem_mb = rss / 1024.0; p->cpu_ns = parse_time(tm);
        struct rusage_info_v6 r; double m;
        if (!proc_pid_rusage(p->pid, RUSAGE_INFO_V6, (rusage_info_t *)&r)) {
            p->mem_mb = r.ri_phys_footprint / 1048576.0; p->disk = r.ri_diskio_bytesread + r.ri_diskio_byteswritten; p->nj = r.ri_energy_nj;
            p->cpu_ns = (r.ri_user_time + r.ri_system_time) * tb.numer / tb.denom;
            seen[nseen++] = (ActivityProcess){.pid = p->pid, .started = r.ri_proc_start_abstime, .user_time = r.ri_user_time, .system_time = r.ri_system_time, .idle_wakeups = r.ri_pkg_idle_wkups,
                .interrupt_wakeups = r.ri_interrupt_wkups, .disk_read = r.ri_diskio_bytesread, .disk_written = r.ri_diskio_byteswritten, .billed_energy = r.ri_billed_energy, .serviced_energy = r.ri_serviced_energy};
        } else if ((m = lookup(sysmem, nsys, p->pid)) >= 0) p->mem_mb = m;
        n++;
    }
    s->procs = n; qsort(P, (size_t)n, sizeof *P, by_pid);
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); double span = prev_at ? (double)(now - prev_at) : 0;
    int na = 0, *app_of = calloc((size_t)n + 1, sizeof *app_of); if (!app_of) { free(P); free(A); free(N); free(txt); free(gpu); return -1; }
    for (int i = 0; i < n; i++) {
        Proc *p = &P[i]; char nm[NAME * 2]; int root = 0; app_name(nm, P, n, p, &root);
        s->sessions += root; s->builds |= build_kind(leaf(p->path));
        if (!strcmp(leaf(p->path), "launchd_sim")) s->sims++;
        N[i] = (Prev){p->pid, p->cpu_ns, p->disk, p->nj};
        int k = 0; while (k < na && strcmp(A[k].name, nm)) k++;
        if (k == na) { strlcpy(A[na].name, nm, NAME); na++; }
        app_of[i] = k; A[k].v[MEM] += p->mem_mb; double v = lookup(netuse, nnet, p->pid); if (refresh && v > 0) A[k].v[NET] += v;
        if (span <= 0) continue;
        Prev zero = {0}, *o = bsearch(&p->pid, prev, (size_t)nprev, sizeof *prev, by_pid); if (!o || o->cpu_ns > p->cpu_ns || o->disk > p->disk || o->nj > p->nj) o = &zero; // new process
        double cpu = 100.0 * (double)(p->cpu_ns - o->cpu_ns) / span / ncpu; if (cpu <= 100) A[k].v[CPU] += cpu;
        A[k].v[DISK] += (double)(p->disk - o->disk) / span * 1e3; A[k].v[POWER] += (double)(p->nj - o->nj) / span; // bytes/ns = 1000 MB/s, nJ/ns = watts
    }
    s->gpu = span > 0 ? 0 : NA; // every app's GPU time added up, which agrees with macOS's own utilization figure
    for (int i = 0; i < ng && span > 0; i++) { s->gpu += 100 * gpu[i].v * 1e9 / span; Proc *p = bsearch(&gpu[i].pid, P, (size_t)n, sizeof *P, by_pid); if (p) A[app_of[p - P]].v[GPU] += 100 * gpu[i].v * 1e9 / span; }
    if (s->gpu > 100) s->gpu = 100;
    static const double least[KINDS] = {1, .05, .05, .01, .005, .001};
    for (int k = 0; k < KINDS; k++) { sort_kind = k; qsort(A, (size_t)na, sizeof *A, by_kind); int m = 0; while (m < na && m < TOP && A[m].v[k] >= least[k]) m++; s->ntop[k] = m; memcpy(s->top[k], A, sizeof *A * (size_t)m); }
    free(prev); prev = N; nprev = n; prev_at = now;
    free(P); free(A); free(app_of); free(txt); free(gpu); return 0;
}

// ---------- one row a minute ----------
// A reading is first written as one line of text, in the same layout as the files of the stand-alone tracker this came from,
// so new readings and imported ones go into the table the same way. The line's columns: time, load x3, CPU %, memory free %,
// swap MB, compressed MB, disk free GB, Claude sessions, simulators, builds, apps by memory, apps by CPU, then the readings
// below in order, then apps by GPU, disk, power and network. -1 means no reading.
enum { X_GPU, X_GPUMEM, X_WATTS, X_GPUW, X_CPUC, X_CPUHOT, X_GPUC, X_SSDC, X_BATTC, X_FAN, X_HEAT, X_NETIN, X_NETOUT, X_READ, X_WRITE, X_SWAPIN, X_SWAPOUT, X_PCORE, X_ECORE, X_BATT, X_PLUG, X_APPMB, X_WIRED, X_CACHED, X_PROCS, XN };
static void extras(const Sample *s, double *x) {
    const Sensors *z = &s->z; const double v[XN] = {s->gpu, z->gpu_mem_mb, z->watts, z->gpu_w, z->cpu_c, z->cpu_hot, z->gpu_c, z->ssd_c, z->batt_c, z->fan_rpm, z->heat, z->net_in, z->net_out, z->disk_r, z->disk_w,
        z->swap_in, z->swap_out, z->pcore, z->ecore, z->batt_pct, z->plugged, z->app_mb, z->wired_mb, z->cached_mb, s->procs}; memcpy(x, v, sizeof v);
}
static void day_name(char *o, size_t z, time_t t) { struct tm m; localtime_r(&t, &m); strftime(o, z, "%Y-%m-%d", &m); }
static void clock_text(char *o, size_t z, time_t t) { struct tm m; localtime_r(&t, &m); strftime(o, z, "%-I:%M %p", &m); }

static void write_line(FILE *f, const Sample *s) {
    fprintf(f, "%ld\t%.2f\t%.2f\t%.2f\t%.1f\t%d\t%.0f\t%.0f\t%.1f\t%d\t%d\t%d", (long)s->t, s->load[0], s->load[1], s->load[2], s->cpu, s->freepct, s->swap, s->comp, s->disk, s->sessions, s->sims, s->builds);
    double x[XN]; extras(s, x);
    for (int k = 0; k < KINDS; k++) {
        if (k == GPU) for (int i = 0; i < XN; i++) fprintf(f, "\t%.5g", x[i]);
        fputc('\t', f); for (int i = 0; i < s->ntop[k]; i++) fprintf(f, k == MEM ? "%s%s=%.0f" : k <= GPU ? "%s%s=%.1f" : "%s%s=%.3f", i ? ";" : "", s->top[k][i].name, s->top[k][i].v[k]);
    }
}

#define COLS (14 + XN + 4)
#define NAMES "timestamp,load1,load5,load15,cpu,memory_free,swap_mb,compressed_mb,disk_free_gb,claude_sessions,simulators,builds,gpu,gpu_memory_mb,watts,gpu_watts,cpu_temp,cpu_hottest,gpu_temp,ssd_temp,battery_temp,fan_rpm,heat,net_in,net_out,disk_read,disk_write,swap_in,swap_out,fast_cores,efficiency_cores,battery_percent,plugged_in,app_memory_mb,wired_mb,cached_mb,processes,top_memory,top_cpu,top_gpu,top_disk,top_power,top_network"
static int complain(sqlite3 *db, const char *what) { fprintf(stderr, "activity: %s: %s\n", what, sqlite3_errmsg(db)); return -1; }
static sqlite3_stmt *prepare_insert(sqlite3 *db, const char *unless) {
    char q[1200]; int n = snprintf(q, sizeof q, "INSERT OR IGNORE INTO activity_samples(" NAMES ") SELECT ?1"); for (int i = 2; i <= COLS; i++) n += snprintf(q + n, sizeof q - (size_t)n, ",?%d", i);
    snprintf(q + n, sizeof q - (size_t)n, "%s", unless); sqlite3_stmt *st = NULL; if (sqlite3_prepare_v2(db, q, -1, &st, NULL)) complain(db, "cannot save"); return st;
}
static int insert_line(sqlite3 *db, sqlite3_stmt *st, char *line) { // 1 when it was added, 0 when not, -1 when it failed. Changes the line
    char *f[COLS]; int c = 0; for (char *q = line; c < COLS;) { f[c++] = q; char *t = strchr(q, '\t'); if (!t) break; *t = 0; q = t + 1; }
    if ((c != 14 && c != COLS) || atol(f[0]) <= 0) return 0; // 14 columns: from before the extra readings
    sqlite3_reset(st); sqlite3_clear_bindings(st);
    for (int i = 0; i < 12; i++) sqlite3_bind_text(st, i + 1, f[i], -1, SQLITE_STATIC); // the column types turn these into numbers
    for (int i = 0; i < XN && c == COLS; i++) if (atof(f[14 + i]) >= 0) sqlite3_bind_text(st, 13 + i, f[14 + i], -1, SQLITE_STATIC);
    for (int k = 0; k < KINDS; k++) if (k <= CPU || c == COLS) sqlite3_bind_text(st, 13 + XN + k, k <= CPU ? f[12 + k] : f[14 + XN + k - GPU], -1, SQLITE_STATIC);
    return sqlite3_step(st) == SQLITE_DONE ? sqlite3_changes(db) : complain(db, "cannot save");
}

typedef struct { time_t t; double l1, l5, cpu, swap, x[XN]; int freepct, sessions, sims, builds; char *list[KINDS]; } Row;
static int load_day(sqlite3 *db, const char *day, Row *R, char **keep) { // *keep holds the app lists
    *keep = NULL; struct tm m = {.tm_isdst = -1}; if (!strptime(day, "%Y-%m-%d", &m)) return 0;
    time_t from = mktime(&m); m.tm_mday++; m.tm_isdst = -1; time_t to = mktime(&m);
    sqlite3_stmt *st = NULL; if (sqlite3_prepare_v2(db, "SELECT " NAMES " FROM activity_samples WHERE timestamp >= ? AND timestamp < ? ORDER BY timestamp", -1, &st, NULL)) return complain(db, "cannot read"), 0;
    sqlite3_bind_int64(st, 1, from); sqlite3_bind_int64(st, 2, to); size_t n = 0, cap = 0; char *b = NULL; int k = 0;
    while (k < MAXROWS && sqlite3_step(st) == SQLITE_ROW) {
        size_t need = 0; for (int i = 0; i < KINDS; i++) need += (size_t)sqlite3_column_bytes(st, 12 + XN + i) + 1;
        if (n + need > cap) { size_t to_cap = cap * 2 + need + 65536; char *nb = realloc(b, to_cap); if (!nb) break; b = nb; cap = to_cap; }
        Row *x = &R[k++]; x->t = sqlite3_column_int64(st, 0); x->l1 = sqlite3_column_double(st, 1); x->l5 = sqlite3_column_double(st, 2); x->cpu = sqlite3_column_double(st, 4); x->freepct = sqlite3_column_int(st, 5);
        x->swap = sqlite3_column_double(st, 6); x->sessions = sqlite3_column_int(st, 9); x->sims = sqlite3_column_int(st, 10); x->builds = sqlite3_column_int(st, 11);
        for (int i = 0; i < XN; i++) x->x[i] = sqlite3_column_type(st, 12 + i) == SQLITE_NULL ? NA : sqlite3_column_double(st, 12 + i);
        for (int i = 0; i < KINDS; i++) { const char *t = (const char *)sqlite3_column_text(st, 12 + XN + i); int l = t ? sqlite3_column_bytes(st, 12 + XN + i) : 0; if (l) memcpy(b + n, t, (size_t)l); b[n + (size_t)l] = 0; x->list[i] = (char *)n; n += (size_t)l + 1; } // a place for now, because the buffer can still move
    }
    sqlite3_finalize(st); for (int i = 0; i < k; i++) for (int j = 0; j < KINDS; j++) R[i].list[j] = b + (size_t)R[i].list[j];
    *keep = b; return k;
}

// 2 = Overloaded, 1 = Busy, 0 = Fine. Load must be high both right now and over 5 minutes, so a short spike or an old one doesn't count.
static int level(double l1, double l5, int freepct) { if (l1 < l5) l5 = l1; return l5 >= 5.0 * ncpu || freepct <= 15 ? 2 : l5 >= 2.0 * ncpu || freepct <= 30 ? 1 : 0; }
static const char *word(int v) { return v == 2 ? "Overloaded" : v ? "Busy" : "Fine"; }
static const char *heat_word(double h) { return h < 0 ? "–" : h < 1 ? "Normal" : h < 2 ? "Warm" : h < 3 ? "Hot, slowed down" : "Very hot"; }

// adds up "App=number;App=number" lists over many rows and finds the biggest
typedef struct { struct { char name[NAME]; double v; } a[96]; int n, rows; } Tally;
static void tally(Tally *T, const char *s) {
    if (*s) T->rows++;
    while (*s) {
        const char *e = strchr(s, '='); if (!e) break; char nm[NAME]; size_t l = (size_t)(e - s); if (l >= NAME) l = NAME - 1; memcpy(nm, s, l); nm[l] = 0;
        int k = 0; while (k < T->n && strcmp(T->a[k].name, nm)) k++;
        if (k == T->n) { if (T->n < 96) { T->a[k].v = 0; strcpy(T->a[k].name, nm); T->n++; } else k = -1; }
        if (k >= 0) T->a[k].v += atof(e + 1);
        s = strchr(e, ';'); if (!s) break; s++;
    }
}

typedef struct { int n, worst, over_n, over_min; double load, peak, cpu, swap; time_t peak_at; int freepct, sessions, sims, builds; double avg[XN], max[XN]; struct { char name[NAME]; double v; } big[KINDS]; } Sum;
static void sum_rows(const Row *R, int from, int to, Sum *o) {
    memset(o, 0, sizeof *o); o->freepct = 100; int busy = 0, have[XN] = {0}; static Tally T[KINDS]; for (int k = 0; k < KINDS; k++) T[k].n = T[k].rows = 0;
    for (int i = 0; i < XN; i++) o->max[i] = NA;
    for (int i = from; i < to; i++) {
        const Row *x = &R[i]; o->n++; o->load += x->l1; o->cpu += x->cpu; int v = level(x->l1, x->l5, x->freepct); busy += v >= 1; if (v == 2) { long gap = i ? (long)(x->t - R[i - 1].t + 30) / 60 : 1; o->over_n++; o->over_min += gap < 1 || gap > 30 ? 1 : (int)gap; } // a late sample stands for the minutes it was late
        if (x->l1 >= o->peak) { o->peak = x->l1; o->peak_at = x->t; }
        if (x->swap > o->swap) o->swap = x->swap;
        if (x->freepct < o->freepct) o->freepct = x->freepct;
        if (x->sessions > o->sessions) o->sessions = x->sessions;
        if (x->sims > o->sims) o->sims = x->sims;
        o->builds |= x->builds; for (int k = 0; k < KINDS; k++) tally(&T[k], x->list[k]);
        for (int j = 0; j < XN; j++) if (x->x[j] >= 0) { o->avg[j] += x->x[j]; have[j]++; if (x->x[j] > o->max[j]) o->max[j] = x->x[j]; }
    }
    for (int j = 0; j < XN; j++) o->avg[j] = have[j] ? o->avg[j] / have[j] : NA;
    if (!o->n) return;
    o->load /= o->n; o->cpu /= o->n; int need = o->n < 10 ? (o->n + 1) / 2 : 5;
    o->worst = o->over_n >= need ? 2 : busy >= need ? 1 : 0;
    for (int k = 0; k < KINDS; k++) { strcpy(o->big[k].name, "none"); double best = 0; for (int i = 0; i < T[k].n; i++) if (T[k].a[i].v > best) { best = T[k].a[i].v; strcpy(o->big[k].name, T[k].a[i].name); } o->big[k].v = T[k].rows ? best / T[k].rows : 0; }
}

// ---------- notes ----------
typedef struct { char *s; size_t n, cap; } Buf;
__attribute__((format(printf, 2, 3))) static void put(Buf *b, const char *fmt, ...) {
    for (;;) {
        va_list ap; va_start(ap, fmt); size_t room = b->cap - b->n; int w = vsnprintf(b->s ? b->s + b->n : NULL, b->s ? room : 0, fmt, ap); va_end(ap);
        if (w < 0) return;
        if (b->s && (size_t)w < room) { b->n += (size_t)w; return; }
        size_t cap = b->cap * 2 + (size_t)w + 4096; char *s = realloc(b->s, cap); if (!s) return; b->s = s; b->cap = cap;
    }
}
// "12 W", or a dash when there was no reading. Uses a few rotating buffers so several fit in one line.
__attribute__((format(printf, 2, 0))) static const char *val(double v, const char *fmt) { static char o[24][32]; static int i; if (v < 0) return "–"; i = (i + 1) % 24; snprintf(o[i], sizeof o[i], fmt, v); return o[i]; }
static const char *mbs(double v) { return val(v, v < 0 ? "%.0f" : v < .1 ? "%.2f" : v < 10 ? "%.1f" : "%.0f"); }
static void write_note(const char *name, const Buf *b) { // whole file at once, so a note is never half written
    char tmp[900], path[900]; snprintf(path, sizeof path, "%s/%s.md", folder, name); snprintf(tmp, sizeof tmp, "%s/.%s.tmp", folder, name);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0644); size_t n = 0; ssize_t w = 0;
    if (fd >= 0) { while (n < b->n && (w = write(fd, b->s + n, b->n - n)) > 0) n += (size_t)w; if (close(fd)) w = -1; }
    if (fd < 0 || w < 0 || n < b->n || rename(tmp, path)) { fprintf(stderr, "cannot write %s: %s\n", path, strerror(errno)); unlink(tmp); }
}

static void half_hours(Buf *b, const Row *R, int n, int last) { // last > 0: only that many newest rows, newest first
    int start[64], k = 0; long cur = -1;
    for (int i = 0; i < n; i++) { struct tm m; localtime_r(&R[i].t, &m); long s = (m.tm_hour * 60 + m.tm_min) / 30 + 100L * m.tm_isdst; if (s != cur && k < 63) { start[k++] = i; cur = s; } }
    start[k] = n;
    for (int part = 0; part < 2; part++) {
        put(b, part ? "| Time | GPU (peak) | Heat | Hottest CPU | Fans | Power (peak) | Battery | Network down, up | Disk read, write | Most GPU | Most disk | Most power |\n| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |\n"
                    : "| Time | State | Load (peak) | CPU | Memory free | Swap | Most memory | Most CPU | Running |\n| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n");
        for (int j = 0; j < k && (!last || j < last); j++) {
            int i = last ? k - 1 - j : j; Sum s; sum_rows(R, start[i], start[i + 1], &s); char c[16], bt[80], run[160];
            struct tm m; localtime_r(&R[start[i]].t, &m); m.tm_min = m.tm_min / 30 * 30; m.tm_sec = 0; clock_text(c, sizeof c, mktime(&m));
            if (part && s.max[X_PROCS] < 0) { put(b, "| %s | – | – | – | – | – | – | – | – | – | – | – |\n", c); continue; }
            if (part) {
                put(b, "| %s | %s (%s) | %s | %s | %s | %s (%s) | %s | %s, %s MB/s | %s, %s MB/s |", c, val(s.avg[X_GPU], "%.0f%%"), val(s.max[X_GPU], "%.0f%%"), heat_word(s.max[X_HEAT]), val(s.max[X_CPUHOT], "%.0f°"), val(s.avg[X_FAN], "%.0f rpm"),
                    val(s.avg[X_WATTS], "%.0f W"), val(s.max[X_WATTS], "%.0f W"), val(s.avg[X_BATT], "%.0f%%"), mbs(s.avg[X_NETIN]), mbs(s.avg[X_NETOUT]), mbs(s.avg[X_READ]), mbs(s.avg[X_WRITE]));
                put(b, " %s, %.0f%% | %s, %s MB/s | %s, %.1f W |\n", s.big[GPU].name, s.big[GPU].v, s.big[DISK].name, mbs(s.big[DISK].v), s.big[POWER].name, s.big[POWER].v);
                continue;
            }
            snprintf(run, sizeof run, "%d Claude", s.sessions); if (s.sims) { char q[40]; snprintf(q, sizeof q, ", %d simulator%s", s.sims, s.sims == 1 ? "" : "s"); strlcat(run, q, sizeof run); }
            if (s.builds) { strlcat(run, ", ", sizeof run); strlcat(run, build_text(s.builds, bt, sizeof bt), sizeof run); }
            put(b, "| %s | %s | %.0f (%.0f) | %.0f%% | %d%% | %.1f GB | %s, %.1f GB | %s, %.0f%% | %s |\n", c, word(s.worst), s.load, s.peak, s.cpu, s.freepct, s.swap / 1024, s.big[MEM].name, s.big[MEM].v / 1024, s.big[CPU].name, s.big[CPU].v, run);
        }
        put(b, "\n");
    }
}

static void overloads(Buf *b, const Row *R, int n) { // spells of overload; gaps under 10 minutes count as one
    int any = 0;
    for (int i = 0; i < n; i++) {
        if (level(R[i].l1, R[i].l5, R[i].freepct) != 2) continue;
        int e = i; for (int j = i + 1; j < n && R[j].t - R[e].t < (j == e + 1 ? 1800 : 600); j++) if (level(R[j].l1, R[j].l5, R[j].freepct) == 2) e = j;
        Sum s; sum_rows(R, i, e + 1, &s); char a[16], z[16], bt[80]; clock_text(a, sizeof a, R[i].t); clock_text(z, sizeof z, R[e].t);
        put(b, "- **%s to %s:** load reached %.0f, memory free fell to %d%%. Most CPU: %s (%.0f%%). Most memory: %s (%.1f GB). Builds: %s.", a, z, s.peak, s.freepct, s.big[CPU].name, s.big[CPU].v, s.big[MEM].name, s.big[MEM].v / 1024, build_text(s.builds, bt, sizeof bt));
        if (s.max[X_CPUHOT] >= 0) put(b, " GPU averaged %s, CPU reached %s, disk read %s MB/s.", val(s.avg[X_GPU], "%.0f%%"), val(s.max[X_CPUHOT], "%.0f°"), mbs(s.avg[X_READ]));
        put(b, "\n"); any = 1; i = e;
    }
    if (!any) put(b, "None.\n");
    put(b, "\n");
}

static void write_day(const char *day, const Row *R, int n) {
    Buf b = {0}; char nm[64]; snprintf(nm, sizeof nm, "Mac Activity - %s", day);
    put(&b, "---\ntype: log\ntags: [system]\n---\n# %s\n\n[[Mac Activity]] shows what is happening now and explains the words.\n\n## Overloaded\n\n", nm);
    overloads(&b, R, n); put(&b, "## Every half hour\n\n"); half_hours(&b, R, n, 0); write_note(nm, &b); free(b.s);
}

static int day_row(char *o, size_t z, const char *day, const Row *R, int n) {
    if (!n) return 0;
    Sum s; sum_rows(R, 0, n, &s); char c[16]; clock_text(c, sizeof c, s.peak_at);
    snprintf(o, z, "| [[Mac Activity - %s\\|%s]] | %.0f | %.0f at %s | %d min | %d%% | %.1f GB | %s | %s | %s | %s, %.1f GB |\n", day, day, s.load, s.peak, c, s.over_min, s.freepct, s.swap / 1024,
        val(s.avg[X_GPU], "%.0f%%"), val(s.max[X_CPUHOT], "%.0f°"), val(s.avg[X_WATTS], "%.0f W"), s.big[MEM].name, s.big[MEM].v / 1024);
    return 1;
}

static void top_table(Buf *b, const Sample *s, const int *kind, const char *head, const char *const *fmt, int rows) {
    put(b, "%s\n| --- | --- | --- | --- | --- | --- |\n", head); int most = 0; for (int c = 0; c < 3; c++) if (s->ntop[kind[c]] > most) most = s->ntop[kind[c]];
    for (int i = 0; i < rows && i < most; i++) {
        put(b, "|"); for (int c = 0; c < 3; c++) { int k = kind[c]; if (i < s->ntop[k]) { double v = s->top[k][i].v[k]; put(b, " %s | %s |", s->top[k][i].name, fmt[c] ? val(k == MEM ? v / 1024 : v, fmt[c]) : mbs(v)); } else put(b, " | |"); }
        put(b, "\n");
    }
    put(b, "\n");
}

static void write_now(const Sample *s, const Row *R, int n, const char *today, const char *older) {
    const Sensors *z = &s->z; Buf b = {0}; char c[16], bt[80], row[500]; clock_text(c, sizeof c, s->t); struct tm m; localtime_r(&s->t, &m); char d[40]; strftime(d, sizeof d, "%B %-d", &m);
    put(&b, "---\ntype: log\ntags: [system]\n---\n# Mac Activity\n\n**%s** at %s on %s. This page updates by itself every 5 minutes, so don’t edit it.\n\n", word(level(s->load[0], s->load[1], s->freepct)), c, d);
    put(&b, "| | Now | More |\n| --- | --- | --- |\n");
    put(&b, "| **Load** | %.0f | %.0f over 5 minutes, %.0f over 15. %d programs running |\n", s->load[0], s->load[1], s->load[2], s->procs);
    put(&b, "| **CPU** | %.0f%% | Fast cores %s, efficiency cores %s |\n", s->cpu, val(z->pcore, "%.0f%%"), val(z->ecore, "%.0f%%"));
    put(&b, "| **GPU** | %s | %s of memory, %s |\n", val(s->gpu, "%.0f%%"), val(z->gpu_mem_mb < 0 ? NA : z->gpu_mem_mb / 1024, "%.1f GB"), val(z->gpu_w, "%.1f W"));
    put(&b, "| **Memory** | %d%% free | Apps %.1f GB, system %.1f GB, compressed %.1f GB, cached files %.1f GB |\n", s->freepct, z->app_mb / 1024, z->wired_mb / 1024, s->comp / 1024, z->cached_mb / 1024);
    put(&b, "| **Swap** | %.1f GB | Reading %s MB/s, writing %s MB/s |\n", s->swap / 1024, mbs(z->swap_in), mbs(z->swap_out));
    put(&b, "| **Heat** | %s | CPU %s (hottest spot %s), GPU %s, SSD %s, battery %s |\n", heat_word(z->heat), val(z->cpu_c, "%.0f°"), val(z->cpu_hot, "%.0f°"), val(z->gpu_c, "%.0f°"), val(z->ssd_c, "%.0f°"), val(z->batt_c, "%.0f°"));
    if (z->fans) put(&b, "| **Fans** | %s | %s of top speed |\n", val(z->fan_rpm, "%.0f rpm"), val(z->fan_max > 0 ? 100 * z->fan_rpm / z->fan_max : NA, "%.0f%%"));
    put(&b, "| **Power** | %s | ", val(z->watts, "%.0f W")); if (z->batt_pct >= 0) put(&b, "%s, battery %d%%. Battery health %s, %d cycles", z->charging ? "Charging" : z->plugged ? "Plugged in" : "On battery", z->batt_pct, val(batt_health, "%.0f%%"), z->batt_cycles); put(&b, " |\n");
    put(&b, "| **Network** | %s MB/s down | %s MB/s up |\n| **Disk** | %s MB/s read | %s MB/s written, %.0f GB free |\n", mbs(z->net_in), mbs(z->net_out), mbs(z->disk_r), mbs(z->disk_w), s->disk);
    put(&b, "| **Running** | %d Claude session%s | %d simulator%s, builds: %s. Mac on for %.1f days |\n\n", s->sessions, s->sessions == 1 ? "" : "s", s->sims, s->sims == 1 ? "" : "s", build_text(s->builds, bt, sizeof bt), z->uptime_h / 24);
    put(&b, "## Using the most\n\n"); static const char *const f1[] = {"%.1f GB", "%.1f%%", "%.1f%%"}, *const f2[] = {NULL, "%.2f W", NULL};
    top_table(&b, s, (const int[]){MEM, CPU, GPU}, "| Memory | | CPU | | GPU | |", f1, TOP); top_table(&b, s, (const int[]){DISK, POWER, NET}, "| Disk | MB/s | Power | | Network | MB/s |", f2, 5);
    put(&b, "## Last three hours\n\n"); half_hours(&b, R, n, 6);
    put(&b, "## Overloaded today\n\n"); overloads(&b, R, n);
    put(&b, "## Each day\n\n| Day | Usual load | Highest load | Overloaded | Least memory free | Most swap | Usual GPU | Hottest CPU | Usual power | Biggest app |\n| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |\n");
    if (day_row(row, sizeof row, today, R, n)) put(&b, "%s", row);
    put(&b, "%s\n", older);
    put(&b, "> [!info]- What the words mean\n> - **Load** is how much work is waiting. This Mac has %d cores, so about %d is full.\n> - **Busy** means load has stayed at %d or more, or 30%% or less memory free. **Overloaded** means %d or more, or 15%% or less.\n"
        "> - **CPU** and **GPU** are shares of the whole chip, averaged over the last minute. Programs that run for only a few seconds count in the total but not by name, so the apps can add up to less.\n> - **Swap** is memory pushed out to the disk. High swap makes everything slow.\n"
        "> - **Heat** is macOS’s own rating: Normal, Warm, Hot or Very hot. At Hot, the Mac slows itself down. Temperatures are in Celsius.\n"
        "> - **Power** is what the whole Mac is drawing. By app, it’s macOS’s estimate.\n> - Disk and power by app cover your own programs, not macOS’s system ones. Network by app is a 5-second look at each page update.\n"
        "> - **Claude sessions** includes everything those chats are running, such as renders.\n> - Only app names and numbers are recorded. A dash means there was no reading.\n", ncpu, ncpu, 2 * ncpu, 5 * ncpu);
    put(&b, "\n> [!info]- Stop it or start it again\n> Wattwind records this. Paste one of these into Terminal.\n>\n> Stop: `launchctl bootout gui/$(id -u)/local.wattwind.collector`\n>\n"
        "> Start: `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.wattwind.collector.plist`\n>\n> A stop lasts until you next log in or open Wattwind, and it also stops Wattwind’s battery history.\n>\n"
        "> The minute-by-minute numbers, kept for %d days, are in `~/Library/Application Support/Wattwind/data.db`.\n", KEEP_DAYS);
    write_note("Mac Activity", &b); free(b.s);
}

// ---------- what the collector calls ----------
static Sample latest;
int activity_read(int look, ActivityReading *o) {
    static int started; if (!started) { size_t z = sizeof ncpu; sysctlbyname("hw.ncpu", &ncpu, &z, NULL, 0); mach_timebase_info(&tb); sensors_start(); started = 1; }
    int bad = take(&latest, look); const Sensors *z = &latest.z;
    *o = (ActivityReading){.time = latest.t, .cpu_percent = latest.cpu, .battery_percent = z->batt_pct, .plugged_in = z->plugged, .battery_mv = z->batt_mv, .battery_ma = z->batt_ma, .processes = seen, .process_count = bad ? 0 : nseen};
    return bad;
}

int activity_save(sqlite3 *db) {
    char *line = NULL; size_t len = 0; FILE *f = open_memstream(&line, &len); if (!f) return -1;
    write_line(f, &latest); fclose(f); sqlite3_stmt *st = prepare_insert(db, ""); int k = st ? insert_line(db, st, line) : -1; sqlite3_finalize(st); free(line);
    const Sensors *z = &latest.z;
    if (k == 1 && z->fans > 0) { // not in the stand-alone tracker's files, so not in the line either
        if (sqlite3_prepare_v2(db, "UPDATE activity_samples SET fan1_rpm = ?2, fan2_rpm = ?3, fans_set = ?4 WHERE timestamp = ?1", -1, &st, NULL)) k = complain(db, "cannot save the fans");
        else {
            sqlite3_bind_int64(st, 1, latest.t); for (int i = 0; i < 2; i++) if (z->fan[i] >= 0) sqlite3_bind_double(st, 2 + i, z->fan[i]);
            sqlite3_bind_int(st, 4, z->fans_set); if (sqlite3_step(st) != SQLITE_DONE) k = complain(db, "cannot save the fans");
        }
        sqlite3_finalize(st);
    }
    static char day[16]; char today[16]; day_name(today, sizeof today, latest.t);
    if (strcmp(day, today)) { char q[120]; snprintf(q, sizeof q, "DELETE FROM activity_samples WHERE timestamp < %ld", (long)latest.t - KEEP_DAYS * 86400L); if (sqlite3_exec(db, q, NULL, NULL, NULL)) complain(db, "cannot remove old rows"); strcpy(day, today); }
    return k < 0 ? -1 : 0;
}

long activity_import(sqlite3 *db, const char *path) {
    FILE *f = fopen(path, "r"); if (!f) { fprintf(stderr, "cannot read %s: %s\n", path, strerror(errno)); return -1; }
    // Skips minutes that were already there, so importing twice, or beside a running collector, adds nothing double.
    if (sqlite3_exec(db, "BEGIN IMMEDIATE; CREATE TEMP TABLE had AS SELECT timestamp AS t FROM activity_samples; CREATE INDEX temp.had_t ON had(t);", NULL, NULL, NULL)) { fclose(f); complain(db, "cannot import"); sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL); return -1; }
    sqlite3_stmt *st = prepare_insert(db, " WHERE NOT EXISTS (SELECT 1 FROM temp.had WHERE t BETWEEN ?1 - 30 AND ?1 + 30)");
    char *line = NULL; size_t cap = 0; ssize_t n; long added = 0; int bad = !st;
    while (!bad && (n = getline(&line, &cap, f)) > 0) { if (line[n - 1] != '\n') break; line[n - 1] = 0; int k = insert_line(db, st, line); if (k < 0) bad = 1; else added += k; } // an unfinished last line is skipped
    free(line); fclose(f); sqlite3_finalize(st);
    if (sqlite3_exec(db, bad ? "ROLLBACK" : "DROP TABLE temp.had; COMMIT", NULL, NULL, NULL)) { complain(db, "cannot import"); return -1; }
    return bad ? -1 : added;
}

void activity_write_pages(sqlite3 *db, const char *to) {
    static char last_day[16], older[14 * 500]; char today[16]; const Sample *s = &latest; if (!s->t || strlen(to) >= sizeof folder) return;
    day_name(today, sizeof today, s->t); if (strcmp(folder, to)) { strcpy(folder, to); last_day[0] = 0; }
    Row *R = malloc(sizeof(Row) * MAXROWS); if (!R) return; char *keep;
    if (strcmp(last_day, today)) { // new day or just started: finish the past days once, then remember them
        older[0] = 0; struct tm m; localtime_r(&s->t, &m); int wrote = 0;
        for (int i = 1; i < 14; i++) {
            struct tm x = m; x.tm_mday -= i; x.tm_hour = 12; x.tm_isdst = -1; char d[16], row[500]; day_name(d, sizeof d, mktime(&x));
            int n = load_day(db, d, R, &keep); if (n && !wrote) { write_day(d, R, n); wrote = 1; } // the last day it ran, in case the Mac was asleep at midnight
            if (day_row(row, sizeof row, d, R, n)) strlcat(older, row, sizeof older);
            free(keep);
        }
        read_battery_health(); strcpy(last_day, today);
    }
    int n = load_day(db, today, R, &keep); if (n) write_day(today, R, n);
    write_now(s, R, n, today, older); free(keep); free(R);
}
