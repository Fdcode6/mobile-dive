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
// closing that device. One lookup at a time. Inputs may run on another thread
// meanwhile. Return buffers use rr_string_free.
// Only process identity is returned, never screen contents.
FlightContext *flight_context_new(void);
void flight_context_close(FlightContext *, RRDevice *, uint32_t timeout_ms);
void flight_context_free(FlightContext *);
char *flight_context_read(FlightContext *, RRDevice *, uint32_t timeout_ms);

// Which of the phone's own screens is lit, its size and how it is turned. Safe
// beside inputs. Notes a fold, so the next touch goes to the lit screen.
char *flight_screen_read(RRDevice *, uint32_t timeout_ms);

// Open the touch and key channels before the first action. Sends no input.
bool flight_warm(RRDevice *);
bool flight_refresh_touch(RRDevice *);

// App names, read once per session and matched here. Safe beside inputs. Free
// after the last lookup has returned.
typedef struct FlightNames FlightNames;
FlightNames *flight_names_new(void);
void flight_names_free(FlightNames *);
bool flight_names_load(FlightNames *, RRDevice *);
char *flight_names_labels(FlightNames *, RRDevice *);
char *flight_resolve_application(FlightNames *, RRDevice *, const char *name);

// Bring the app a process belongs to back to the front, or the Home Screen if
// that is what it was. Its identity stays here. Null, and no input, when it
// can't tell.
char *flight_bring_back(FlightNames *, RRDevice *, int32_t pid);
char *flight_foreground_label(FlightNames *, RRDevice *, int32_t pid);

// Put UTF-8 text onto the phone's general pasteboard without sending Command-V.
// Return buffer uses rr_string_free.
char *flight_clipboard_copy(RRDevice *, const char *text);

// Open a validated URL (https/http, shortcuts, maps, mailto) via CoreDevice launchapplication.
// Return buffer uses rr_string_free.
char *flight_open_url(RRDevice *, const char *url);
#ifdef __cplusplus
}
#endif
#endif
