//  SonoraIO.cpp — runs on the HAL real-time thread. No allocation, locks, or Swift/ObjC.
#include "SonoraIO.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mach/mach_time.h>
#if defined(__x86_64__)
#include <immintrin.h>
#endif

struct SNIO {
    SNKernel *kernel;
    SNIOLayout layout{};
    double sampleRate = 48000, ticksToSeconds = 0, expected = -1;
    int settling = 0;                           // the clock may still be corrected right after a start
    static constexpr int kChunk = 512;
    float left[kChunk], right[kChunk];
    std::atomic<uint64_t> callbacks{0};
    std::atomic<uint32_t> gaps{0}, overruns{0};
    std::atomic<float> load{0}, peak{0}, span{0};
    std::atomic<int32_t> frames{0}, inputs{0}, tapChannels{0};
};

SNIO *sn_io_create(SNKernel *kernel) {
    auto *io = new SNIO(); io->kernel = kernel;
    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    io->ticksToSeconds = (double)tb.numer / (double)tb.denom * 1e-9;
    return io;
}
void sn_io_destroy(SNIO *io) { delete io; }
void sn_io_configure(SNIO *io, SNIOLayout layout, double sampleRate) { io->layout = layout; io->sampleRate = sampleRate; sn_io_clock_restarts(io); io->load = 0; io->peak = 0; io->span = 0; }
void sn_io_clock_restarts(SNIO *io) { io->expected = -1; io->settling = 50; }
void sn_io_layout_set_source(SNIOLayout *l, int tap, int source) { if (tap >= 0 && tap < SN_MAX_SOURCES) l->sourceForTap[tap] = source; }
uint64_t sn_io_callback_count(const SNIO *io) { return io->callbacks.load(std::memory_order_relaxed); }
void sn_io_read_stats(SNIO *io, SNIOStats *o) {
    o->callbacks = io->callbacks; o->discontinuities = io->gaps; o->overruns = io->overruns;
    o->load = io->load; o->peakLoad = io->peak.exchange(0);
    o->lastFrames = io->frames; o->inputBuffers = io->inputs; o->lastTapChannels = io->tapChannels; o->spanFrames = io->span;
}

OSStatus sn_io_proc(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *in, const AudioTimeStamp *inTime, AudioBufferList *out, const AudioTimeStamp *outTime, void *client) {
    auto *io = static_cast<SNIO *>(client);
    const uint64_t started = mach_absolute_time();
#if defined(__x86_64__)
    _mm_setcsr(_mm_getcsr() | 0x8040);              // flush denormals (arm64 handles them at full speed)
#endif
    if (!out || out->mNumberBuffers == 0) return noErr;
    const AudioBuffer &first = out->mBuffers[0];
    if (!first.mNumberChannels) return noErr;
    const int frames = (int)(first.mDataByteSize / (first.mNumberChannels * sizeof(float)));
    for (UInt32 b = 0; b < out->mNumberBuffers; ++b) if (out->mBuffers[b].mData) std::memset(out->mBuffers[b].mData, 0, out->mBuffers[b].mDataByteSize);
    if (frames <= 0) return noErr;

    const SNIOLayout &lay = io->layout;
    SNSourceBuffer sources[SN_MAX_SOURCES]; int count = 0;
    for (int t = 0; in && t < lay.tapCount && t < SN_MAX_SOURCES; ++t) {
        const auto index = (UInt32)(lay.firstTapBuffer + t);
        if (index >= in->mNumberBuffers) break;
        const AudioBuffer &b = in->mBuffers[index];
        const int ch = (int)b.mNumberChannels;
        if (!b.mData || ch < 1 || b.mDataByteSize < (UInt32)frames * (UInt32)ch * sizeof(float)) continue;
        const float *d = static_cast<const float *>(b.mData);
        sources[count++] = {d, ch > 1 ? d + 1 : d, ch, lay.sourceForTap[t]};
        if (t == 0) io->tapChannels.store(ch, std::memory_order_relaxed);
    }

    float *dst[2] = {nullptr, nullptr}; int stride[2] = {0, 0};
    for (int c = 0; c < 2; ++c) {
        const int b = lay.outputBuffer[c], ch = lay.outputChannel[c];
        if (b < 0 || (UInt32)b >= out->mNumberBuffers || ch < 0 || (UInt32)ch >= out->mBuffers[b].mNumberChannels || !out->mBuffers[b].mData) continue;
        dst[c] = static_cast<float *>(out->mBuffers[b].mData) + ch; stride[c] = (int)out->mBuffers[b].mNumberChannels;
    }

    for (int at = 0; at < frames; at += SNIO::kChunk) {
        const int n = std::min(SNIO::kChunk, frames - at);
        SNSourceBuffer now[SN_MAX_SOURCES];
        for (int i = 0; i < count; ++i) { now[i] = sources[i]; now[i].left += (size_t)at * (size_t)now[i].stride; now[i].right += (size_t)at * (size_t)now[i].stride; }
        sn_kernel_process(io->kernel, now, count, io->left, io->right, n);
        if (dst[0] && dst[1]) for (int i = 0; i < n; ++i) { dst[0][(at + i) * stride[0]] = io->left[i]; dst[1][(at + i) * stride[1]] = io->right[i]; }
        else if (dst[0]) for (int i = 0; i < n; ++i) dst[0][(at + i) * stride[0]] = 0.5f * (io->left[i] + io->right[i]);
    }

    if (outTime && (outTime->mFlags & kAudioTimeStampSampleTimeValid)) {
        if (io->settling > 0) --io->settling;
        else if (io->expected >= 0 && std::fabs(outTime->mSampleTime - io->expected) > 1) io->gaps.fetch_add(1, std::memory_order_relaxed);
        io->expected = outTime->mSampleTime + frames;
    }
    if (inTime && outTime && (inTime->mFlags & outTime->mFlags & kAudioTimeStampHostTimeValid)) io->span.store((float)((double)(int64_t)(outTime->mHostTime - inTime->mHostTime) * io->ticksToSeconds * io->sampleRate), std::memory_order_relaxed);
    const float used = (float)((double)(mach_absolute_time() - started) * io->ticksToSeconds * io->sampleRate / frames);
    io->load.store(io->load.load(std::memory_order_relaxed) * 0.95f + used * 0.05f, std::memory_order_relaxed);
    if (used > io->peak.load(std::memory_order_relaxed)) io->peak.store(used, std::memory_order_relaxed);
    if (used > 1) io->overruns.fetch_add(1, std::memory_order_relaxed);
    io->frames.store(frames, std::memory_order_relaxed); io->inputs.store(in ? (int32_t)in->mNumberBuffers : 0, std::memory_order_relaxed);
    io->callbacks.fetch_add(1, std::memory_order_release);
    return noErr;
}
