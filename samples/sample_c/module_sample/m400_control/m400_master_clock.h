#ifndef M400_MASTER_CLOCK_H
#define M400_MASTER_CLOCK_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    int64_t offsetNs; /* Master CLOCK_REALTIME minus M3 CLOCK_REALTIME. */
    int64_t rttNs;
} T_M400MasterClockSample;

int M400MasterClock_Start(void);
bool M400MasterClock_Get(int64_t realtimeNs, T_M400MasterClockSample *sample);

#endif
