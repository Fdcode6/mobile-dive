#include "Pair.h"
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
typedef struct RRDevice RRDevice;
#include "Image.h"
RRDevice *rr_device_open(const char *, uint16_t, const uint8_t *, size_t, char **);
void rr_device_close(RRDevice *);
void rr_device_bare_inputs(RRDevice *,bool);
void rr_device_stop_at(RRDevice *, const uint8_t *);
void rr_flag_raise(uint8_t *);
char *rr_device_tap(RRDevice *,double,double);
void rr_string_free(char *);
#include "Context.h"
#include "SoloAudio.h"
char *flight_resolve_application(RRDevice *, const char *);
char *rr_device_swipe(RRDevice *,double,double,double,double,uint32_t);
char *rr_device_type(RRDevice *,const char *);
char *rr_device_button(RRDevice *,const char *);
char *rr_device_activate(RRDevice *,const char *);
