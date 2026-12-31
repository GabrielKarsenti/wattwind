#include "sensors.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <notify.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <time.h>

// ---------- small helpers ----------
static double num(CFTypeRef v) { double d = NA; if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue(v, kCFNumberDoubleType, &d); return d; }
static CFTypeRef key(CFTypeRef d, CFStringRef k) { return d && CFGetTypeID(d) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(d, k) : NULL; }
static double take_num(io_registry_entry_t e, CFStringRef k) { CFTypeRef v = IORegistryEntryCreateCFProperty(e, k, NULL, 0); double d = num(v); if (v) CFRelease(v); return d; }
static int take_bool(io_registry_entry_t e, CFStringRef k) { CFTypeRef v = IORegistryEntryCreateCFProperty(e, k, NULL, 0); int b = v == kCFBooleanTrue; if (v) CFRelease(v); return b; }
static void text(CFTypeRef s, char *o, size_t z) { if (!s || CFGetTypeID(s) != CFStringGetTypeID() || !CFStringGetCString(s, o, (CFIndex)z, kCFStringEncodingUTF8)) o[0] = 0; }

// ---------- GPU power (the library behind Activity Monitor's energy numbers) ----------
typedef struct IOReportSub *IOReportSubRef;
CFMutableDictionaryRef IOReportCopyChannelsInGroup(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
IOReportSubRef IOReportCreateSubscription(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
CFDictionaryRef IOReportCreateSamples(IOReportSubRef, CFMutableDictionaryRef, CFTypeRef);
CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
CFStringRef IOReportChannelGetGroup(CFDictionaryRef); CFStringRef IOReportChannelGetChannelName(CFDictionaryRef); CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef);
int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef, int32_t);

static IOReportSubRef rep; static CFMutableDictionaryRef rep_ch; static CFDictionaryRef rep_prev; static uint64_t rep_at;
static void report_start(void) {
    CFMutableDictionaryRef a = IOReportCopyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0); if (!a) return;
    rep = IOReportCreateSubscription(NULL, a, &rep_ch, 0, NULL); CFRelease(a);
}
static void report_read(Sensors *s) {
    s->gpu_w = NA; if (!rep || !rep_ch) return;
    CFDictionaryRef now = IOReportCreateSamples(rep, rep_ch, NULL); uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); if (!now) return;
    if (rep_prev && t > rep_at) {
        double sec = (double)(t - rep_at) / 1e9; CFDictionaryRef d = IOReportCreateSamplesDelta(rep_prev, now, NULL); CFTypeRef list = key(d, CFSTR("IOReportChannels"));
        for (CFIndex i = 0, n = list ? CFArrayGetCount(list) : 0; i < n; i++) {
            CFDictionaryRef c = CFArrayGetValueAtIndex(list, i); char g[64], nm[96], u[16]; text(IOReportChannelGetGroup(c), g, sizeof g); text(IOReportChannelGetChannelName(c), nm, sizeof nm);
            if (!strcmp(g, "Energy Model")) {
                if (strcmp(nm, "GPU Energy")) continue; // the CPU and Neural Engine counters stay at zero on this Mac
                text(IOReportChannelGetUnitLabel(c), u, sizeof u); double k = !strncmp(u, "mJ", 2) ? 1e-3 : !strncmp(u, "uJ", 2) ? 1e-6 : !strncmp(u, "nJ", 2) ? 1e-9 : 0;
                double w = (double)IOReportSimpleGetIntegerValue(c, 0) * k / sec; if (k) s->gpu_w = (s->gpu_w < 0 ? 0 : s->gpu_w) + w;
            }
        }
        if (d) CFRelease(d);
    }
    if (rep_prev) CFRelease(rep_prev);
    rep_prev = now; rep_at = t;
}

// ---------- GPU: memory in use, and time used by each process ----------
typedef struct { uint64_t id; double ns; } Client;
static Client *cl_prev; static int cl_nprev, cl_ready;
static int by_id(const void *a, const void *b) { uint64_t x = ((const Client *)a)->id, y = ((const Client *)b)->id; return (x > y) - (x < y); }
static double gpu_memory(void) {
    io_iterator_t it; double mb = NA; if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it)) return NA;
    for (io_object_t a; (a = IOIteratorNext(it)); IOObjectRelease(a)) { CFTypeRef p = IORegistryEntryCreateCFProperty(a, CFSTR("PerformanceStatistics"), NULL, 0); double v = num(key(p, CFSTR("In use system memory"))); if (v >= 0) mb = (mb < 0 ? 0 : mb) + v / 1048576; if (p) CFRelease(p); }
    IOObjectRelease(it); return mb;
}
int gpu_by_pid(PidVal **out) {
    *out = NULL; io_iterator_t it, ch; int n = 0, cap = 256, k = 0; Client *c = malloc(sizeof *c * (size_t)cap); PidVal *o = malloc(sizeof *o * (size_t)cap);
    if (!c || !o || IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it)) { free(c); free(o); return 0; }
    for (io_object_t a; (a = IOIteratorNext(it)); IOObjectRelease(a)) {
        if (IORegistryEntryGetChildIterator(a, kIOServicePlane, &ch)) continue;
        for (io_object_t u; (u = IOIteratorNext(ch)); IOObjectRelease(u)) {
            CFTypeRef use = IORegistryEntryCreateCFProperty(u, CFSTR("AppUsage"), NULL, 0); if (!use) continue;
            double ns = 0; if (CFGetTypeID(use) == CFArrayGetTypeID()) for (CFIndex i = 0; i < CFArrayGetCount(use); i++) { double v = num(key(CFArrayGetValueAtIndex(use, i), CFSTR("accumulatedGPUTime"))); if (v > 0) ns += v; }
            CFRelease(use); CFTypeRef who = IORegistryEntryCreateCFProperty(u, CFSTR("IOUserClientCreator"), NULL, 0); char w[128]; text(who, w, sizeof w); if (who) CFRelease(who);
            int pid; uint64_t id; if (sscanf(w, "pid %d", &pid) != 1 || IORegistryEntryGetRegistryEntryID(u, &id)) continue;
            if (n == cap) { cap *= 2; Client *c2 = realloc(c, sizeof *c * (size_t)cap); if (c2) c = c2; PidVal *o2 = realloc(o, sizeof *o * (size_t)cap); if (o2) o = o2; if (!c2 || !o2) { cap = n; IOObjectRelease(u); break; } }
            c[n].id = id; c[n++].ns = ns;
            Client probe = {id, 0}, *was = bsearch(&probe, cl_prev, (size_t)cl_nprev, sizeof *cl_prev, by_id); double d = was ? ns - was->ns : cl_ready ? ns : 0;
            if (d > 0) { o[k].pid = pid; o[k++].v = d / 1e9; }
        }
        IOObjectRelease(ch);
    }
    IOObjectRelease(it); qsort(c, (size_t)n, sizeof *c, by_id); free(cl_prev); cl_prev = c; cl_nprev = n; cl_ready = 1; *out = o; return k;
}

// ---------- SSD and battery temperature ----------
typedef struct __IOHIDEvent *HIDEvent; typedef struct __IOHIDServiceClient *HIDService; typedef struct __IOHIDEventSystemClient *HIDClient;
HIDClient IOHIDEventSystemClientCreate(CFAllocatorRef); int IOHIDEventSystemClientSetMatching(HIDClient, CFDictionaryRef); CFArrayRef IOHIDEventSystemClientCopyServices(HIDClient);
HIDEvent IOHIDServiceClientCopyEvent(HIDService, int64_t, int32_t, int64_t); double IOHIDEventGetFloatValue(HIDEvent, int32_t); CFTypeRef IOHIDServiceClientCopyProperty(HIDService, CFStringRef);
#define MAXT 128
static CFArrayRef hid_list; static int hid_kind[MAXT];
static void temp_start(void) {
    int page = 0xff00, use = 5; CFNumberRef a = CFNumberCreate(NULL, kCFNumberIntType, &page), b = CFNumberCreate(NULL, kCFNumberIntType, &use);
    const void *k[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")}, *v[] = {a, b}; CFDictionaryRef m = CFDictionaryCreate(NULL, k, v, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    HIDClient hid = IOHIDEventSystemClientCreate(NULL); if (hid) { IOHIDEventSystemClientSetMatching(hid, m); hid_list = IOHIDEventSystemClientCopyServices(hid); }
    CFRelease(m); CFRelease(a); CFRelease(b);
    for (CFIndex i = 0, n = hid_list ? CFArrayGetCount(hid_list) : 0; i < n && i < MAXT; i++) {
        CFTypeRef p = IOHIDServiceClientCopyProperty((HIDService)CFArrayGetValueAtIndex(hid_list, i), CFSTR("Product")); char nm[96]; text(p, nm, sizeof nm); if (p) CFRelease(p);
        hid_kind[i] = strstr(nm, "NAND") ? 0 : strstr(nm, "gas gauge battery") ? 1 : -1;
    }
}
static void temp_read(Sensors *s) { // the hottest sensor of each
    double top[2] = {NA, NA};
    for (CFIndex i = 0, m = hid_list ? CFArrayGetCount(hid_list) : 0; i < m && i < MAXT; i++) {
        int k = hid_kind[i]; if (k < 0) continue; HIDEvent e = IOHIDServiceClientCopyEvent((HIDService)CFArrayGetValueAtIndex(hid_list, i), 15, 0, 0); if (!e) continue;
        double c = IOHIDEventGetFloatValue(e, 15 << 16); CFRelease(e); if (c <= 0 || c > 130) continue;
        if (c > top[k]) top[k] = c;
    }
    s->ssd_c = top[0]; s->batt_c = top[1];
}

// ---------- fans, whole-Mac power, CPU and GPU temperature (reads only) ----------
typedef struct { uint32_t key; uint8_t ver[6]; uint16_t pad; uint8_t plimit[16]; uint32_t size, type; uint8_t attr, pad2[3]; uint8_t result, status, cmd, pad3; uint32_t d32; uint8_t bytes[32]; } SMC;
_Static_assert(sizeof(SMC) == 80, "the SMC driver expects 80 bytes");
static io_connect_t smc;
static double smc_read(const char *k) {
    if (!smc) return NA;
    SMC in = {0}, out = {0}; size_t z = sizeof out; in.key = (uint32_t)k[0] << 24 | (uint32_t)k[1] << 16 | (uint32_t)k[2] << 8 | (uint32_t)k[3];
    in.cmd = 9; if (IOConnectCallStructMethod(smc, 2, &in, sizeof in, &out, &z) || out.result) return NA; // 9 = describe
    uint32_t type = out.type; in.size = out.size; in.cmd = 5; z = sizeof out; if (IOConnectCallStructMethod(smc, 2, &in, sizeof in, &out, &z) || out.result) return NA; // 5 = read
    if (type == 0x666c7420) { float f; memcpy(&f, out.bytes, 4); return f; } // 'flt '
    if (type == 0x75693820) return out.bytes[0];                             // 'ui8 '
    return NA;
}

static char cpu_keys[96][5], gpu_keys[48][5]; static int ncpuk, ngpuk;
static void smc_find_temps(void) { // names differ between Macs, so look once for every CPU (Tp, Te) and GPU (Tg) sensor
    SMC in = {0}, out = {0}; size_t z = sizeof out; in.key = 0x234b4559; in.size = 4; in.cmd = 5; if (!smc || IOConnectCallStructMethod(smc, 2, &in, sizeof in, &out, &z) || out.result) return;
    uint32_t n = (uint32_t)out.bytes[0] << 24 | (uint32_t)out.bytes[1] << 16 | (uint32_t)out.bytes[2] << 8 | out.bytes[3]; if (n > 10000) return;
    for (uint32_t i = 0; i < n; i++) {
        memset(&in, 0, sizeof in); in.cmd = 8; in.d32 = i; z = sizeof out; if (IOConnectCallStructMethod(smc, 2, &in, sizeof in, &out, &z) || out.result) continue;
        char k[5] = {(char)(out.key >> 24), (char)(out.key >> 16), (char)(out.key >> 8), (char)out.key, 0}; if (k[0] != 'T') continue;
        if ((k[1] == 'p' || k[1] == 'e') && ncpuk < 96) memcpy(cpu_keys[ncpuk++], k, 5); else if (k[1] == 'g' && ngpuk < 48) memcpy(gpu_keys[ngpuk++], k, 5);
    }
}
static double smc_average(char (*k)[5], int n, double *hot) { double sum = 0; int c = 0; *hot = NA; for (int i = 0; i < n; i++) { double t = smc_read(k[i]); if (t <= 10 || t > 130) continue; sum += t; c++; if (t > *hot) *hot = t; } return c ? sum / c : NA; }

// ---------- network and disk totals ----------
static double net_in0, net_out0, dr0, dw0, si0, so0; static uint64_t rate_at;
static int net_totals(double *in, double *out) { // real network ports only, so VPN traffic isn't counted twice
    int mib[] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0}; size_t len = 0; *in = *out = 0; if (sysctl(mib, 6, NULL, &len, NULL, 0)) return 0;
    len += 4096; char *b = malloc(len); if (!b) return 0;
    if (sysctl(mib, 6, b, &len, NULL, 0)) { free(b); return 0; }
    for (char *p = b; p + sizeof(struct if_msghdr) <= b + len;) {
        struct if_msghdr *h = (void *)p; if (!h->ifm_msglen) break;
        if (h->ifm_type == RTM_IFINFO2) { struct if_msghdr2 *m = (void *)p; char nm[IF_NAMESIZE]; if (if_indextoname(m->ifm_index, nm) && !strncmp(nm, "en", 2)) { *in += (double)m->ifm_data.ifi_ibytes; *out += (double)m->ifm_data.ifi_obytes; } }
        p += h->ifm_msglen;
    }
    free(b); return 1;
}
static void disk_totals(double *r, double *w) { // real drives only; disk images would count the same bytes again
    io_iterator_t it; *r = *w = 0; if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it)) return;
    for (io_object_t d; (d = IOIteratorNext(it)); IOObjectRelease(d)) {
        CFTypeRef pc = IORegistryEntrySearchCFProperty(d, kIOServicePlane, CFSTR("Protocol Characteristics"), NULL, kIORegistryIterateRecursively | kIORegistryIterateParents);
        char how[64]; text(key(pc, CFSTR("Physical Interconnect")), how, sizeof how); if (pc) CFRelease(pc); if (!strcmp(how, "Virtual Interface") || !how[0]) continue;
        CFTypeRef st = IORegistryEntryCreateCFProperty(d, CFSTR("Statistics"), NULL, 0); double a = num(key(st, CFSTR("Bytes (Read)"))), b = num(key(st, CFSTR("Bytes (Write)"))); if (a > 0) *r += a; if (b > 0) *w += b; if (st) CFRelease(st);
    }
    IOObjectRelease(it);
}
static double rate(double now, double was, double sec) { return sec > 0 && now >= was ? (now - was) / sec / 1e6 : 0; }

// ---------- CPU by core type ----------
static uint64_t core0[2][2]; static int ecores = -1;
static void cores(Sensors *s) {
    s->pcore = s->ecore = NA; natural_t n = 0; processor_info_array_t info; mach_msg_type_number_t c; static mach_port_t host; if (!host) host = mach_host_self();
    if (ecores < 0) { int v = 0; size_t z = sizeof v; ecores = sysctlbyname("hw.perflevel1.logicalcpu", &v, &z, NULL, 0) ? 0 : v; }
    if (!ecores || host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &n, &info, &c)) return;
    uint64_t t[2][2] = {{0}}; processor_cpu_load_info_t p = (void *)info;
    for (natural_t i = 0; i < n; i++) { int e = (int)i < ecores; uint64_t idle = p[i].cpu_ticks[CPU_STATE_IDLE], busy = (uint64_t)p[i].cpu_ticks[CPU_STATE_USER] + p[i].cpu_ticks[CPU_STATE_SYSTEM] + p[i].cpu_ticks[CPU_STATE_NICE]; t[e][0] += busy; t[e][1] += busy + idle; }
    vm_deallocate(mach_task_self(), (vm_address_t)info, c * sizeof(integer_t));
    for (int e = 0; e < 2; e++) { if (core0[e][1] && t[e][1] > core0[e][1] && t[e][0] >= core0[e][0]) *(e ? &s->ecore : &s->pcore) = 100.0 * (double)(t[e][0] - core0[e][0]) / (double)(t[e][1] - core0[e][1]); memcpy(core0[e], t[e], sizeof t[e]); }
}

static void battery(Sensors *s) {
    s->batt_pct = s->batt_cycles = s->plugged = s->charging = -1; s->batt_mv = s->batt_ma = 0; io_service_t b = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")); if (!b) return;
    double pct = take_num(b, CFSTR("CurrentCapacity")), max = take_num(b, CFSTR("MaxCapacity"));
    if (pct >= 0 && max > 0) {
        s->batt_pct = (int)(100 * pct / max + .5); s->batt_cycles = (int)take_num(b, CFSTR("CycleCount")); s->plugged = take_bool(b, CFSTR("ExternalConnected")); s->charging = take_bool(b, CFSTR("IsCharging"));
        double mv = take_num(b, CFSTR("Voltage")), ma = take_num(b, CFSTR("InstantAmperage")); if (ma == NA) ma = take_num(b, CFSTR("Amperage")); // only -1 when it is missing
        if (mv > 0 && ma != NA) { s->batt_mv = mv; s->batt_ma = ma; }
    }
    IOObjectRelease(b);
}

static int heat_token = -1;
void sensors_start(void) {
    report_start(); temp_start(); io_service_t v = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC")); if (v) { if (IOServiceOpen(v, mach_task_self(), 0, &smc)) smc = 0; IOObjectRelease(v); smc_find_temps(); }
    if (notify_register_check("com.apple.system.thermalpressurelevel", &heat_token)) heat_token = -1;
}
void sensors_read(Sensors *s) {
    memset(s, 0, sizeof *s); report_read(s); s->gpu_mem_mb = gpu_memory(); temp_read(s); cores(s); battery(s);
    double gpu_hot; s->cpu_c = smc_average(cpu_keys, ncpuk, &s->cpu_hot); s->gpu_c = smc_average(gpu_keys, ngpuk, &gpu_hot);
    s->watts = smc_read("PSTR"); double f = smc_read("FNum"); s->fans = f > 0 ? (int)f : 0; s->fan_rpm = s->fan_max = s->fan[0] = s->fan[1] = NA;
    for (int i = 0; i < s->fans && i < 8; i++) { char k[5]; snprintf(k, sizeof k, "F%dAc", i); double r = smc_read(k); if (r > s->fan_rpm) s->fan_rpm = r; if (i < 2) s->fan[i] = r;
        snprintf(k, sizeof k, "F%dMd", i); if (smc_read(k) == 1) s->fans_set = 1;
        snprintf(k, sizeof k, "F%dmd", i); if (smc_read(k) == 1) s->fans_set = 1; // the name since macOS 27.3.1
        snprintf(k, sizeof k, "F%dMx", i); r = smc_read(k); if (r > s->fan_max) s->fan_max = r; }
    uint64_t lv = 0; s->heat = heat_token >= 0 && !notify_get_state(heat_token, &lv) ? (int)lv : -1;
    double ni, no, r, w, si = 0, so = 0; static mach_port_t host; if (!host) host = mach_host_self();
    net_totals(&ni, &no); disk_totals(&r, &w); vm_statistics64_data_t vm; mach_msg_type_number_t c = HOST_VM_INFO64_COUNT; double pg = (double)vm_kernel_page_size; s->app_mb = s->wired_mb = s->cached_mb = NA;
    if (!host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &c)) { si = (double)vm.swapins * pg; so = (double)vm.swapouts * pg; s->app_mb = ((double)vm.internal_page_count - vm.purgeable_count) * pg / 1048576; s->wired_mb = vm.wire_count * pg / 1048576; s->cached_mb = ((double)vm.external_page_count + vm.purgeable_count) * pg / 1048576; }
    uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); double sec = rate_at ? (double)(t - rate_at) / 1e9 : 0;
    s->net_in = rate(ni, net_in0, sec); s->net_out = rate(no, net_out0, sec); s->disk_r = rate(r, dr0, sec); s->disk_w = rate(w, dw0, sec); s->swap_in = rate(si, si0, sec); s->swap_out = rate(so, so0, sec);
    net_in0 = ni; net_out0 = no; dr0 = r; dw0 = w; si0 = si; so0 = so; rate_at = t;
    struct timeval bt; size_t z = sizeof bt; if (!sysctlbyname("kern.boottime", &bt, &z, NULL, 0)) s->uptime_h = difftime(time(NULL), bt.tv_sec) / 3600;
}
