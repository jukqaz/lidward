// Loaded by field-sim.py into the simulated service only: its clocks and
// waits run SPEED times faster, and a look below /gone-server never returns.
// Lidward itself has no such switch.
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define NS 1000000000LL
static long long speed, start[CLOCK_UPTIME_RAW + 1];

static long long ns(const struct timespec *t) { return t->tv_sec * NS + t->tv_nsec; }
static struct timespec span(long long n) { return (struct timespec){n / NS, n % NS}; }

// Every process counts from the same moment, SIM_START of the wall clock.
__attribute__((constructor)) static void begin(void) {
    speed = atoll(getenv("SIM_SPEED"));
    struct timespec t;
    clock_gettime(CLOCK_REALTIME, &t);
    long long since = ns(&t) - atoll(getenv("SIM_START"));
    clockid_t clocks[] = {CLOCK_REALTIME, CLOCK_MONOTONIC, CLOCK_UPTIME_RAW};
    for (int i = 0; i < 3; i++) {
        clock_gettime(clocks[i], &t);
        start[clocks[i]] = ns(&t) - since;
    }
}

static int gettime(clockid_t c, struct timespec *t) {
    int failed = clock_gettime(c, t);
    if (!failed && c <= CLOCK_UPTIME_RAW && start[c]) *t = span(start[c] + (ns(t) - start[c]) * speed);
    return failed;
}

static int nap(const struct timespec *t, struct timespec *left) {
    struct timespec s = span(ns(t) / speed);
    return nanosleep(&s, left);
}

static int event(int q, const struct kevent *in, int n, struct kevent *out, int m, const struct timespec *t) {
    struct timespec s = t ? span(ns(t) / speed) : (struct timespec){0};
    return kevent(q, in, n, out, m, t ? &s : NULL);
}

static int look(const char *path, struct stat *s) {
    while (!strncmp(path, "/gone-server/", 13)) pause();
    return lstat(path, s);
}

__attribute__((used, section("__DATA,__interpose"))) static void *swaps[][2] = {
    {gettime, clock_gettime}, {nap, nanosleep}, {event, kevent}, {look, lstat}};
