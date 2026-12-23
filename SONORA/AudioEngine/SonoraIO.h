//  SonoraIO.h — the HAL I/O callback that connects an aggregate device to the kernel.
#ifndef SONORA_IO_H
#define SONORA_IO_H

#include <CoreAudio/CoreAudio.h>
#include "SonoraKernel.h"

#ifdef __cplusplus
extern "C" {
#endif

/// Where taps and output channels sit inside the aggregate's buffer lists. Immutable while I/O runs.
typedef struct {
    int32_t tapCount;
    int32_t firstTapBuffer;                     // tap streams follow the sub-devices' own inputs
    int32_t sourceForTap[SN_MAX_SOURCES];
    int32_t outputBuffer[2], outputChannel[2];  // -1: channel not available (mono device)
} SNIOLayout;

typedef struct {
    uint64_t callbacks;
    uint32_t discontinuities;                   // gaps in the device's sample clock
    uint32_t overruns;                          // callbacks that used more than their time slice
    float load, peakLoad;                       // fraction of the buffer period, average / peak since last read
    int32_t lastFrames, inputBuffers, lastTapChannels;
    float spanFrames;                           // from the time a sample was captured to the time it plays, as scheduled by macOS
} SNIOStats;

typedef struct SNIO SNIO;
#pragma clang assume_nonnull begin
SNIO *sn_io_create(SNKernel *kernel);
void sn_io_destroy(SNIO *io);
/// Only while I/O is stopped.
void sn_io_configure(SNIO *io, SNIOLayout layout, double sampleRate);
/// The device's sample clock starts anew: do not count that as a gap. Only while I/O is stopped.
void sn_io_clock_restarts(SNIO *io);
void sn_io_layout_set_source(SNIOLayout *layout, int tap, int source);
void sn_io_read_stats(SNIO *io, SNIOStats *out);
uint64_t sn_io_callback_count(const SNIO *io);

OSStatus sn_io_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                    AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);
#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif
#endif
