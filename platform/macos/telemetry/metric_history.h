#ifndef SD_METRIC_HISTORY_H
#define SD_METRIC_HISTORY_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#define SD_TEL_HISTORY_LEN 60
#define SD_RATE_HISTORY_LEN 24
#define SD_RATE_COUNTER_LIMIT 64
#define SD_HISTORY_MAX_GAP_NS UINT64_C(90000000000)
#define SD_HISTORY_MIN_RATE_NS UINT64_C(50000000)
// The maximum uint64 delta in >50 ms is below 4e20 B/s.
#define SD_HISTORY_VALUES_CAP (SD_TEL_HISTORY_LEN * 24 + 1)
#define SD_HISTORY_TIMES_CAP (SD_TEL_HISTORY_LEN * 24 + 1)

typedef struct {
    double values[SD_TEL_HISTORY_LEN];
    double epochs[SD_TEL_HISTORY_LEN];
    size_t head, count;
} SDMetricRing;

static inline double sd_history_epoch_now(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_REALTIME, &ts) != 0) return 0;
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static inline void sd_history_clear(SDMetricRing *h) { *h = (SDMetricRing){0}; }

static inline int sd_history_push(SDMetricRing *h, double value, double epoch) {
    if (!h || !isfinite(value) || value < 0 || !isfinite(epoch) || epoch <= 0) return 0;
    // Do not connect samples across a wall-clock correction backwards.
    if (h->count && epoch < h->epochs[(h->head + SD_TEL_HISTORY_LEN - 1) % SD_TEL_HISTORY_LEN])
        sd_history_clear(h);
    h->values[h->head] = value;
    h->epochs[h->head] = epoch;
    h->head = (h->head + 1) % SD_TEL_HISTORY_LEN;
    if (h->count < SD_TEL_HISTORY_LEN) h->count++;
    return 1;
}

// Both CSVs describe exactly the same samples; either both fit or neither is
// emitted. No interpolation or inferred time. Keep chronological ring order.
static inline int sd_history_format(const SDMetricRing *h, size_t limit, int decimals,
                                    char *values, size_t values_cap, char *times, size_t times_cap) {
    if (!values || !values_cap || !times || !times_cap) return 0;
    values[0] = times[0] = 0;
    if (!h || h->count > SD_TEL_HISTORY_LEN || h->head >= SD_TEL_HISTORY_LEN || decimals < 0 || decimals > 3) return 0;
    size_t count = h->count < limit ? h->count : limit;
    size_t start = (h->head + SD_TEL_HISTORY_LEN - count) % SD_TEL_HISTORY_LEN;
    size_t vpos=0, tpos=0;
    for (size_t i=0; i<count; i++) {
        size_t j=(start+i)%SD_TEL_HISTORY_LEN;
        if (!isfinite(h->values[j]) || h->values[j] < 0 || !isfinite(h->epochs[j]) || h->epochs[j] <= 0) goto fail;
        int v=snprintf(values+vpos, values_cap-vpos, "%s%.*f", i?",":"", decimals, h->values[j]);
        int t=snprintf(times+tpos, times_cap-tpos, "%s%.3f", i?",":"", h->epochs[j]);
        if (v<0 || t<0 || (size_t)v>=values_cap-vpos || (size_t)t>=times_cap-tpos) goto fail;
        vpos+=(size_t)v; tpos+=(size_t)t;
    }
    return 1;
fail:
    values[0] = times[0] = 0;
    return 0;
}

// Network and disk counters can change membership, wrap, reset or fail.
// Compare individual stable identities, not only aggregate byte counts: adding
// a device with historic bytes must not appear as instantaneous traffic.
typedef struct { uint64_t id, first, second; } SDCounterPair;
typedef struct {
    SDCounterPair previous[SD_RATE_COUNTER_LIMIT];
    size_t count;
    uint64_t prev_ns;
    SDMetricRing first, second;
} SDRateHistory;

static inline void sd_rate_clear(SDRateHistory *h) { *h=(SDRateHistory){0}; }

static inline int sd_counter_totals(const SDCounterPair *c, size_t n, uint64_t *a, uint64_t *b) {
    *a=*b=0;
    if (!c || !n || n>SD_RATE_COUNTER_LIMIT) return 0;
    for (size_t i=0;i<n;i++) {
        if (!c[i].id || UINT64_MAX-*a<c[i].first || UINT64_MAX-*b<c[i].second) return 0;
        for (size_t j=0;j<i;j++) if (c[j].id==c[i].id) return 0;
        *a+=c[i].first; *b+=c[i].second;
    }
    return 1;
}

static inline int sd_rate_observe(SDRateHistory *h, const SDCounterPair *c, size_t n,
                                  uint64_t now_ns, double epoch, double *first, double *second) {
    *first=*second=0;
    uint64_t a,b;
    if (!now_ns || !isfinite(epoch) || epoch<=0 || !sd_counter_totals(c,n,&a,&b)) {
        sd_rate_clear(h); return 0;
    }
    int valid=h->count==n && h->prev_ns && now_ns>h->prev_ns;
    uint64_t elapsed=valid ? now_ns-h->prev_ns : 0;
    valid=valid && elapsed<=SD_HISTORY_MAX_GAP_NS;
    double da=0, db=0;
    if (valid) for (size_t i=0;i<n;i++) {
        size_t j=0;
        while (j<n && h->previous[j].id!=c[i].id) j++;
        if (j==n || c[i].first<h->previous[j].first || c[i].second<h->previous[j].second) { valid=0; break; }
        da+=(double)(c[i].first-h->previous[j].first);
        db+=(double)(c[i].second-h->previous[j].second);
    }
    // An early refresh does not consume an interval or add a false point.
    if (valid && elapsed<=SD_HISTORY_MIN_RATE_NS) return 0;
    if (!valid) sd_rate_clear(h);
    memcpy(h->previous,c,n*sizeof(*c)); h->count=n; h->prev_ns=now_ns;
    if (!valid) return 0;
    *first=da*1e9/(double)elapsed; *second=db*1e9/(double)elapsed;
    if (!sd_history_push(&h->first,*first,epoch) || !sd_history_push(&h->second,*second,epoch)) {
        sd_rate_clear(h); return 0;
    }
    return 1;
}

#endif
