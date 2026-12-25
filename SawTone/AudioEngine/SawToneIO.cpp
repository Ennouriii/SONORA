//  SawToneIO.cpp — runs on the HAL real-time thread. No allocation, locks, or Swift/ObjC.
#include "SawToneIO.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mach/mach_time.h>
#include <vector>
#if defined(__x86_64__)
#include <immintrin.h>
#endif

namespace {
/// Finds silence that is cut into running sound: 8 to 8192 exact zeros, with sound that neither fades out nor in around them.
struct HoleFinder {
    float last = 0, before = 0, level = 0; int zeros = 0;
    uint32_t add(const STSourceBuffer &s, int frames) {
        uint32_t found = 0;
        for (int i = 0; i < frames; ++i) {
            const float v = std::max(std::fabs(s.left[i * s.stride]), std::fabs(s.right[i * s.stride]));
            if (v == 0) { if (zeros++ == 0) before = last; if (zeros > 8192) zeros = 8193; continue; }
            level = std::max(v, level * 0.99995f);
            if (zeros >= 8 && zeros <= 8192) { const float edge = std::max(0.1f * level, 1e-4f); if (before > edge && v > edge) ++found; }
            zeros = 0; last = v;
        }
        return found;
    }
};
/// The last second or so of what was received. Overwritten all the time, and never leaves the app's memory.
struct Tape {
    static constexpr uint64_t kFrames = 65536, kMask = kFrames - 1;
    std::vector<float> data = std::vector<float>(kFrames);
    std::atomic<uint64_t> written{0};
    bool copy(float *to, int n) const {
        const uint64_t w = written.load(std::memory_order_acquire);
        if (n <= 0 || n > (int)(kFrames / 2) || w < (uint64_t)n) return false;
        for (int i = 0; i < n; ++i) to[i] = data[(w - (uint64_t)n + (uint64_t)i) & kMask];
        return true;
    }
};
/// Audio on its way from the capture callback to the playback callback of the split route.
struct Bridge {
    static constexpr uint64_t kFrames = 8192, kMask = kFrames - 1;
    static constexpr int kMargin = 16;          // more than one buffer in reserve
    static constexpr int kStep = 32;            // how much the reserve grows, on top of what was missing, when it was too small
    std::vector<float> data = std::vector<float>((size_t)kFrames * ST_MAX_SOURCES * 2);
    std::atomic<uint64_t> written{0};
    std::atomic<uint32_t> version{0};           // seqlock around the two values below
    std::atomic<uint64_t> stampFrame{0}, stampHost{0};
    double expected = -1; int settling = 50;    // capture side only
    uint64_t read = 0, seen = 0;                // playback side only
    bool primed = false, missed = false;
    float *tap(int t) { return data.data() + (size_t)t * kFrames * 2; }
    void reset() { written = 0; stampFrame = 0; stampHost = 0; expected = -1; settling = 50; read = 0; seen = 0; primed = false; missed = false; }
};
} // namespace

struct STIO {
    STKernel *kernel;
    STIOLayout layout{};
    double sampleRate = 48000, ticksToSeconds = 0, expected = -1;
    int settling = 0;                           // the clock may still be corrected right after a start
    static constexpr int kChunk = 512;
    float left[kChunk], right[kChunk];
    Bridge bridge;
    std::atomic<uint64_t> callbacks{0};
    std::atomic<uint32_t> gaps{0}, overruns{0};
    std::atomic<float> load{0}, peak{0}, span{0}, spanMin{0}, spanMax{0};
    std::atomic<int32_t> frames{0}, inputs{0}, tapChannels{0};
    std::atomic<double> energy{0};
    std::atomic<uint32_t> holes{0};
    HoleFinder finders[ST_MAX_SOURCES];
    Tape tape;
};

STIO *st_io_create(STKernel *kernel) {
    auto *io = new STIO(); io->kernel = kernel;
    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    io->ticksToSeconds = (double)tb.numer / (double)tb.denom * 1e-9;
    return io;
}
void st_io_destroy(STIO *io) { delete io; }
void st_io_configure(STIO *io, STIOLayout layout, double sampleRate) { io->layout = layout; io->sampleRate = sampleRate; st_io_clock_restarts(io); io->load = 0; io->peak = 0; io->span = 0; io->spanMin = 0; io->spanMax = 0; }
void st_io_clock_restarts(STIO *io) { io->expected = -1; io->settling = 50; io->bridge.reset(); for (auto &f : io->finders) f = HoleFinder(); }
void st_io_layout_set_source(STIOLayout *l, int tap, int source) { if (tap >= 0 && tap < ST_MAX_SOURCES) l->sourceForTap[tap] = source; }
uint64_t st_io_callback_count(const STIO *io) { return io->callbacks.load(std::memory_order_relaxed); }
float st_io_span(const STIO *io) { return io->span.load(std::memory_order_relaxed); }
uint32_t st_io_faults(const STIO *io) { return io->gaps.load(std::memory_order_relaxed) + io->overruns.load(std::memory_order_relaxed); }
double st_io_energy(const STIO *io) { return io->energy.load(std::memory_order_relaxed); }
uint32_t st_io_holes(const STIO *io) { return io->holes.load(std::memory_order_relaxed); }
bool st_io_copy_received(const STIO *io, float *to, int n) { return io->tape.copy(to, n); }
void st_io_read_stats(STIO *io, STIOStats *o) {
    o->callbacks = io->callbacks; o->discontinuities = io->gaps; o->overruns = io->overruns;
    o->load = io->load; o->peakLoad = io->peak.exchange(0);
    o->lastFrames = io->frames; o->inputBuffers = io->inputs; o->lastTapChannels = io->tapChannels; o->spanFrames = io->span;
    o->spanMin = io->spanMin.exchange(0); o->spanMax = io->spanMax.exchange(0);
}

namespace {

void flushDenormals() {
#if defined(__x86_64__)
    _mm_setcsr(_mm_getcsr() | 0x8040);          // arm64 handles them at full speed
#endif
}

/// Clears the output and returns its length in frames.
int clear(AudioBufferList *out) {
    if (!out || out->mNumberBuffers == 0) return 0;
    const AudioBuffer &first = out->mBuffers[0];
    if (!first.mNumberChannels) return 0;
    for (UInt32 b = 0; b < out->mNumberBuffers; ++b) if (out->mBuffers[b].mData) std::memset(out->mBuffers[b].mData, 0, out->mBuffers[b].mDataByteSize);
    return (int)(first.mDataByteSize / (first.mNumberChannels * sizeof(float)));
}

/// Collects the tap buffers that hold at least one frame, `frames` being the shortest of them (or the wanted length).
int collect(STIO *io, const AudioBufferList *in, int frames, STSourceBuffer *sources) {
    const STIOLayout &lay = io->layout; int count = 0;
    for (int t = 0; in && t < lay.tapCount && t < ST_MAX_SOURCES; ++t) {
        const auto index = (UInt32)(lay.firstTapBuffer + t);
        if (index >= in->mNumberBuffers) break;
        const AudioBuffer &b = in->mBuffers[index];
        const int ch = (int)b.mNumberChannels;
        if (!b.mData || ch < 1 || b.mDataByteSize < (UInt32)frames * (UInt32)ch * sizeof(float)) continue;
        const float *d = static_cast<const float *>(b.mData);
        sources[count++] = {d, ch > 1 ? d + 1 : d, ch, lay.sourceForTap[t]};
        if (t == 0) io->tapChannels.store(ch, std::memory_order_relaxed);
    }
    return count;
}

/// Energy of all sources together, and the holes in them. There is one writer, so load and store are enough.
void meter(std::atomic<double> &total, std::atomic<uint32_t> &holes, HoleFinder *finders, Tape &tape, const STSourceBuffer *sources, int count, int frames) {
    uint32_t found = 0;
    for (int s = 0; s < count; ++s) found += finders[s].add(sources[s], frames);
    if (found) holes.store(holes.load(std::memory_order_relaxed) + found, std::memory_order_relaxed);
    double sum = 0; const uint64_t w = tape.written.load(std::memory_order_relaxed);
    for (int i = 0; i < frames; ++i) {
        float mid = 0;
        for (int s = 0; s < count; ++s) mid += sources[s].left[i * sources[s].stride] + sources[s].right[i * sources[s].stride];
        tape.data[(w + (uint64_t)i) & Tape::kMask] = 0.5f * mid; sum += (double)(0.25f * mid * mid);
    }
    tape.written.store(w + (uint64_t)frames, std::memory_order_release);
    total.store(total.load(std::memory_order_relaxed) + sum, std::memory_order_relaxed);
}

struct Outputs {
    float *to[2] = {nullptr, nullptr}; int stride[2] = {0, 0};
    Outputs(const STIOLayout &lay, AudioBufferList *out) {
        for (int c = 0; c < 2; ++c) {
            const int b = lay.outputBuffer[c], ch = lay.outputChannel[c];
            if (b < 0 || (UInt32)b >= out->mNumberBuffers || ch < 0 || (UInt32)ch >= out->mBuffers[b].mNumberChannels || !out->mBuffers[b].mData) continue;
            to[c] = static_cast<float *>(out->mBuffers[b].mData) + ch; stride[c] = (int)out->mBuffers[b].mNumberChannels;
        }
    }
};

/// Runs the kernel over `frames` frames and writes them from output frame `start` on.
void render(STIO *io, const STSourceBuffer *sources, int count, const Outputs &out, int start, int frames) {
    for (int at = 0; at < frames; at += STIO::kChunk) {
        const int n = std::min(STIO::kChunk, frames - at), o = start + at;
        STSourceBuffer now[ST_MAX_SOURCES];
        for (int i = 0; i < count; ++i) { now[i] = sources[i]; now[i].left += (size_t)at * (size_t)now[i].stride; now[i].right += (size_t)at * (size_t)now[i].stride; }
        st_kernel_process(io->kernel, now, count, io->left, io->right, n);
        if (out.to[0] && out.to[1]) for (int i = 0; i < n; ++i) { out.to[0][(o + i) * out.stride[0]] = io->left[i]; out.to[1][(o + i) * out.stride[1]] = io->right[i]; }
        else if (out.to[0]) for (int i = 0; i < n; ++i) out.to[0][(o + i) * out.stride[0]] = 0.5f * (io->left[i] + io->right[i]);
    }
}

void noteSpan(STIO *io, double seconds) {
    const float f = (float)(seconds * io->sampleRate), low = io->spanMin.load(std::memory_order_relaxed), high = io->spanMax.load(std::memory_order_relaxed);
    io->span.store(f, std::memory_order_relaxed);
    if (io->settling > 0 || f <= 0) return;
    if (low == 0 || f < low) io->spanMin.store(f, std::memory_order_relaxed);
    if (f > high) io->spanMax.store(f, std::memory_order_relaxed);
}

/// Gaps in the device's own timeline, and time used.
void finish(STIO *io, uint64_t started, const AudioTimeStamp *outTime, int frames, UInt32 inputs, bool progressed) {
    if (outTime && (outTime->mFlags & kAudioTimeStampSampleTimeValid)) {
        if (io->settling > 0) --io->settling;
        else if (io->expected >= 0 && std::fabs(outTime->mSampleTime - io->expected) > 1) io->gaps.fetch_add(1, std::memory_order_relaxed);
        io->expected = outTime->mSampleTime + frames;
    }
    const float used = (float)((double)(mach_absolute_time() - started) * io->ticksToSeconds * io->sampleRate / frames);
    io->load.store(io->load.load(std::memory_order_relaxed) * 0.95f + used * 0.05f, std::memory_order_relaxed);
    if (used > io->peak.load(std::memory_order_relaxed)) io->peak.store(used, std::memory_order_relaxed);
    if (used > 1) io->overruns.fetch_add(1, std::memory_order_relaxed);
    io->frames.store(frames, std::memory_order_relaxed); io->inputs.store((int32_t)inputs, std::memory_order_relaxed);
    if (progressed) io->callbacks.fetch_add(1, std::memory_order_release);
}

} // namespace

OSStatus st_io_proc(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *in, const AudioTimeStamp *inTime, AudioBufferList *out, const AudioTimeStamp *outTime, void *client) {
    auto *io = static_cast<STIO *>(client);
    const uint64_t started = mach_absolute_time();
    flushDenormals();
    const int frames = clear(out);
    if (frames <= 0) return noErr;
    STSourceBuffer sources[ST_MAX_SOURCES];
    const int count = collect(io, in, frames, sources);
    meter(io->energy, io->holes, io->finders, io->tape, sources, count, frames);
    render(io, sources, count, Outputs(io->layout, out), 0, frames);
    if (inTime && outTime && (inTime->mFlags & outTime->mFlags & kAudioTimeStampHostTimeValid)) noteSpan(io, (double)(int64_t)(outTime->mHostTime - inTime->mHostTime) * io->ticksToSeconds);
    finish(io, started, outTime, frames, in ? in->mNumberBuffers : 0, true);
    return noErr;
}

OSStatus st_io_capture_proc(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *in, const AudioTimeStamp *inTime, AudioBufferList *, const AudioTimeStamp *, void *client) {
    auto *io = static_cast<STIO *>(client);
    Bridge &br = io->bridge;
    const auto first = (UInt32)io->layout.firstTapBuffer;
    if (!in || in->mNumberBuffers <= first || !in->mBuffers[first].mNumberChannels) return noErr;
    const int frames = std::min((int)(in->mBuffers[first].mDataByteSize / (in->mBuffers[first].mNumberChannels * sizeof(float))), (int)Bridge::kFrames / 2);
    if (frames <= 0) return noErr;
    STSourceBuffer sources[ST_MAX_SOURCES];
    meter(io->energy, io->holes, io->finders, io->tape, sources, collect(io, in, frames, sources), frames);
    const uint64_t w = br.written.load(std::memory_order_relaxed);
    for (int t = 0; t < io->layout.tapCount && t < ST_MAX_SOURCES; ++t) {
        float *to = br.tap(t); const auto index = first + (UInt32)t;
        const AudioBuffer *b = index < in->mNumberBuffers ? &in->mBuffers[index] : nullptr;
        const int ch = b ? (int)b->mNumberChannels : 0;
        const bool ok = b && b->mData && ch > 0 && b->mDataByteSize >= (UInt32)frames * (UInt32)ch * sizeof(float);
        const float *d = ok ? static_cast<const float *>(b->mData) : nullptr;
        for (int i = 0; i < frames; ++i) { float *f = to + ((w + (uint64_t)i) & Bridge::kMask) * 2; f[0] = ok ? d[i * ch] : 0; f[1] = ok ? d[i * ch + (ch > 1)] : 0; }
        if (t == 0) io->tapChannels.store(ch, std::memory_order_relaxed);
    }
    if (inTime && (inTime->mFlags & kAudioTimeStampSampleTimeValid)) {
        if (br.settling > 0) --br.settling;
        else if (br.expected >= 0 && std::fabs(inTime->mSampleTime - br.expected) > 1) io->gaps.fetch_add(1, std::memory_order_relaxed);
        br.expected = inTime->mSampleTime + frames;
    }
    if (inTime && (inTime->mFlags & kAudioTimeStampHostTimeValid)) {
        const uint32_t v = br.version.load(std::memory_order_relaxed);
        br.version.store(v + 1, std::memory_order_relaxed); std::atomic_thread_fence(std::memory_order_release);
        br.stampFrame.store(w, std::memory_order_relaxed); br.stampHost.store(inTime->mHostTime, std::memory_order_relaxed);
        br.version.store(v + 2, std::memory_order_release);
    }
    br.written.store(w + (uint64_t)frames, std::memory_order_release);
    return noErr;
}

OSStatus st_io_play_proc(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *, const AudioTimeStamp *, AudioBufferList *out, const AudioTimeStamp *outTime, void *client) {
    auto *io = static_cast<STIO *>(client);
    const uint64_t started = mach_absolute_time();
    flushDenormals();
    const int frames = clear(out);
    if (frames <= 0) return noErr;
    Bridge &br = io->bridge;
    const uint64_t w = br.written.load(std::memory_order_acquire), need = (uint64_t)frames;
    const bool progressed = w != br.seen; br.seen = w;
    if (br.primed && w - br.read > Bridge::kFrames / 2) br.primed = false;       // playback was held up: catch up
    if (!br.primed && w >= need + Bridge::kMargin) { br.read = w - need - Bridge::kMargin; br.primed = true; }
    if (br.primed) {
        // Too little last time: go back a little, so that the reserve is larger from now on and this ends by itself.
        if (br.missed && w > br.read) { br.read -= std::min<uint64_t>(br.read, Bridge::kStep); br.missed = false; }
        const int have = (int)std::min(w - br.read, need);
        if (have < frames) { br.missed = true; if (io->settling == 0) io->gaps.fetch_add(1, std::memory_order_relaxed); }
        if (outTime && (outTime->mFlags & kAudioTimeStampHostTimeValid)) {
            const uint32_t v = br.version.load(std::memory_order_acquire);
            const uint64_t frame = br.stampFrame.load(std::memory_order_relaxed), host = br.stampHost.load(std::memory_order_relaxed);
            std::atomic_thread_fence(std::memory_order_acquire);
            if (host && !(v & 1) && v == br.version.load(std::memory_order_relaxed)) noteSpan(io, (double)(int64_t)(outTime->mHostTime - host) * io->ticksToSeconds - (double)(int64_t)(br.read - frame) / io->sampleRate);
        }
        const Outputs to(io->layout, out);
        for (int at = 0; at < have;) {
            const uint64_t from = br.read & Bridge::kMask; const int n = std::min(have - at, (int)(Bridge::kFrames - from)), count = std::min((int)io->layout.tapCount, (int)ST_MAX_SOURCES);
            STSourceBuffer sources[ST_MAX_SOURCES];
            for (int t = 0; t < count; ++t) { const float *d = br.tap(t) + from * 2; sources[t] = {d, d + 1, 2, io->layout.sourceForTap[t]}; }
            render(io, sources, count, to, at, n);
            br.read += (uint64_t)n; at += n;
        }
    }
    finish(io, started, outTime, frames, (UInt32)io->layout.tapCount, progressed);
    return noErr;
}

// MARK: Meter

struct STMeter { int buffer; std::atomic<double> energy{0}; std::atomic<uint32_t> holes{0}; HoleFinder finder; Tape tape; };
STMeter *st_meter_create(int buffer) { auto *m = new STMeter(); m->buffer = std::max(buffer, 0); return m; }
void st_meter_destroy(STMeter *m) { delete m; }
double st_meter_energy(const STMeter *m) { return m->energy.load(std::memory_order_relaxed); }
uint32_t st_meter_holes(const STMeter *m) { return m->holes.load(std::memory_order_relaxed); }
bool st_meter_copy_received(const STMeter *m, float *to, int n) { return m->tape.copy(to, n); }
OSStatus st_meter_proc(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *in, const AudioTimeStamp *, AudioBufferList *, const AudioTimeStamp *, void *client) {
    auto *m = static_cast<STMeter *>(client);
    if (!in || in->mNumberBuffers <= (UInt32)m->buffer) return noErr;
    const AudioBuffer &b = in->mBuffers[m->buffer];
    const int ch = (int)b.mNumberChannels;
    if (!b.mData || ch < 1) return noErr;
    const float *d = static_cast<const float *>(b.mData);
    const STSourceBuffer s = {d, ch > 1 ? d + 1 : d, ch, 0};
    meter(m->energy, m->holes, &m->finder, m->tape, &s, 1, (int)(b.mDataByteSize / ((UInt32)ch * sizeof(float))));
    return noErr;
}

// MARK: Recorder

struct STRecorder {
    int first, tracks, capacity;
    std::vector<float> data;
    std::atomic<int> frames{0};
    std::atomic<bool> again{false};
};
STRecorder *st_recorder_create(int firstBuffer, int tracks, int capacity) {
    auto *r = new STRecorder(); r->first = std::max(firstBuffer, 0); r->tracks = std::clamp(tracks, 1, 4); r->capacity = std::max(capacity, 1);
    r->data.assign((size_t)r->tracks * (size_t)r->capacity, 0.f);
    return r;
}
void st_recorder_destroy(STRecorder *r) { delete r; }
void st_recorder_rewind(STRecorder *r) { r->again.store(true, std::memory_order_release); }
int st_recorder_frames(const STRecorder *r) { return r->again.load(std::memory_order_acquire) ? 0 : r->frames.load(std::memory_order_acquire); }
const float *st_recorder_track(const STRecorder *r, int t) { return r->data.data() + (size_t)std::clamp(t, 0, r->tracks - 1) * (size_t)r->capacity; }
OSStatus st_recorder_proc(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *in, const AudioTimeStamp *, AudioBufferList *, const AudioTimeStamp *, void *client) {
    auto *r = static_cast<STRecorder *>(client);
    const auto first = (UInt32)r->first;
    if (!in || in->mNumberBuffers <= first || !in->mBuffers[first].mNumberChannels) return noErr;
    const bool again = r->again.load(std::memory_order_acquire);
    if (again) { r->frames.store(0, std::memory_order_relaxed); r->again.store(false, std::memory_order_release); }
    const int have = r->frames.load(std::memory_order_relaxed), n = std::min((int)(in->mBuffers[first].mDataByteSize / (in->mBuffers[first].mNumberChannels * sizeof(float))), r->capacity - have);
    if (n <= 0) return noErr;
    for (int t = 0; t < r->tracks; ++t) {
        float *to = r->data.data() + (size_t)t * (size_t)r->capacity + have;
        const AudioBuffer *b = first + (UInt32)t < in->mNumberBuffers ? &in->mBuffers[first + (UInt32)t] : nullptr;
        const UInt32 ch = b ? b->mNumberChannels : 0;
        const bool ok = b && b->mData && ch > 0 && b->mDataByteSize >= (UInt32)n * ch * sizeof(float);
        for (int i = 0; i < n; ++i) to[i] = ok ? static_cast<const float *>(b->mData)[(UInt32)i * ch] : 0;
    }
    r->frames.store(have + n, std::memory_order_release);
    return noErr;
}
