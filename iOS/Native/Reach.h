#ifndef DIVE_FLIGHT_REACH_H
#define DIVE_FLIGHT_REACH_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct RRDevice RRDevice;

// Where opening stopped and why. Numbers only: no address, name, key or
// message from the device ever crosses this boundary. The values are shared
// with FlightOpening.swift. Append new ones, never renumber.
//
// stage  0 finished, 1 saved pairing, 2 dial, 3 greeting, 4 pairing check,
//        5 listener request, 6 tunnel dial, 7 tunnel handshake, 8 services
// cause  0 none, 1 refused, 2 no answer in time, 3 unreachable, 4 closed,
//        5 pairing rejected, 6 another identity, 7 unexpected reply,
//        8 cancelled, 9 internal, 10 not permitted, 11 locked,
//        12 Developer Mode off, 13 out of sockets
typedef struct {
    int32_t stage;
    int32_t cause;
    uint32_t stage_ms;
    uint32_t total_ms;
} FlightReach;

// Open one verified link to this phone through the local route. Each step has
// its own limit, and raising stop ends the attempt within a few milliseconds.
// Close a returned device with rr_device_close. Null means see out.
RRDevice *flight_reach_open(uint16_t port, const uint8_t *pairing, size_t len,
                            const uint8_t *stop, FlightReach *out);

typedef struct {
    uint32_t tried;
    uint32_t silent;    // took the connection, never answered as the service
    uint32_t unanswered;
    uint32_t total_ms;
} FlightSweep;

// iOS hands the pairing service the next free port and names it only over
// Bonjour. When that name is unavailable, greet the phone's own high ports
// until one answers as the pairing service. No pairing data is sent.
// Returns the port, or zero.
uint16_t flight_reach_sweep(const uint16_t *skip, size_t skip_len, uint32_t limit_ms,
                            const uint8_t *stop, FlightSweep *out);
#ifdef __cplusplus
}
#endif
#endif
