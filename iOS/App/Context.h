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
// Only process identity is returned, never screen contents.
FlightContext *flight_context_new(void);
void flight_context_free(FlightContext *);
char *flight_context_read(FlightContext *, RRDevice *, uint32_t timeout_ms);
#ifdef __cplusplus
}
#endif
#endif
