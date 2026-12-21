#ifndef DIVE_FLIGHT_IMAGE_H
#define DIVE_FLIGHT_IMAGE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct RRDevice RRDevice;
// Use the existing paired device serially. No service connection is opened
// outside that device. Zero always means stop, including on an unknown result.
// Probe: 0 interrupted or unknown, 1 controls advertised, 2 confirmed absent,
// 3 installed but services missing, 4 cryptex inventory unavailable or invalid,
// 5 legacy mounter missing, 6 legacy inventory failed or ambiguous, 7 partial
// services, 8 Developer Mode disabled, 9 Developer Mode query failed.
// Only 2 can trigger the installation offer. Every write rechecks inventory.
int32_t flight_image_probe(RRDevice *device);
// Optional read-only cryptex diagnostic. 1 installed, 2 absent, 0 unknown.
// Never authorize an installation using only this result.
int32_t flight_image_installed(RRDevice *device);
// Prepare one Apple request for an absent image. Return 1 on success.
// The caller owns the sensitive result and must free it once with its length.
int32_t flight_image_request(RRDevice *device, const char *directory,
                             uint8_t **out, size_t *len);
void flight_image_free(uint8_t *bytes, size_t len);
// Only submit the ticket returned by Apple. 1 installed and confirmed,
// 2 already present, 0 unknown, negative stage if unsuccessful. Always reopen before using new services.
int32_t flight_image_install(RRDevice *device, const char *directory,
                             const uint8_t *ticket, size_t len);
#ifdef __cplusplus
}
#endif
#endif
