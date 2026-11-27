#include "m400_master_clock.h"

#include "utils/cJSON.h"

#include <arpa/inet.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#define MASTER_ADDRESS "192.168.125.6"
#define MASTER_PORT 52000
#define PROBE_COUNT 6
#define MAX_RTT_NS 100000000LL
#define MAX_AGE_NS 15000000000LL
#define MAX_CLOCK_STEP_NS 50000000LL

typedef struct {
    T_M400MasterClockSample sample;
    int64_t realtimeNs;
    int64_t monotonicNs;
} T_ClockObservation;

static pthread_mutex_t s_clockMutex = PTHREAD_MUTEX_INITIALIZER;
static T_ClockObservation s_clock;

static int64_t ClockNs(clockid_t clockId)
{
    struct timespec value;
    clock_gettime(clockId, &value);
    return (int64_t) value.tv_sec * 1000000000LL + value.tv_nsec;
}

bool M400MasterClock_Get(int64_t realtimeNs, T_M400MasterClockSample *sample)
{
    pthread_mutex_lock(&s_clockMutex);
    T_ClockObservation last = s_clock;
    pthread_mutex_unlock(&s_clockMutex);

    int64_t ageNs = ClockNs(CLOCK_MONOTONIC) - last.monotonicNs;
    if (last.monotonicNs == 0 || ageNs < 0 || ageNs > MAX_AGE_NS) return false;
    int64_t clockStepNs = (realtimeNs - last.realtimeNs) - ageNs;
    if (clockStepNs < -MAX_CLOCK_STEP_NS || clockStepNs > MAX_CLOCK_STEP_NS) return false;
    if (sample != NULL) *sample = last.sample;
    return true;
}

static bool ReadReply(char *response, unsigned sequence, int64_t originNs, int64_t arrivalNs,
                      T_M400MasterClockSample *sample)
{
    cJSON *message = cJSON_Parse(response);
    if (message == NULL) return false;
    const cJSON *type = cJSON_GetObjectItemCaseSensitive(message, "type");
    const cJSON *seq = cJSON_GetObjectItemCaseSensitive(message, "sequence");
    const cJSON *origin = cJSON_GetObjectItemCaseSensitive(message, "t1_client_ns");
    const cJSON *received = cJSON_GetObjectItemCaseSensitive(message, "t2_master_ns");
    const cJSON *sent = cJSON_GetObjectItemCaseSensitive(message, "t3_master_ns");
    bool valid = cJSON_IsString(type) && strcmp(type->valuestring, "time_sync_response") == 0 &&
                 cJSON_IsNumber(seq) && seq->valuedouble == sequence &&
                 cJSON_IsNumber(origin) && origin->valuedouble == (double) originNs &&
                 cJSON_IsNumber(received) && cJSON_IsNumber(sent) &&
                 received->valuedouble > 0 && sent->valuedouble >= received->valuedouble &&
                 sent->valuedouble < 9.0e18;
    if (valid) {
        int64_t t2 = (int64_t) received->valuedouble;
        int64_t t3 = (int64_t) sent->valuedouble;
        sample->rttNs = (arrivalNs - originNs) - (t3 - t2);
        sample->offsetNs = (t2 - originNs) + ((t3 - t2) - (arrivalNs - originNs)) / 2;
        valid = sample->rttNs >= 0 && sample->rttNs <= MAX_RTT_NS;
    }
    cJSON_Delete(message);
    return valid;
}

static void ProbeMaster(void)
{
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return;
    const struct timeval timeout = {.tv_sec = 0, .tv_usec = 250000};
    struct sockaddr_in master = {.sin_family = AF_INET, .sin_port = htons(MASTER_PORT)};
    inet_pton(AF_INET, MASTER_ADDRESS, &master.sin_addr);
    if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) != 0 ||
        connect(fd, (const struct sockaddr *) &master, sizeof(master)) != 0) {
        close(fd);
        return;
    }

    unsigned validCount = 0;
    T_ClockObservation best = {.sample.rttNs = MAX_RTT_NS + 1};
    for (unsigned i = 0; i < PROBE_COUNT; ++i) {
        int64_t t1 = ClockNs(CLOCK_REALTIME);
        int64_t startMonoNs = ClockNs(CLOCK_MONOTONIC);
        char request[160];
        int length = snprintf(request, sizeof(request),
                              "{\"type\":\"time_sync_request\",\"sequence\":%u,\"t1_client_ns\":%" PRId64 "}", i, t1);
        if (length < 0 || (size_t) length >= sizeof(request) ||
            send(fd, request, (size_t) length, 0) != length) continue;
        char reply[512];
        ssize_t size = recv(fd, reply, sizeof(reply) - 1, 0);
        int64_t t4 = ClockNs(CLOCK_REALTIME);
        int64_t endMonoNs = ClockNs(CLOCK_MONOTONIC);
        int64_t clockStepNs = (t4 - t1) - (endMonoNs - startMonoNs);
        if (size <= 0 || clockStepNs < -MAX_CLOCK_STEP_NS || clockStepNs > MAX_CLOCK_STEP_NS) continue;
        reply[size] = '\0';
        T_M400MasterClockSample sample;
        if (ReadReply(reply, i, t1, t4, &sample)) {
            ++validCount;
            if (sample.rttNs < best.sample.rttNs) {
                best = (T_ClockObservation) {sample, t4, endMonoNs};
            }
        }
        struct timespec interval = {.tv_nsec = 20000000L};
        nanosleep(&interval, NULL);
    }
    close(fd);
    if (validCount >= 3) {
        pthread_mutex_lock(&s_clockMutex);
        s_clock = best;
        pthread_mutex_unlock(&s_clockMutex);
    }
}

static void *MasterClockTask(void *unused)
{
    (void) unused;
    for (;;) {
        ProbeMaster();
        const struct timespec interval = {.tv_sec = 5};
        nanosleep(&interval, NULL);
    }
    return NULL;
}

int M400MasterClock_Start(void)
{
    pthread_t task;
    int result = pthread_create(&task, NULL, MasterClockTask, NULL);
    if (result == 0) pthread_detach(task);
    return result;
}
