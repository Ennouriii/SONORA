//  SawToneKernel.h
//  C interface to the real-time DSP kernel.
//
//  Threading contract
//  ------------------
//  * st_kernel_process() is called from the Core Audio I/O thread. It never allocates,
//    locks, performs I/O or calls into the Swift / Objective-C runtimes.
//  * Every other function is called from control threads. Parameters reach the audio
//    thread through a wait-free triple buffer; convolution engines and plugin chains
//    through atomic pointer hand-off.

#ifndef SAWTONE_KERNEL_H
#define SAWTONE_KERNEL_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    ST_BANDS = 10,
    ST_MAX_SOURCES = 16,
    ST_MAX_CORRECTION = 32,
    ST_ANALYZER_RING = 65536
};

// MARK: - Filters

typedef enum {
    ST_FILTER_PEAKING = 0,
    ST_FILTER_LOW_SHELF = 1,
    ST_FILTER_HIGH_SHELF = 2,
    ST_FILTER_HIGH_PASS = 3,
    ST_FILTER_LOW_PASS = 4
} STFilterType;

/// Normalised biquad coefficients (a0 == 1).
typedef struct { double b0, b1, b2, a1, a2; } STBiquadCoeffs;

/// The one and only coefficient calculation in SawTone. The audio path and the response
/// graph both call this, so the curve on screen is the filter you hear.
STBiquadCoeffs st_biquad_design(STFilterType type, double frequency, double gainDb, double q, double sampleRate);
/// |H(e^jw)| in dB, evaluated analytically from the coefficients.
double st_biquad_magnitude_db(STBiquadCoeffs c, double frequency, double sampleRate);
/// Highest centre frequency the kernel will use at a given sample rate.
double st_max_filter_frequency(double sampleRate);

// MARK: - Parameters

typedef struct { float frequency, gainDb, q; int32_t enabled; } STBandParams;

/// EQ + tone + dynamics. One instance for the main bus and one per application source.
typedef struct {
    int32_t eqEnabled;
    float eqPreampDb;
    STBandParams bands[2][ST_BANDS];            // [channel][band]

    int32_t levelerEnabled; float levelerTargetDb, levelerSpeed, levelerMaxGainDb;
    int32_t bassEnabled;    float bassGainDb, bassFrequency;
    int32_t clarityEnabled; float clarityAmount;
    int32_t trebleEnabled;  float trebleGainDb, trebleFrequency;
    int32_t loudnessEnabled; float loudnessAmount, listeningAttenuationDb;
    int32_t voiceEnabled;   float voiceHighPassHz, voicePresenceDb;
    int32_t compressorEnabled;
    float compressorThresholdDb, compressorRatio, compressorAttackMs, compressorReleaseMs, compressorMakeupDb;
    int32_t nightEnabled;   float nightAmount;
} STStripParams;

typedef enum {
    ST_ROUTE_MAIN = 0,       // through the main EQ and effects
    ST_ROUTE_OWN_STRIP = 1,  // through this source's own strip instead of the main one
    ST_ROUTE_DIRECT = 2      // skips EQ and effects; volume still applies
} STRoute;

typedef struct { float gainDb; int32_t muted; int32_t route; } STSourceParams;

typedef struct { int32_t type; float frequency, gainDb, q; } STCorrectionFilter;

typedef struct {
    int32_t correctionEnabled; float correctionPreampDb; int32_t correctionCount;
    STCorrectionFilter correction[ST_MAX_CORRECTION];

    float convolutionMix;                       // 0 dry ... 1 wet

    int32_t stereoEnabled; float midGainDb, sideGainDb, monoBassHz;
    int32_t spatialEnabled; int32_t speakerMode;
    float width, crossfeed, surround, ambience;

    int32_t mono; float balance; float channelGainDb[2]; int32_t monitor; // 0 stereo, 1 left, 2 right

    float masterGainDb; int32_t masterMuted;
    int32_t limiterEnabled; float limiterCeilingDb, limiterReleaseMs; int32_t truePeak;
} STOutputParams;

typedef struct {
    int32_t bypass;                             // processing bypass (cross-faded)
    int32_t controlInterval;                    // frames between coefficient updates: 8...64
    STStripParams main;
    STSourceParams sources[ST_MAX_SOURCES];
    STStripParams sourceStrips[ST_MAX_SOURCES];
    STOutputParams output;
} STParams;

/// Fills `p` with a neutral, unity-gain configuration (safety limiter on).
void st_params_init(STParams *p);
void st_strip_init(STStripParams *p);
void st_strip_set_band(STStripParams *p, int channel, int band, float frequency, float gainDb, float q, bool enabled);
void st_params_set_source(STParams *p, int index, float gainDb, bool muted, STRoute route);
void st_params_set_source_strip(STParams *p, int index, const STStripParams *strip);
void st_output_set_correction(STOutputParams *p, int index, STFilterType type, float frequency, float gainDb, float q);
void st_output_set_channel_gain(STOutputParams *p, int channel, float gainDb);

// MARK: - Kernel

typedef struct STKernel STKernel;

/// One captured stereo source. NULL channel pointers are treated as silence.
typedef struct { const float *left, *right; int32_t stride; int32_t source; } STSourceBuffer;

STKernel *st_kernel_create(void);
void st_kernel_destroy(STKernel *k);
/// Must not be called while the kernel is processing.
void st_kernel_prepare(STKernel *k, double sampleRate, int maxFrames);
void st_kernel_set_params(STKernel *k, const STParams *p);
/// Outputs may alias nothing in the inputs. Any `frames` up to the prepared maximum.
void st_kernel_process(STKernel *k, const STSourceBuffer *sources, int sourceCount, float *left, float *right, int frames);
/// Output gate used for click-free start/stop. Fades over ~15 ms.
void st_kernel_set_gate(STKernel *k, bool open);
bool st_kernel_gate_settled(const STKernel *k);
/// Jump every smoother to its target. Offline/test use, or before starting I/O.
void st_kernel_snap(STKernel *k);
double st_kernel_sample_rate(const STKernel *k);
int st_kernel_latency_frames(const STKernel *k);

/// Installs a stereo impulse response already converted to the kernel sample rate.
/// Pass NULL/0 to remove it. Swapped under a short fade. Returns false if it cannot be used.
bool st_kernel_set_impulse(STKernel *k, const float *left, const float *right, int frames);
bool st_kernel_has_impulse(const STKernel *k);

/// Optional insert (Audio Unit chain). `render` processes in place on the audio thread.
typedef void (*STInsertRender)(void *context, float *left, float *right, int frames);
void st_kernel_set_insert(STKernel *k, STInsertRender render, void *context);
/// True once the audio thread can no longer be using a previously installed insert.
bool st_kernel_insert_settled(const STKernel *k);

/// Frees objects the audio thread has finished with. Call periodically from a control thread.
void st_kernel_collect(STKernel *k);

// MARK: - Metering

typedef struct {
    float inputPeak[2], outputPeak[2];          // linear, peak since the last read
    float inputRMS[2], outputRMS[2];            // linear, 300 ms window
    float sourcePeak[ST_MAX_SOURCES];
    float compressorReductionDb, limiterReductionDb, levelerGainDb;
    float correlation;                          // -1 ... 1
    uint32_t clippedSamples;                    // output samples beyond 0 dBFS that had to be clamped
    uint32_t nonFiniteEvents;                   // times the safety net caught NaN/Inf
    uint64_t framesProcessed;
    uint64_t nonSilentFrames;                   // captured frames that contained signal
} STMeters;

/// Reads the meters and resets peak values.
void st_kernel_read_meters(STKernel *k, STMeters *out);
float st_meters_source_peak(const STMeters *m, int source);
uint64_t st_kernel_non_silent_frames(const STKernel *k);

/// Copies the most recent `frames` samples of the pre- or post-processing signal.
bool st_kernel_copy_analyzer(const STKernel *k, bool post, float *left, float *right, int frames);
void st_kernel_set_analyzer_enabled(STKernel *k, bool enabled);

#ifdef __cplusplus
}
#endif
#endif
