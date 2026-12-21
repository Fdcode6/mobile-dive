#ifndef DIVE_FLIGHT_PAIR_H
#define DIVE_FLIGHT_PAIR_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Small, source-compatible subset used by the local SelfPair.swift flow.
// Link this implementation OR idevice-ffi, never both. An error is opaque.
// The caller must release each output exactly once using its paired free.
typedef struct FlightPairHost FlightPairHost;
typedef struct FlightPairRecord FlightPairRecord;
typedef struct FlightPairError FlightPairError;

FlightPairError *pairable_host_prepare(
    const char *name, const char *model, bool same_device,
    FlightPairHost **out_host, char **out_service, uint8_t **out_txt,
    uintptr_t *out_len, void *reserved);

// The fd is borrowed. Only pass a same-phone socket while the owner is in
// iOS Settings. The original descriptor stays available to cancel via shutdown.
// All reserved pointers must be null. One attempt per host, on a worker thread.
FlightPairError *pairable_host_accept_fd(
    FlightPairHost *host, int32_t fd, void *reserved_cb, void *reserved_ctx,
    void *reserved_peer, FlightPairRecord **out_record);
FlightPairError *rp_pairing_file_to_bytes(
    const FlightPairRecord *record, uint8_t **out_bytes, uintptr_t *out_len);
void pairable_host_free(FlightPairHost *host);
void rp_pairing_file_free(FlightPairRecord *record);
void idevice_error_free(FlightPairError *error);
void idevice_string_free(char *string);
void idevice_data_free(uint8_t *bytes, uintptr_t len);

#ifdef __cplusplus
}
#endif
#endif
