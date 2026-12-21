#ifndef DIVE_FLIGHT_CONTEXT_H
#define DIVE_FLIGHT_CONTEXT_H
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct FlightContext FlightContext;
typedef struct RRDevice RRDevice;
// The context belongs to exactly one live, paired RRDevice. Free before
// closing that device. Calls must be serial. Return buffers use rr_string_free.
// inspect=false identifies the foreground ONLY; do not use it to authorize input.
// Only accept an inspected response with every applicable guard clear.
FlightContext *flight_context_new(void);
void flight_context_free(FlightContext *);
char *flight_context_read(FlightContext *, RRDevice *, bool inspect, uint32_t timeout_ms);
char *flight_context_tap_read(FlightContext *, RRDevice *, double x, double y, double width, double height, uint32_t timeout_ms);
#ifdef __cplusplus
}
#endif
#endif
