//  SonoraKernel.h
//  C interface to the real-time DSP kernel.
//
//  Threading contract
//  ------------------
//  * sn_kernel_process() is called from the Core Audio I/O thread. It never allocates,
//    locks, performs I/O or calls into the Swift / Objective-C runtimes.
//  * Every other function is called from control threads. Parameters reach the audio
//    thread through a wait-free triple buffer; convolution engines and plugin chains
//    through atomic pointer hand-off.

#ifndef SONORA_KERNEL_H
#define SONORA_KERNEL_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SN_BANDS = 10,
    SN_MAX_SOURCES = 16,
    SN_MAX_CORRECTION = 32,
    SN_ANALYZER_RING = 65536
};

// MARK: - Filters

typedef enum {
    SN_FILTER_PEAKING = 0,
    SN_FILTER_LOW_SHELF = 1,
    SN_FILTER_HIGH_SHELF = 2,
    SN_FILTER_HIGH_PASS = 3,
    SN_FILTER_LOW_PASS = 4
} SNFilterType;

/// Normalised biquad coefficients (a0 == 1).
typedef struct { double b0, b1, b2, a1, a2; } SNBiquadCoeffs;

/// The one and only coefficient calculation in SONORA. The audio path and the response
/// graph both call this, so the curve on screen is the filter you hear.
SNBiquadCoeffs sn_biquad_design(SNFilterType type, double frequency, double gainDb, double q, double sampleRate);
/// |H(e^jw)| in dB, evaluated analytically from the coefficients.
double sn_biquad_magnitude_db(SNBiquadCoeffs c, double frequency, double sampleRate);
/// Highest centre frequency the kernel will use at a given sample rate.
double sn_max_filter_frequency(double sampleRate);

// MARK: - Parameters

typedef struct { float frequency, gainDb, q; int32_t enabled; } SNBandParams;

/// EQ + tone + dynamics. One instance for the main bus and one per application source.
typedef struct {
    int32_t eqEnabled;
    float eqPreampDb;
    SNBandParams bands[2][SN_BANDS];            // [channel][band]

    int32_t levelerEnabled; float levelerTargetDb, levelerSpeed, levelerMaxGainDb;
    int32_t bassEnabled;    float bassGainDb, bassFrequency;
    int32_t clarityEnabled; float clarityAmount;
    int32_t trebleEnabled;  float trebleGainDb, trebleFrequency;
    int32_t loudnessEnabled; float loudnessAmount, listeningAttenuationDb;
    int32_t voiceEnabled;   float voiceHighPassHz, voicePresenceDb;
    int32_t compressorEnabled;
    float compressorThresholdDb, compressorRatio, compressorAttackMs, compressorReleaseMs, compressorMakeupDb;
    int32_t nightEnabled;   float nightAmount;
} SNStripParams;

typedef enum {
    SN_ROUTE_MAIN = 0,       // through the main EQ and effects
    SN_ROUTE_OWN_STRIP = 1,  // through this source's own strip instead of the main one
    SN_ROUTE_DIRECT = 2      // skips EQ and effects; volume still applies
} SNRoute;

typedef struct { float gainDb; int32_t muted; int32_t route; } SNSourceParams;

typedef struct { int32_t type; float frequency, gainDb, q; } SNCorrectionFilter;

typedef struct {
    int32_t correctionEnabled; float correctionPreampDb; int32_t correctionCount;
    SNCorrectionFilter correction[SN_MAX_CORRECTION];

    float convolutionMix;                       // 0 dry ... 1 wet

    int32_t stereoEnabled; float midGainDb, sideGainDb, monoBassHz;
    int32_t spatialEnabled; int32_t speakerMode;
    float width, crossfeed, surround, ambience;

    int32_t mono; float balance; float channelGainDb[2]; int32_t monitor; // 0 stereo, 1 left, 2 right

    float masterGainDb; int32_t masterMuted;
    int32_t limiterEnabled; float limiterCeilingDb, limiterReleaseMs; int32_t truePeak;
} SNOutputParams;

typedef struct {
    int32_t bypass;                             // processing bypass (cross-faded)
    int32_t controlInterval;                    // frames between coefficient updates: 8...64
    SNStripParams main;
    SNSourceParams sources[SN_MAX_SOURCES];
    SNStripParams sourceStrips[SN_MAX_SOURCES];
    SNOutputParams output;
} SNParams;

/// Fills `p` with a neutral, unity-gain configuration (safety limiter on).
void sn_params_init(SNParams *p);
void sn_strip_init(SNStripParams *p);
void sn_strip_set_band(SNStripParams *p, int channel, int band, float frequency, float gainDb, float q, bool enabled);
void sn_params_set_source(SNParams *p, int index, float gainDb, bool muted, SNRoute route);
void sn_params_set_source_strip(SNParams *p, int index, const SNStripParams *strip);
void sn_output_set_correction(SNOutputParams *p, int index, SNFilterType type, float frequency, float gainDb, float q);
void sn_output_set_channel_gain(SNOutputParams *p, int channel, float gainDb);

// MARK: - Kernel

typedef struct SNKernel SNKernel;

/// One captured stereo source. NULL channel pointers are treated as silence.
typedef struct { const float *left, *right; int32_t stride; int32_t source; } SNSourceBuffer;

SNKernel *sn_kernel_create(void);
void sn_kernel_destroy(SNKernel *k);
/// Must not be called while the kernel is processing.
void sn_kernel_prepare(SNKernel *k, double sampleRate, int maxFrames);
void sn_kernel_set_params(SNKernel *k, const SNParams *p);
/// Outputs may alias nothing in the inputs. Any `frames` up to the prepared maximum.
void sn_kernel_process(SNKernel *k, const SNSourceBuffer *sources, int sourceCount, float *left, float *right, int frames);
/// Output gate used for click-free start/stop. Fades over ~15 ms.
void sn_kernel_set_gate(SNKernel *k, bool open);
bool sn_kernel_gate_settled(const SNKernel *k);
/// Jump every smoother to its target. Offline/test use, or before starting I/O.
void sn_kernel_snap(SNKernel *k);
double sn_kernel_sample_rate(const SNKernel *k);
int sn_kernel_latency_frames(const SNKernel *k);

/// Installs a stereo impulse response already converted to the kernel sample rate.
/// Pass NULL/0 to remove it. Swapped under a short fade. Returns false if it cannot be used.
bool sn_kernel_set_impulse(SNKernel *k, const float *left, const float *right, int frames);
bool sn_kernel_has_impulse(const SNKernel *k);

/// Optional insert (Audio Unit chain). `render` processes in place on the audio thread.
typedef void (*SNInsertRender)(void *context, float *left, float *right, int frames);
void sn_kernel_set_insert(SNKernel *k, SNInsertRender render, void *context);
/// True once the audio thread can no longer be using a previously installed insert.
bool sn_kernel_insert_settled(const SNKernel *k);

/// Frees objects the audio thread has finished with. Call periodically from a control thread.
void sn_kernel_collect(SNKernel *k);

// MARK: - Metering

typedef struct {
    float inputPeak[2], outputPeak[2];          // linear, peak since the last read
    float inputRMS[2], outputRMS[2];            // linear, 300 ms window
    float sourcePeak[SN_MAX_SOURCES];
    float compressorReductionDb, limiterReductionDb, levelerGainDb;
    float correlation;                          // -1 ... 1
    uint32_t clippedSamples;                    // output samples beyond 0 dBFS that had to be clamped
    uint32_t nonFiniteEvents;                   // times the safety net caught NaN/Inf
    uint64_t framesProcessed;
    uint64_t nonSilentFrames;                   // captured frames that contained signal
} SNMeters;

/// Reads the meters and resets peak values.
void sn_kernel_read_meters(SNKernel *k, SNMeters *out);
float sn_meters_source_peak(const SNMeters *m, int source);
uint64_t sn_kernel_non_silent_frames(const SNKernel *k);

/// Copies the most recent `frames` samples of the pre- or post-processing signal.
bool sn_kernel_copy_analyzer(const SNKernel *k, bool post, float *left, float *right, int frames);
void sn_kernel_set_analyzer_enabled(SNKernel *k, bool enabled);

#ifdef __cplusplus
}
#endif
#endif
