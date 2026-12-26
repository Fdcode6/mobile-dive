#include "Pair.h"
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
typedef struct RRDevice RRDevice;
#include "Reach.h"
#include "Image.h"
void rr_device_close(RRDevice *);
void rr_device_bare_inputs(RRDevice *,bool);
void rr_device_stop_at(RRDevice *, const uint8_t *);
void rr_flag_raise(uint8_t *);
char *rr_device_tap(RRDevice *,double,double);
char *rr_device_hold(RRDevice *,double,double,uint32_t);
void rr_string_free(char *);
#include "Context.h"
#include "SoloAudio.h"
char *rr_device_swipe(RRDevice *,double,double,double,double,uint32_t);
char *rr_device_pinch(RRDevice *,double,double,double,double,uint32_t);
char *rr_device_type(RRDevice *,const char *);
char *rr_device_type_layout(RRDevice *,const uint16_t *,size_t);
char *rr_device_paste(RRDevice *,const char *);
char *rr_device_button(RRDevice *,const char *);
char *rr_device_activate(RRDevice *,const char *);
