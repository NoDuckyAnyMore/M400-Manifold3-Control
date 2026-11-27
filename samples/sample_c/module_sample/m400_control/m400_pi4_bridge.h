#ifndef M400_PI4_BRIDGE_H
#define M400_PI4_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

#define M400_PI4_MESSAGE_MAX_BYTES 240

/* The callback receives a single printable UTF-8 line, up to 240 bytes. */
typedef void (*M400Pi4MessageCallback)(const char *message);

typedef enum {
    M400_PI4_TX_STOPPED = 0,
    M400_PI4_TX_STARTING = 1,
    M400_PI4_TX_ACTIVE = 2,
    M400_PI4_TX_ERROR = 3,
} E_M400Pi4TxStatus;

typedef enum {
    M400_PI4_WIFI_UNKNOWN = 0,
    M400_PI4_WIFI_UP = 1,
    M400_PI4_WIFI_DOWN = 2,
} E_M400Pi4WifiStatus;

typedef struct {
    bool seen;
    bool online;
    E_M400Pi4TxStatus tx;
    E_M400Pi4WifiStatus wifi;
} T_M400Pi4Status;

/* Starts a detached TCP listener. It retries while the network interface is down. */
int M400Pi4Bridge_Start(const char *interfaceName, const char *allowedPeerIp,
                        uint16_t port, M400Pi4MessageCallback callback);

/* Sends one Pilot widget event to the Pi4 subscriber, if connected. */
void M400Pi4Bridge_PublishEvent(const char *type, uint32_t index,
                                const char *name, const char *state);

/* Records the result of a successful local CSV transition for the SDR client. */
void M400Pi4Bridge_SetRecording(bool recording);
T_M400Pi4Status M400Pi4Bridge_GetStatus(void);

#endif
