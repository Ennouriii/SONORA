//  SawToneKernel.cpp — signal flow, parameter hand-off, metering and safety net.
//
//  sources ─ app gain ─┬─ main strip ───────┐
//                      ├─ own strip ────────┼─ AU insert ─ correction ─ convolution ─ spatial ─ master ─ limiter ─ gate
//                      └─ direct ───────────┘
#include "SawToneKernel.h"
#include "ChannelStrip.hpp"
#include "Convolver.hpp"
#include "SpatialStage.hpp"
#include <atomic>
#include <cstddef>
#include <cstring>
#include <memory>
#include <mutex>

using namespace st;

namespace {

constexpr int kMaxBlock = 64;
constexpr double kTau = 0.012;      // parameter glide
constexpr double kFadeTau = 0.004;  // gates and swaps

/// Single-producer single-consumer, wait-free, always-latest.
template <class T> class TripleBuffer {
public:
    void write(const T &v) { slot_[w_] = v; w_ = middle_.exchange(w_ | kFresh, std::memory_order_acq_rel) & 3u; }
    bool read(T &out) {
        if (!(middle_.load(std::memory_order_relaxed) & kFresh)) return false;
        r_ = middle_.exchange(r_, std::memory_order_acq_rel) & 3u;
        out = slot_[r_];
        return true;
    }
private:
    static constexpr uint32_t kFresh = 4;
    T slot_[3]{};
    std::atomic<uint32_t> middle_{1};
    uint32_t w_ = 0, r_ = 2;
};

struct Ring {
    std::vector<float> l, r;
    std::atomic<uint64_t> written{0};
    Ring() : l(ST_ANALYZER_RING, 0.f), r(ST_ANALYZER_RING, 0.f) {}
    void write(const double *a, const double *b, int n) {
        uint64_t w = written.load(std::memory_order_relaxed);
        for (int i = 0; i < n; ++i, ++w) { l[w & (ST_ANALYZER_RING - 1)] = (float)a[i]; r[w & (ST_ANALYZER_RING - 1)] = (float)b[i]; }
        written.store(w, std::memory_order_release);
    }
};

/// Headphone correction. Whole profiles are cross-faded, since filter types may differ.
struct CorrectionBank {
    SmoothBiquad f[ST_MAX_CORRECTION];
    int count = 0; double preamp = 1;
    void load(const STOutputParams &p) {
        count = p.correctionEnabled ? std::clamp(p.correctionCount, 0, (int)ST_MAX_CORRECTION) : 0;
        preamp = p.correctionEnabled ? dbToLin(p.correctionPreampDb) : 1;
        for (int i = 0; i < count; ++i) {
            f[i].type = (STFilterType)p.correction[i].type;
            f[i].set(p.correction[i].frequency, p.correction[i].gainDb, p.correction[i].q);
            f[i].reset(); f[i].snap();
        }
    }
    bool identity() const { return count == 0 && preamp == 1; }
    void process(double *l, double *r, int n, double fs) {
        for (int i = 0; i < n; ++i) { l[i] *= preamp; r[i] *= preamp; }
        for (int i = 0; i < count; ++i) { f[i].tick(1, fs); f[i].process(l, n, 0); f[i].process(r, n, 1); }
    }
    void reset() { for (auto &x : f) { x.reset(); x.invalidate(); } }
};

struct ConvolverSlot { std::unique_ptr<Convolver> engine; };
struct InsertSlot { STInsertRender render = nullptr; void *context = nullptr; };

void raise(std::atomic<float> &m, double v) { if (v > m.load(std::memory_order_relaxed)) m.store((float)v, std::memory_order_relaxed); }

} // namespace

struct STKernel {
    double fs = 48000; int maxFrames = 4096;
    STParams p{}; TripleBuffer<STParams> incomingParams; std::mutex control;

    ChannelStrip main, strips[ST_MAX_SOURCES];
    Smooth gain[ST_MAX_SOURCES], toMain[ST_MAX_SOURCES], toOwn[ST_MAX_SOURCES], toDirect[ST_MAX_SOURCES];
    bool ownRunning[ST_MAX_SOURCES] = {};
    CorrectionBank bank[2]; int activeBank = 0; Smooth bankFade; bool bankDirty = false;
    SpatialStage spatial; Limiter limiter;
    Smooth mix, master, mute, bypass, gate, swap;
    bool chainSleeping = false; int hold = 0;

    std::atomic<bool> gateOpen{false}, gateSettled{true};
    std::atomic<ConvolverSlot *> convIncoming{nullptr}, convRetired{nullptr}; ConvolverSlot *conv = nullptr;
    std::atomic<InsertSlot *> insIncoming{nullptr}, insRetired{nullptr}; InsertSlot *insert = nullptr;
    std::atomic<bool> hasImpulse{false};

    std::vector<float> busL, busR; std::vector<double> dryL, dryR;
    Ring pre, post; std::atomic<bool> analyzer{false};

    std::atomic<float> inPeak[2]{}, outPeak[2]{}, inRMS[2]{}, outRMS[2]{}, srcPeak[ST_MAX_SOURCES]{};
    std::atomic<float> compGR{0}, limGR{0}, levelGain{0}, correlation{1};
    std::atomic<uint32_t> clipped{0}, nonFinite{0};
    std::atomic<uint64_t> frames{0}, nonSilent{0};
    double msIn[2] = {}, msOut[2] = {}, cLL = 0, cRR = 0, cLR = 0;

    STKernel() { st_params_init(&p); swap = {1, 1, 1}; mute = {1, 1, 1}; master = {1, 1, 1}; bankFade = {1, 1, 1}; }
    ~STKernel() { delete conv; delete convIncoming.load(); delete convRetired.load(); delete insert; delete insIncoming.load(); delete insRetired.load(); }

    void apply(const STParams &n, bool first = false) {
        const bool correctionChanged = first || std::memcmp(&n.output.correctionEnabled, &p.output.correctionEnabled, offsetof(STOutputParams, convolutionMix)) != 0;
        p = n;
        p.controlInterval = std::clamp(p.controlInterval, 8, kMaxBlock);
        main.set(p.main);
        for (int s = 0; s < ST_MAX_SOURCES; ++s) {
            const auto &sp = p.sources[s];
            gain[s].set(sp.muted ? 0 : dbToLin(sp.gainDb));
            toMain[s].set(sp.route == ST_ROUTE_MAIN); toOwn[s].set(sp.route == ST_ROUTE_OWN_STRIP); toDirect[s].set(sp.route == ST_ROUTE_DIRECT);
            if (sp.route == ST_ROUTE_OWN_STRIP) strips[s].set(p.sourceStrips[s]);
        }
        const auto &o = p.output;
        if (correctionChanged) bankDirty = true;
        spatial.set(o);
        limiter.set(o.limiterEnabled, o.limiterCeilingDb, o.limiterReleaseMs, o.truePeak);
        mix.set(o.convolutionMix); master.set(dbToLin(o.masterGainDb)); mute.set(o.masterMuted ? 0 : 1); bypass.set(p.bypass ? 1 : 0);
    }

    void resetState() {
        main.reset(); for (auto &s : strips) s.reset();
        for (auto &b : bank) b.reset();
        spatial.reset(); limiter.reset();
        for (double *m : {msIn, msOut}) m[0] = m[1] = 0;
        cLL = cRR = cLR = 0;
    }

    void snapAll() {
        STParams n; if (incomingParams.read(n)) apply(n);
        main.snap(); for (auto &s : strips) s.snap();
        for (int s = 0; s < ST_MAX_SOURCES; ++s) { gain[s].snap(); toMain[s].snap(); toOwn[s].snap(); toDirect[s].snap(); }
        if (bankDirty) { bank[activeBank].load(p.output); bankDirty = false; bankFade = {1, 1, 1}; }
        spatial.snap(); mix.snap(); master.snap(); mute.snap(); bypass.snap();
        gate.set(gateOpen.load()); gate.snap(); gateSettled.store(true);
        takeConvolver(); takeInsert(); hold = 0; swap = {1, 1, 1};
    }

    bool swapsPending() const { return convIncoming.load(std::memory_order_relaxed) || insIncoming.load(std::memory_order_relaxed); }
    void takeConvolver() {
        if (convIncoming.load(std::memory_order_relaxed) && !convRetired.load(std::memory_order_acquire)) {
            auto *n = convIncoming.exchange(nullptr, std::memory_order_acq_rel);
            convRetired.store(conv, std::memory_order_release); conv = n;
            hold = Convolver::kPartition * 2;               // stay faded out while the new one fills
        }
    }
    void takeInsert() {
        if (insIncoming.load(std::memory_order_relaxed) && !insRetired.load(std::memory_order_acquire)) {
            auto *n = insIncoming.exchange(nullptr, std::memory_order_acq_rel);
            insRetired.store(insert, std::memory_order_release); insert = n;
            hold = Convolver::kPartition * 2;
        }
    }

    // MARK: Audio thread

    void process(const STSourceBuffer *src, int nsrc, float *outL, float *outR, int n) {
        STParams fresh;
        if (incomingParams.read(fresh)) apply(fresh);
        gate.set(gateOpen.load(std::memory_order_relaxed) ? 1 : 0);
        if (swap.still() && swap.value == 0) takeInsert();   // inserts run per buffer, so they change per buffer

        bool asleep = bypass.still() && bypass.value == 1;
        if (chainSleeping && !asleep) resetState();
        chainSleeping = asleep;

        const int step = p.controlInterval;
        const double alpha = blockAlpha(step, kTau, fs), fade = blockAlpha(step, kFadeTau, fs);
        for (int at = 0; at < n; at += step) {
            const int m = std::min(step, n - at);
            stageSources(src, nsrc, at, m, alpha, asleep);
        }
        if (!asleep && insert && insert->render) insert->render(insert->context, busL.data(), busR.data(), n);
        for (int at = 0; at < n; at += step) {
            const int m = std::min(step, n - at);
            stageOutput(outL + at, outR + at, at, m, alpha, fade, asleep);
        }
        gateSettled.store(gate.still(), std::memory_order_release);
        frames.fetch_add((uint64_t)n, std::memory_order_relaxed);
    }

    void stageSources(const STSourceBuffer *src, int nsrc, int at, int n, double alpha, bool asleep) {
        double ml[kMaxBlock] = {}, mr[kMaxBlock] = {}, bl[kMaxBlock] = {}, br[kMaxBlock] = {}, dl[kMaxBlock] = {}, dr[kMaxBlock] = {};
        bool signal = false;
        for (int i = 0; i < nsrc; ++i) {
            const int s = src[i].source;
            if (s < 0 || s >= ST_MAX_SOURCES) continue;
            gain[s].tick(alpha); toMain[s].tick(alpha); toOwn[s].tick(alpha); toDirect[s].tick(alpha);
            if (!src[i].left || !src[i].right) continue;
            const float *L = src[i].left + (size_t)at * (size_t)src[i].stride, *R = src[i].right + (size_t)at * (size_t)src[i].stride;
            double x[kMaxBlock], y[kMaxBlock], pk = 0, g = gain[s].previous; const double dg = (gain[s].value - g) / n;
            for (int j = 0; j < n; ++j) {
                double a = L[j * src[i].stride], b = R[j * src[i].stride];
                if (!(std::fabs(a) < 64)) a = 0;            // rejects NaN/Inf/garbage from upstream
                if (!(std::fabs(b) < 64)) b = 0;
                pk = std::max(pk, std::max(std::fabs(a), std::fabs(b)));
                g += dg; x[j] = a * g; y[j] = b * g; dl[j] += x[j]; dr[j] += y[j];
            }
            signal |= pk > 1e-7;
            raise(srcPeak[s], pk * gain[s].value);
            if (asleep) continue;
            ramp(ml, mr, x, y, toMain[s], n); ramp(bl, br, x, y, toDirect[s], n);
            const bool own = !(toOwn[s].still() && toOwn[s].value == 0);
            if (own) {
                if (!ownRunning[s]) { strips[s].reset(); strips[s].snap(); }
                strips[s].process(x, y, n, alpha, fs);
                ramp(bl, br, x, y, toOwn[s], n);
            }
            ownRunning[s] = own;
        }
        if (signal) nonSilent.fetch_add((uint64_t)n, std::memory_order_relaxed);
        meter(dl, dr, n, inPeak, inRMS, msIn);
        if (analyzer.load(std::memory_order_relaxed)) pre.write(dl, dr, n);
        std::copy(dl, dl + n, dryL.begin() + at); std::copy(dr, dr + n, dryR.begin() + at);
        if (asleep) return;
        main.process(ml, mr, n, alpha, fs);
        for (int j = 0; j < n; ++j) { busL[(size_t)(at + j)] = (float)(ml[j] + bl[j]); busR[(size_t)(at + j)] = (float)(mr[j] + br[j]); }
        compGR.store((float)main.compressorReductionDb(), std::memory_order_relaxed);
        levelGain.store((float)main.levelerGainDb(), std::memory_order_relaxed);
    }

    void stageOutput(float *outL, float *outR, int at, int n, double alpha, double fade, bool asleep) {
        double l[kMaxBlock], r[kMaxBlock];
        const double *dl = &dryL[(size_t)at], *dr = &dryR[(size_t)at];
        mix.tick(alpha); master.tick(alpha); mute.tick(fade, 1e-5); bypass.tick(fade, 1e-5); gate.tick(fade, 1e-5);
        swap.set(swapsPending() || hold > 0 ? 0 : 1); swap.tick(fade, 1e-4);
        hold = std::max(0, hold - n);
        if (swap.still() && swap.value == 0) takeConvolver();

        if (!asleep) {
            for (int j = 0; j < n; ++j) { l[j] = busL[(size_t)(at + j)]; r[j] = busR[(size_t)(at + j)]; }
            correction(l, r, n, fade);
            if (conv && conv->engine) conv->engine->process(l, r, n, mix.previous, mix.value);
            spatial.process(l, r, n, alpha);
            double g = master.previous; const double dg = (master.value - g) / n;
            for (int j = 0; j < n; ++j) { g += dg; l[j] *= g; r[j] *= g; }
            const int c = limiter.process(l, r, n, fs);
            if (c) clipped.fetch_add((uint32_t)c, std::memory_order_relaxed);
            raise(limGR, limiter.takeReductionDb());

            double sum = 0; for (int j = 0; j < n; ++j) sum += l[j] + r[j];
            if (!std::isfinite(sum)) {                       // never let a blown-up filter reach the ears
                nonFinite.fetch_add(1, std::memory_order_relaxed);
                resetState();
                for (int j = 0; j < n; ++j) { l[j] = dl[j]; r[j] = dr[j]; }
            }
        } else { std::copy(dl, dl + n, l); std::copy(dr, dr + n, r); }

        double b = bypass.previous, m = mute.previous, g = gate.previous, w = swap.previous;
        const double db = (bypass.value - b) / n, dm = (mute.value - m) / n, dg = (gate.value - g) / n, dw = (swap.value - w) / n;
        for (int j = 0; j < n; ++j) {
            b += db; m += dm; g += dg; w += dw;
            const double a = m * g;
            l[j] = std::clamp((l[j] * w * (1 - b) + dl[j] * b) * a, -1.0, 1.0);
            r[j] = std::clamp((r[j] * w * (1 - b) + dr[j] * b) * a, -1.0, 1.0);
            outL[j] = (float)l[j]; outR[j] = (float)r[j];
        }
        meter(l, r, n, outPeak, outRMS, msOut);
        const double k = blockAlpha(n, 0.3, fs); double ll = 0, rr = 0, lr = 0;
        for (int j = 0; j < n; ++j) { ll += l[j] * l[j]; rr += r[j] * r[j]; lr += l[j] * r[j]; }
        cLL += (ll / n - cLL) * k; cRR += (rr / n - cRR) * k; cLR += (lr / n - cLR) * k;
        const double den = std::sqrt(cLL * cRR);
        correlation.store(den > 1e-10 ? (float)(cLR / den) : 1.0f, std::memory_order_relaxed);
        if (analyzer.load(std::memory_order_relaxed)) post.write(l, r, n);
    }

    void correction(double *l, double *r, int n, double fade) {
        bankFade.tick(fade, 1e-4);
        if (bankDirty && bankFade.still() && bankFade.value == 1) {
            activeBank ^= 1; bank[activeBank].load(p.output); bankDirty = false;
            bankFade = {0, 1, 0};
        }
        CorrectionBank &now = bank[activeBank], &old = bank[activeBank ^ 1];
        if (bankFade.still() && bankFade.value == 1) { if (!now.identity()) now.process(l, r, n, fs); return; }
        double ol[kMaxBlock], or_[kMaxBlock];
        std::copy(l, l + n, ol); std::copy(r, r + n, or_);
        now.process(l, r, n, fs); old.process(ol, or_, n, fs);
        double f = bankFade.previous; const double d = (bankFade.value - f) / n;
        for (int j = 0; j < n; ++j) { f += d; l[j] = ol[j] + f * (l[j] - ol[j]); r[j] = or_[j] + f * (r[j] - or_[j]); }
    }

    static void ramp(double *dl, double *dr, const double *x, const double *y, const Smooth &s, int n) {
        if (s.still() && s.value == 0) return;
        double w = s.previous; const double d = (s.value - w) / n;
        for (int j = 0; j < n; ++j) { w += d; dl[j] += x[j] * w; dr[j] += y[j] * w; }
    }
    void meter(const double *l, const double *r, int n, std::atomic<float> *peak, std::atomic<float> *rms, double *ms) {
        const double *x[2] = {l, r}; const double k = blockAlpha(n, 0.3, fs);
        for (int c = 0; c < 2; ++c) {
            double pk = 0, e = 0;
            for (int j = 0; j < n; ++j) { pk = std::max(pk, std::fabs(x[c][j])); e += x[c][j] * x[c][j]; }
            raise(peak[c], pk); ms[c] += (e / n - ms[c]) * k; rms[c].store((float)std::sqrt(ms[c]), std::memory_order_relaxed);
        }
    }
};

// MARK: - C interface

void st_strip_init(STStripParams *p) {
    std::memset(p, 0, sizeof *p);
    static const float f[ST_BANDS] = {31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
    p->eqEnabled = 1;
    for (auto &ch : p->bands) for (int b = 0; b < ST_BANDS; ++b) ch[b] = {f[b], 0, 1, 1};
    p->levelerTargetDb = -18; p->levelerSpeed = 0.4f; p->levelerMaxGainDb = 12;
    p->bassFrequency = 90; p->trebleFrequency = 8000; p->voiceHighPassHz = 100;
    p->compressorThresholdDb = -18; p->compressorRatio = 3; p->compressorAttackMs = 10; p->compressorReleaseMs = 120;
}
void st_params_init(STParams *p) {
    std::memset(p, 0, sizeof *p);
    p->controlInterval = 32;
    st_strip_init(&p->main);
    for (auto &s : p->sourceStrips) st_strip_init(&s);
    auto &o = p->output;
    o.convolutionMix = 1; o.width = 1; o.limiterEnabled = 1; o.limiterCeilingDb = -0.3f; o.limiterReleaseMs = 80;
}
void st_strip_set_band(STStripParams *p, int ch, int b, float f, float g, float q, bool on) {
    if (ch < 0 || ch > 1 || b < 0 || b >= ST_BANDS) return;
    p->bands[ch][b] = {f, g, q, on ? 1 : 0};
}
void st_params_set_source(STParams *p, int i, float g, bool m, STRoute r) { if (i >= 0 && i < ST_MAX_SOURCES) p->sources[i] = {g, m ? 1 : 0, (int32_t)r}; }
void st_params_set_source_strip(STParams *p, int i, const STStripParams *s) { if (i >= 0 && i < ST_MAX_SOURCES) p->sourceStrips[i] = *s; }
void st_output_set_correction(STOutputParams *p, int i, STFilterType t, float f, float g, float q) { if (i >= 0 && i < ST_MAX_CORRECTION) p->correction[i] = {(int32_t)t, f, g, q}; }
void st_output_set_channel_gain(STOutputParams *p, int ch, float g) { if (ch == 0 || ch == 1) p->channelGainDb[ch] = g; }

STKernel *st_kernel_create(void) { auto *k = new STKernel(); st_kernel_prepare(k, 48000, 4096); return k; }
void st_kernel_destroy(STKernel *k) { delete k; }
void st_kernel_prepare(STKernel *k, double fs, int maxFrames) {
    k->fs = fs; k->maxFrames = std::max(maxFrames, 64);
    k->busL.assign((size_t)k->maxFrames, 0); k->busR = k->busL; k->dryL.assign((size_t)k->maxFrames, 0); k->dryR = k->dryL;
    k->spatial.prepare(fs); k->limiter.prepare(fs);
    k->apply(k->p, true); k->resetState(); k->snapAll();
}
void st_kernel_set_params(STKernel *k, const STParams *p) { std::lock_guard<std::mutex> g(k->control); k->incomingParams.write(*p); }
void st_kernel_process(STKernel *k, const STSourceBuffer *s, int ns, float *l, float *r, int n) {
    if (n <= k->maxFrames) { k->process(s, ns, l, r, n); return; }
    STSourceBuffer shifted[ST_MAX_SOURCES]; ns = std::min(ns, (int)ST_MAX_SOURCES);
    for (int o = 0; o < n; o += k->maxFrames) {
        for (int i = 0; i < ns; ++i) { shifted[i] = s[i]; const auto d = (size_t)o * (size_t)s[i].stride; if (s[i].left) shifted[i].left += d; if (s[i].right) shifted[i].right += d; }
        k->process(shifted, ns, l + o, r + o, std::min(k->maxFrames, n - o));
    }
}
void st_kernel_set_gate(STKernel *k, bool open) { k->gateSettled.store(false); k->gateOpen.store(open); }
bool st_kernel_gate_settled(const STKernel *k) { return k->gateSettled.load(std::memory_order_acquire); }
void st_kernel_snap(STKernel *k) { k->snapAll(); }
double st_kernel_sample_rate(const STKernel *k) { return k->fs; }
int st_kernel_latency_frames(const STKernel *k) { return k->limiter.latency() + (k->hasImpulse.load() ? Convolver::kPartition : 0); }

bool st_kernel_set_impulse(STKernel *k, const float *l, const float *r, int frames) {
    std::lock_guard<std::mutex> g(k->control);
    auto *slot = new ConvolverSlot();
    const bool install = l && r && frames > 0;
    if (install) {
        for (int i = 0; i < frames; ++i) if (!std::isfinite(l[i]) || !std::isfinite(r[i])) { delete slot; return false; }
        slot->engine = std::make_unique<Convolver>(l, r, frames);
    }
    delete k->convIncoming.exchange(slot, std::memory_order_acq_rel);
    k->hasImpulse.store(install);
    return true;
}
bool st_kernel_has_impulse(const STKernel *k) { return k->hasImpulse.load(); }
void st_kernel_set_insert(STKernel *k, STInsertRender render, void *context) {
    std::lock_guard<std::mutex> g(k->control);
    delete k->insIncoming.exchange(new InsertSlot{render, context}, std::memory_order_acq_rel);
}
bool st_kernel_insert_settled(const STKernel *k) { return k->insIncoming.load(std::memory_order_acquire) == nullptr; }
void st_kernel_collect(STKernel *k) {
    std::lock_guard<std::mutex> g(k->control);
    delete k->convRetired.exchange(nullptr, std::memory_order_acq_rel);
    delete k->insRetired.exchange(nullptr, std::memory_order_acq_rel);
}

void st_kernel_read_meters(STKernel *k, STMeters *o) {
    std::memset(o, 0, sizeof *o);
    for (int c = 0; c < 2; ++c) {
        o->inputPeak[c] = k->inPeak[c].exchange(0); o->outputPeak[c] = k->outPeak[c].exchange(0);
        o->inputRMS[c] = k->inRMS[c].load(); o->outputRMS[c] = k->outRMS[c].load();
    }
    for (int s = 0; s < ST_MAX_SOURCES; ++s) o->sourcePeak[s] = k->srcPeak[s].exchange(0);
    o->compressorReductionDb = k->compGR.load(); o->limiterReductionDb = k->limGR.exchange(0); o->levelerGainDb = k->levelGain.load();
    o->correlation = k->correlation.load(); o->clippedSamples = k->clipped.load(); o->nonFiniteEvents = k->nonFinite.load();
    o->framesProcessed = k->frames.load(); o->nonSilentFrames = k->nonSilent.load();
}
float st_meters_source_peak(const STMeters *m, int s) { return s >= 0 && s < ST_MAX_SOURCES ? m->sourcePeak[s] : 0; }
uint64_t st_kernel_non_silent_frames(const STKernel *k) { return k->nonSilent.load(); }
bool st_kernel_copy_analyzer(const STKernel *k, bool post, float *l, float *r, int n) {
    const Ring &ring = post ? k->post : k->pre;
    const uint64_t w = ring.written.load(std::memory_order_acquire);
    if (n <= 0 || n > ST_ANALYZER_RING / 2 || w < (uint64_t)n) return false;
    for (int i = 0; i < n; ++i) { const uint64_t j = (w - (uint64_t)n + (uint64_t)i) & (ST_ANALYZER_RING - 1); l[i] = ring.l[j]; r[i] = ring.r[j]; }
    return true;
}
void st_kernel_set_analyzer_enabled(STKernel *k, bool on) { k->analyzer.store(on); }
