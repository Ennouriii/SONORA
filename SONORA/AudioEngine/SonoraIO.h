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
    float spanMin, spanMax;                     // since the last read; 0 when nothing ran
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
/// Counts callbacks that had new audio to play, so it stands still when either side of the engine stalls.
uint64_t sn_io_callback_count(const SNIO *io);
float sn_io_span(const SNIO *io);
/// Gaps and overruns since the engine was created.
uint32_t sn_io_faults(const SNIO *io);
/// Sum of the squares of everything received, as (left + right) / 2. Only ever grows.
double sn_io_energy(const SNIO *io);

OSStatus sn_io_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                    AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);

// The split route: one device only captures the taps, and the output device plays from a ring between the two.
OSStatus sn_io_capture_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                            AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);
OSStatus sn_io_play_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                         AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);

/// The same sum for the first tap of any other device. See SoundGuard.swift.
typedef struct SNMeter SNMeter;
SNMeter *sn_meter_create(int buffer);
void sn_meter_destroy(SNMeter *meter);
double sn_meter_energy(const SNMeter *meter);
OSStatus sn_meter_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                       AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);

/// Keeps the first channel of up to four taps in memory, for the latency test. Nothing is written to disk.
typedef struct SNRecorder SNRecorder;
SNRecorder *sn_recorder_create(int firstBuffer, int tracks, int capacity);
void sn_recorder_destroy(SNRecorder *recorder);
/// Starts over with the next callback. sn_recorder_frames returns 0 until then.
void sn_recorder_rewind(SNRecorder *recorder);
int sn_recorder_frames(const SNRecorder *recorder);
const float *sn_recorder_track(const SNRecorder *recorder, int track);
OSStatus sn_recorder_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                          AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);
#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif
#endif
