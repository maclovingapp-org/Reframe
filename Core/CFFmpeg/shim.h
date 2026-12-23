#ifndef REFRAME_CFFMPEG_SHIM_H
#define REFRAME_CFFMPEG_SHIM_H

#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavcodec/bsf.h>
#include <libavutil/avutil.h>
#include <libavutil/display.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libavutil/mastering_display_metadata.h>
#include <libavutil/channel_layout.h>
#include <libavutil/mathematics.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

// Function-like macros are not importable into Swift; expose them as inline functions.
static inline int rf_error_eagain(void) { return AVERROR(EAGAIN); }
static inline int rf_error_eof(void) { return AVERROR_EOF; }
static inline int rf_error_enomem(void) { return AVERROR(ENOMEM); }
static inline int rf_error_einval(void) { return AVERROR(EINVAL); }
static inline int64_t rf_nopts_value(void) { return AV_NOPTS_VALUE; }
static inline AVRational rf_time_base_q(void) { return AV_TIME_BASE_Q; }

static inline void rf_error_string(int err, char *buf, size_t size) {
    av_strerror(err, buf, size);
}

// Interrupt callback driven by an atomic flag, so a blocking demux/mux call can be
// cancelled from another thread. (C11 _Atomic types don't import into Swift.)
static inline int rf_interrupt_callback(void *opaque) {
    return opaque ? __atomic_load_n((int *)opaque, __ATOMIC_SEQ_CST) : 0;
}
static inline void rf_install_interrupt(AVFormatContext *ctx, int *flag) {
    ctx->interrupt_callback.callback = rf_interrupt_callback;
    ctx->interrupt_callback.opaque = flag;
}
static inline int *rf_atomic_flag_create(void) { return av_mallocz(sizeof(int)); }
static inline void rf_atomic_flag_set(int *flag, int value) { __atomic_store_n(flag, value, __ATOMIC_SEQ_CST); }

// AVFrame/AVPacket fixed-size arrays import as tuples; index them from C instead.
static inline uint8_t *rf_frame_data(const AVFrame *f, int plane) { return f->data[plane]; }
static inline int rf_frame_linesize(const AVFrame *f, int plane) { return f->linesize[plane]; }

#endif
