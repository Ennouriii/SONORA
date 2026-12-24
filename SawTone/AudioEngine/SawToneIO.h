//  SawToneIO.h — the HAL I/O callback that connects an aggregate device to the kernel.
#ifndef SAWTONE_IO_H
#define SAWTONE_IO_H

#include <CoreAudio/CoreAudio.h>
#include "SawToneKernel.h"

#ifdef __cplusplus
extern "C" {
#endif

/// Where taps and output channels sit inside the aggregate's buffer lists. Immutable while I/O runs.
typedef struct {
    int32_t tapCount;
    int32_t firstTapBuffer;                     // tap streams follow the sub-devices' own inputs
    int32_t sourceForTap[ST_MAX_SOURCES];
    int32_t outputBuffer[2], outputChannel[2];  // -1: channel not available (mono device)
} STIOLayout;

typedef struct {
    uint64_t callbacks;
    uint32_t discontinuities;                   // gaps in the device's sample clock
    uint32_t overruns;                          // callbacks that used more than their time slice
    float load, peakLoad;                       // fraction of the buffer period, average / peak since last read
    int32_t lastFrames, inputBuffers, lastTapChannels;
    float spanFrames;                           // from the time a sample was captured to the time it plays, as scheduled by macOS
    float spanMin, spanMax;                     // since the last read; 0 when nothing ran
} STIOStats;

typedef struct STIO STIO;
#pragma clang assume_nonnull begin
STIO *st_io_create(STKernel *kernel);
void st_io_destroy(STIO *io);
/// Only while I/O is stopped.
void st_io_configure(STIO *io, STIOLayout layout, double sampleRate);
/// The device's sample clock starts anew: do not count that as a gap. Only while I/O is stopped.
void st_io_clock_restarts(STIO *io);
void st_io_layout_set_source(STIOLayout *layout, int tap, int source);
void st_io_read_stats(STIO *io, STIOStats *out);
/// Counts callbacks that had new audio to play, so it stands still when either side of the engine stalls.
uint64_t st_io_callback_count(const STIO *io);
float st_io_span(const STIO *io);
/// Gaps and overruns since the engine was created.
uint32_t st_io_faults(const STIO *io);
/// Sum of the squares of everything received, as (left + right) / 2. Only ever grows.
double st_io_energy(const STIO *io);
/// Short holes of perfect silence cut into the sound received. Music has none, a damaged tap has one in every buffer.
uint32_t st_io_holes(const STIO *io);
/// The latest `frames` received, as (left + right) / 2. False until there are that many. Up to 32768.
bool st_io_copy_received(const STIO *io, float *to, int frames);

OSStatus st_io_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                    AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);

// The split route: one device only captures the taps, and the output device plays from a ring between the two.
OSStatus st_io_capture_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                            AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);
OSStatus st_io_play_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                         AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);

/// The same for the first tap of any other device. See SoundGuard.swift.
typedef struct STMeter STMeter;
STMeter *st_meter_create(int buffer);
void st_meter_destroy(STMeter *meter);
double st_meter_energy(const STMeter *meter);
uint32_t st_meter_holes(const STMeter *meter);
bool st_meter_copy_received(const STMeter *meter, float *to, int frames);
OSStatus st_meter_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                       AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);

/// Keeps the first channel of up to four taps in memory, for the latency test. Nothing is written to disk.
typedef struct STRecorder STRecorder;
STRecorder *st_recorder_create(int firstBuffer, int tracks, int capacity);
void st_recorder_destroy(STRecorder *recorder);
/// Starts over with the next callback. st_recorder_frames returns 0 until then.
void st_recorder_rewind(STRecorder *recorder);
int st_recorder_frames(const STRecorder *recorder);
const float *st_recorder_track(const STRecorder *recorder, int track);
OSStatus st_recorder_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                          AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable client);
#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif
#endif
