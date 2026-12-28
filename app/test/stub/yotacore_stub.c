// Minimal stand-in for libyotacore with the same C ABI, used by
// desktop_core_isolate_test.dart. YotaStart/YotaStop block for a while so the
// test can check that the calling isolate stays responsive.
#include <stdlib.h>
#include <string.h>
#include <time.h>

static char g_status[16] = "stopped";
static int g_starts = 0;
static int g_stops = 0;
static int g_polls = 0;

// Busy-wait on the monotonic clock: immune to anything that shortens sleeps.
static void nap_ms(int ms) {
  struct timespec a, b;
  clock_gettime(CLOCK_MONOTONIC, &a);
  do {
    clock_gettime(CLOCK_MONOTONIC, &b);
  } while ((b.tv_sec - a.tv_sec) * 1000 + (b.tv_nsec - a.tv_nsec) / 1000000 < ms);
}

static char *dup_str(const char *s) {
  char *p = malloc(strlen(s) + 1);
  strcpy(p, s);
  return p;
}

char *YotaStart(const char *config) {
  nap_ms(1200);
  g_starts++;
  if (strstr(config, "fail") != NULL) {
    strcpy(g_status, "error");
    return dup_str("stub: start failed");
  }
  strcpy(g_status, "running");
  return NULL;
}

char *YotaStop(void) {
  nap_ms(800);
  g_stops++;
  strcpy(g_status, "stopped");
  return NULL;
}

char *YotaStatus(void) { return dup_str(g_status); }
char *YotaPollLogs(void) { g_polls++; return dup_str(""); }
int YotaStubPolls(void) { return g_polls; }
char *YotaCheckRuleSet(const unsigned char *data, int length) {
  if (length == 1 && data[0] == 42) return NULL;
  return dup_str("stub: invalid rule-set");
}
char *YotaVersion(void) { return dup_str("stub"); }
int YotaStubStarts(void) { return g_starts; }
int YotaStubStops(void) { return g_stops; }
void YotaFree(char *p) { free(p); }
