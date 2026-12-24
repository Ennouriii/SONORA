//  kernel_tests.cpp — standalone checks for the DSP kernel. No frameworks needed:
//  scripts/test-kernel.sh builds and runs this on macOS or Linux.
#include "SawToneKernel.h"
#include "FFT.hpp"
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <new>
#include <random>
#include <vector>

// Allocation detector: any new/delete between arm/disarm on the audio path is a failure.
static thread_local bool gArmed = false; static int gAllocs = 0;
void *operator new(size_t n) { if (gArmed) ++gAllocs; void *p = std::malloc(n ? n : 1); if (!p) throw std::bad_alloc(); return p; }
void operator delete(void *p) noexcept { if (gArmed) ++gAllocs; std::free(p); }
void operator delete(void *p, size_t) noexcept { if (gArmed) ++gAllocs; std::free(p); }

static int gFail = 0, gPass = 0;
#define CHECK(c, ...) do { if (c) ++gPass; else { ++gFail; printf("  FAIL %s:%d %s — ", __FILE__, __LINE__, #c); printf(__VA_ARGS__); printf("\n"); } } while (0)

using Vec = std::vector<float>;
constexpr double PI = 3.14159265358979323846;
static double db(double x) { return 20 * std::log10(std::max(x, 1e-12)); }

struct Rig {
    STKernel *k = st_kernel_create(); STParams p; double fs;
    explicit Rig(double fs_ = 48000) : fs(fs_) { st_params_init(&p); p.output.limiterEnabled = 0; st_kernel_prepare(k, fs, 1024); st_kernel_set_gate(k, true); commit(true); }
    ~Rig() { st_kernel_destroy(k); }
    void commit(bool snap = false) { st_kernel_set_params(k, &p); if (snap) st_kernel_snap(k); }
    void run(const Vec &l, const Vec &r, Vec &ol, Vec &or_, int block = 512, int source = 0) {
        ol.resize(l.size()); or_.resize(l.size());
        for (size_t at = 0; at < l.size(); at += (size_t)block) {
            const int n = (int)std::min((size_t)block, l.size() - at);
            STSourceBuffer s{&l[at], &r[at], 1, source};
            gArmed = true; st_kernel_process(k, &s, 1, &ol[at], &or_[at], n); gArmed = false;
        }
    }
};
static Vec sine(double f, double amp, double fs, size_t n, double phase = 0) { Vec v(n); for (size_t i = 0; i < n; ++i) v[i] = (float)(amp * std::sin(2 * PI * f * (double)i / fs + phase)); return v; }
/// Amplitude of one frequency over [from, end).
static double goertzel(const Vec &x, double f, double fs, size_t from) {
    double a = 0, b = 0, w = 0; const size_t n = x.size() - from;
    for (size_t i = 0; i < n; ++i) { const double h = 0.5 - 0.5 * std::cos(2 * PI * (double)i / (double)n), t = 2 * PI * f * (double)i / fs; a += h * x[from + i] * std::cos(t); b += h * x[from + i] * std::sin(t); w += h; }
    return 2 * std::sqrt(a * a + b * b) / w;
}
static double peak(const Vec &x, size_t from = 0) { double p = 0; for (size_t i = from; i < x.size(); ++i) p = std::max(p, (double)std::fabs(x[i])); return p; }
static void test(const char *name, const std::function<void()> &f) { const int before = gFail; f(); printf("%s %s\n", gFail == before ? "ok  " : "FAIL", name); }

int main() {
    test("flat chain is bit-transparent apart from limiter delay", [] {
        Rig g; std::mt19937 rng(1); std::uniform_real_distribution<float> d(-0.8f, 0.8f);
        Vec l(8192), r(8192), a, b; for (auto &x : l) x = d(rng); for (auto &x : r) x = d(rng);
        g.run(l, r, a, b); const int lat = st_kernel_latency_frames(g.k); double e = 0;
        for (size_t i = (size_t)lat; i < l.size(); ++i) e = std::max(e, (double)std::max(std::fabs(a[i] - l[i - (size_t)lat]), std::fabs(b[i] - r[i - (size_t)lat])));
        CHECK(e < 1e-7, "max error %g", e);
    });
    test("every band: measured gain at centre equals requested gain", [] {
        for (double fs : {44100.0, 48000.0, 96000.0, 192000.0}) for (int band = 0; band < ST_BANDS; ++band) for (float gain : {-24.f, -6.f, 6.f, 24.f}) {
            Rig g(fs); const float f = g.p.main.bands[0][band].frequency;
            for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&g.p.main, ch, band, f, gain, 1, true);
            g.commit(true); Vec x = sine(f, 0.02, fs, (size_t)(fs * 0.8)), a, b; g.run(x, x, a, b);
            const double got = db(goertzel(a, f, fs, (size_t)(fs * 0.3)) / 0.02);
            CHECK(std::fabs(got - gain) < 0.02, "fs %.0f band %d want %g got %.4f", fs, band, gain, got);
        }
    });
    test("ten-band response: measured audio matches the drawn curve", [] {
        const double fs = 48000; Rig g(fs); const float gains[10] = {6, -4, 3, 9, -12, 5, -3, 8, -6, 4}, qs[10] = {1, .7f, 2, 1, 4, .5f, 1.4f, 3, 1, .8f};
        for (int b = 0; b < 10; ++b) for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&g.p.main, ch, b, g.p.main.bands[0][b].frequency, gains[b], qs[b], b != 6);
        g.commit(true);
        for (double f : {25., 47., 90., 180., 333., 500., 777., 1500., 3100., 6000., 11000., 18000.}) {
            double want = 0; for (int b = 0; b < 10; ++b) if (b != 6) want += st_biquad_magnitude_db(st_biquad_design(ST_FILTER_PEAKING, g.p.main.bands[0][b].frequency, gains[b], qs[b], fs), f, fs);
            Vec x = sine(f, 0.02, fs, 48000), a, b; g.run(x, x, a, b);
            const double got = db(goertzel(a, f, fs, 24000) / 0.02); CHECK(std::fabs(got - want) < 0.02, "%g Hz want %.4f got %.4f", f, want, got);
        }
    });
    test("Q factor sets the half-gain bandwidth", [] {
        auto width = [](double q) { auto c = st_biquad_design(ST_FILTER_PEAKING, 1000, 12, q, 48000); double lo = 1000, hi = 1000;
            while (st_biquad_magnitude_db(c, lo, 48000) > 6) lo -= 0.1; while (st_biquad_magnitude_db(c, hi, 48000) > 6) hi += 0.1; return hi - lo; };
        CHECK(width(0.5) > width(1) && width(1) > width(4) && width(4) > width(10), "not monotonic");
        CHECK(std::fabs(width(5) - 200) < 4, "Q=5 at 1 kHz should be ~200 Hz wide, got %.1f", width(5));
    });
    test("disabled band, disabled EQ, and stereo independence", [] {
        Rig g; for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&g.p.main, ch, 5, 1000, 12, 1, false); g.commit(true);
        Vec x = sine(1000, .1, 48000, 24000), a, b; g.run(x, x, a, b); CHECK(std::fabs(db(goertzel(a, 1000, 48000, 12000) / .1)) < 1e-3, "disabled band changed the signal");
        st_strip_set_band(&g.p.main, 0, 5, 1000, 12, 1, true); g.commit(true); g.run(x, x, a, b);
        CHECK(std::fabs(db(goertzel(a, 1000, 48000, 12000) / .1) - 12) < .02, "left"); CHECK(std::fabs(db(goertzel(b, 1000, 48000, 12000) / .1)) < 1e-3, "right leaked");
        Vec z(x.size(), 0.f); g.run(x, z, a, b); CHECK(peak(b, 200) < 1e-9, "crosstalk %g", peak(b, 200));
        g.p.main.eqEnabled = 0; g.commit(true); g.run(x, x, a, b); CHECK(std::fabs(db(goertzel(a, 1000, 48000, 12000) / .1)) < 1e-3, "EQ off");
    });
    test("parameter jumps glide: no clicks", [] {
        Rig g; const double f = 200; Vec x = sine(f, .05, 48000, 96000), a, b; Vec o; double worst = 0;
        // Second difference of a sine is bounded by (2 pi f / fs)^2 * amplitude; a click breaks that bound.
        for (int i = 0; i < 20; ++i) { for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&g.p.main, ch, 2 + i % 6, 100.f * (1 + i % 5), i % 2 ? 12.f : -24.f, i % 3 ? 1.f : 6.f, i % 4 != 0);
            g.p.output.masterGainDb = i % 2 ? 0.f : -20.f; g.p.output.masterMuted = i % 5 == 4; g.p.bypass = i % 7 == 6; g.commit(); Vec part(x.begin() + i * 4800, x.begin() + (i + 1) * 4800); g.run(part, part, a, b); o.insert(o.end(), a.begin(), a.end()); }
        for (size_t i = 2; i < o.size(); ++i) worst = std::max(worst, (double)std::fabs(o[i] - 2 * o[i - 1] + o[i - 2]));
        CHECK(worst < 0.004, "largest second difference %g", worst);
    });
    test("limiter never exceeds its ceiling", [] {
        for (int tp = 0; tp < 2; ++tp) { Rig g; g.p.output.limiterEnabled = 1; g.p.output.limiterCeilingDb = -1; g.p.output.truePeak = tp; g.p.output.masterGainDb = 12; g.commit(true);
            std::mt19937 rng(2); std::normal_distribution<float> d(0, .5f); Vec l(96000), r(96000), a, b; for (auto &x : l) x = d(rng); for (auto &x : r) x = d(rng); g.run(l, r, a, b, 333);
            CHECK(std::max(peak(a), peak(b)) <= std::pow(10, -1 / 20.) + 1e-6, "peak %.4f dB", db(std::max(peak(a), peak(b)))); STMeters m; st_kernel_read_meters(g.k, &m); CHECK(m.clippedSamples == 0 && m.limiterReductionDb > 6, "meters"); }
    });
    test("limiter leaves quiet material untouched; clip counter works with limiter off", [] {
        Rig g; g.p.output.limiterEnabled = 1; g.commit(true); Vec x = sine(440, .5, 48000, 9600), a, b; g.run(x, x, a, b); const size_t lat = (size_t)st_kernel_latency_frames(g.k); double e = 0;
        for (size_t i = lat; i < x.size(); ++i) e = std::max(e, (double)std::fabs(a[i] - x[i - lat])); CHECK(e < 1e-7, "%g", e);
        g.p.output.limiterEnabled = 0; g.p.output.masterGainDb = 12; g.commit(true); g.run(x, x, a, b); STMeters m; st_kernel_read_meters(g.k, &m); CHECK(m.clippedSamples > 0 && peak(a) <= 1, "clip count %u", m.clippedSamples);
    });
    test("compressor static curve", [] {
        Rig g; auto &c = g.p.main; c.compressorEnabled = 1; c.compressorThresholdDb = -20; c.compressorRatio = 4; c.compressorAttackMs = .1f; c.compressorReleaseMs = 1000; g.commit(true);
        Vec x = sine(1000, std::pow(10, -8 / 20.), 48000, 96000), a, b; g.run(x, x, a, b); const double got = db(goertzel(a, 1000, 48000, 48000)); CHECK(std::fabs(got - -17) < .3, "-8 dB in, 4:1 over -20 -> -17, got %.2f", got);
    });
    test("leveler converges to target", [] {
        Rig g; auto &c = g.p.main; c.levelerEnabled = 1; c.levelerTargetDb = -20; c.levelerSpeed = 1; g.commit(true);
        Vec x = sine(500, std::pow(10, -27 / 20.) * std::sqrt(2), 48000, 48000 * 5), a, b; g.run(x, x, a, b); const double rms = db(goertzel(a, 500, 48000, 48000 * 4) / std::sqrt(2)); CHECK(std::fabs(rms - -20) < .3, "got %.2f dB RMS", rms);
        Vec z(48000 * 3, 0.f); g.run(z, z, a, b); STMeters m; st_kernel_read_meters(g.k, &m); CHECK(m.levelerGainDb < 8, "pumped up during silence: %g", m.levelerGainDb);
    });
    test("tone effects act where they claim to", [] {
        auto resp = [](std::function<void(STStripParams &)> cfg, double f) { Rig g; cfg(g.p.main); g.commit(true); Vec x = sine(f, .01, 48000, 48000), a, b; g.run(x, x, a, b); return db(goertzel(a, f, 48000, 24000) / .01); };
        auto bass = [](STStripParams &s) { s.bassEnabled = 1; s.bassGainDb = 9; s.bassFrequency = 100; }; CHECK(resp(bass, 25) > 8 && std::fabs(resp(bass, 3000)) < .2, "bass %g %g", resp(bass, 25), resp(bass, 3000));
        auto treb = [](STStripParams &s) { s.trebleEnabled = 1; s.trebleGainDb = 6; s.trebleFrequency = 6000; }; CHECK(resp(treb, 18000) > 5 && std::fabs(resp(treb, 200)) < .2, "treble");
        auto voice = [](STStripParams &s) { s.voiceEnabled = 1; s.voiceHighPassHz = 120; s.voicePresenceDb = 5; }; CHECK(resp(voice, 40) < -30 && resp(voice, 2800) > 4, "voice %g %g", resp(voice, 40), resp(voice, 2800));
        auto loud = [](STStripParams &s) { s.loudnessEnabled = 1; s.loudnessAmount = 1; s.listeningAttenuationDb = 30; }; CHECK(resp(loud, 30) > 8 && std::fabs(resp(loud, 1000)) < 1.2, "loudness %g %g", resp(loud, 30), resp(loud, 1000));
        auto clar = [](STStripParams &s) { s.clarityEnabled = 1; s.clarityAmount = 1; }; CHECK(resp(clar, 3200) > 4 && resp(clar, 300) < -1.5, "clarity");
    });
    test("convolver matches direct convolution; unit impulse is a pure delay", [] {
        std::mt19937 rng(3); std::normal_distribution<float> d(0, .02f); Vec hl(1500), hr(1500), x(12000), y(12000), a, b; for (auto &v : hl) v = d(rng); for (auto &v : hr) v = d(rng); for (auto &v : x) v = d(rng) * 5; for (auto &v : y) v = d(rng) * 5;
        Rig g; CHECK(st_kernel_set_impulse(g.k, hl.data(), hr.data(), 1500), "install"); st_kernel_snap(g.k); st_kernel_collect(g.k); g.run(x, y, a, b, 480); const int lat = st_kernel_latency_frames(g.k); double e = 0;
        for (int i = 2000; i < 12000; i += 7) { double wl = 0, wr = 0; for (int j = 0; j < 1500 && i - lat - j >= 0; ++j) { wl += hl[(size_t)j] * x[(size_t)(i - lat - j)]; wr += hr[(size_t)j] * y[(size_t)(i - lat - j)]; } e = std::max(e, std::max(std::fabs(wl - a[(size_t)i]), std::fabs(wr - b[(size_t)i]))); }
        CHECK(e < 1e-5, "max error %g", e);
        float one = 1; Rig h; st_kernel_set_impulse(h.k, &one, &one, 1); st_kernel_snap(h.k); h.run(x, y, a, b); double e2 = 0; for (size_t i = (size_t)lat; i < x.size(); ++i) e2 = std::max(e2, (double)std::fabs(a[i] - x[i - (size_t)lat])); CHECK(e2 < 1e-6, "delta %g", e2);
        h.p.output.convolutionMix = 0; h.commit(true); h.run(x, y, a, b); e2 = 0; for (size_t i = (size_t)lat; i < x.size(); ++i) e2 = std::max(e2, (double)std::fabs(a[i] - x[i - (size_t)lat])); CHECK(e2 < 1e-6, "dry path %g", e2);
    });
    test("impulse and insert swaps while running: no click, old objects retired", [] {
        Rig g; const double f = 200; Vec x = sine(f, .05, 48000, 4800), a, b, o; float half = .5f; static int calls = 0; bool settled = true;
        for (int i = 0; i < 16; ++i) { if (i % 4 == 1) st_kernel_set_impulse(g.k, &half, &half, 1); if (i % 4 == 3) st_kernel_set_impulse(g.k, nullptr, nullptr, 0); if (i == 6) st_kernel_set_insert(g.k, [](void *, float *l, float *r, int n) { ++calls; for (int j = 0; j < n; ++j) { l[j] *= .5f; r[j] *= .5f; } }, nullptr); if (i == 10) st_kernel_set_insert(g.k, nullptr, nullptr);
            g.run(x, x, a, b, 256); o.insert(o.end(), a.begin(), a.end()); settled &= st_kernel_insert_settled(g.k); st_kernel_collect(g.k); }
        double worst = 0; for (size_t i = 2; i < o.size(); ++i) worst = std::max(worst, (double)std::fabs(o[i] - 2 * o[i - 1] + o[i - 2])); CHECK(worst < .004, "second difference %g", worst); CHECK(calls > 0 && settled, "insert never ran or never settled");
    });
    test("headphone correction filters and preamp", [] {
        Rig g; auto &o = g.p.output; o.correctionEnabled = 1; o.correctionPreampDb = -6; o.correctionCount = 2; st_output_set_correction(&o, 0, ST_FILTER_LOW_SHELF, 105, 6, .7f); st_output_set_correction(&o, 1, ST_FILTER_PEAKING, 3000, -4, 2); g.commit(true);
        for (double f : {30., 1000., 3000.}) { const double want = -6 + st_biquad_magnitude_db(st_biquad_design(ST_FILTER_LOW_SHELF, 105, 6, .7f, 48000), f, 48000) + st_biquad_magnitude_db(st_biquad_design(ST_FILTER_PEAKING, 3000, -4, 2, 48000), f, 48000); Vec x = sine(f, .05, 48000, 48000), a, b; g.run(x, x, a, b); CHECK(std::fabs(db(goertzel(a, f, 48000, 24000) / .05) - want) < .02, "%g Hz", f); }
    });
    test("application sources: volume, mute, own profile, direct route", [] {
        Rig g; for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&g.p.main, ch, 5, 1000, 12, 1, true); STStripParams own; st_strip_init(&own); for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&own, ch, 5, 1000, -9, 1, true); st_params_set_source_strip(&g.p, 3, &own);
        Vec x = sine(1000, .05, 48000, 24000), a, b; auto lvl = [&](float gain, bool mute, STRoute r) { st_params_set_source(&g.p, 3, gain, mute, r); g.commit(true); g.run(x, x, a, b, 512, 3); return db(goertzel(a, 1000, 48000, 12000) / .05); };
        CHECK(std::fabs(lvl(-6, false, ST_ROUTE_MAIN) - 6) < .02, "main"); CHECK(std::fabs(lvl(0, false, ST_ROUTE_OWN_STRIP) + 9) < .02, "own"); CHECK(std::fabs(lvl(-3, false, ST_ROUTE_DIRECT) + 3) < .02, "direct"); CHECK(lvl(0, true, ST_ROUTE_MAIN) < -120, "mute");
    });
    test("channel tools: mono, balance, channel gain, monitor, width, mono bass", [] {
        Vec x = sine(1000, .2, 48000, 24000), z(24000, 0.f), a, b; auto A = [&](const Vec &v) { return goertzel(v, 1000, 48000, 12000) / .2; };
        { Rig g; g.p.output.mono = 1; g.commit(true); g.run(x, z, a, b); CHECK(std::fabs(A(a) - .5) < 1e-3 && std::fabs(A(b) - .5) < 1e-3, "mono"); }
        { Rig g; g.p.output.balance = -.5f; g.commit(true); g.run(x, x, a, b); CHECK(std::fabs(A(a) - 1) < 1e-3 && std::fabs(A(b) - .5) < 1e-3, "balance"); }
        { Rig g; st_output_set_channel_gain(&g.p.output, 1, -6); g.commit(true); g.run(x, x, a, b); CHECK(std::fabs(db(A(a))) < .01 && std::fabs(db(A(b)) + 6) < .01, "gain"); }
        { Rig g; g.p.output.monitor = 1; g.commit(true); g.run(x, z, a, b); CHECK(std::fabs(A(a) - 1) < 1e-3 && std::fabs(A(b) - 1) < 1e-3, "monitor L"); g.run(z, x, a, b); CHECK(peak(a, 2000) < 1e-6, "monitor L leaks R"); }
        { Rig g; g.p.output.spatialEnabled = 1; g.p.output.width = 0; g.commit(true); g.run(x, z, a, b); CHECK(std::fabs(A(a) - A(b)) < 1e-6, "zero width is mono"); }
        { Rig g; g.p.output.stereoEnabled = 1; g.p.output.monoBassHz = 200; g.commit(true); Vec s = sine(40, .2, 48000, 48000), i = s; for (auto &v : i) v = -v; g.run(s, i, a, b); CHECK(peak(a, 24000) < .02, "out-of-phase bass survived: %g", peak(a, 24000)); }
    });
    test("spatial effects are stable and keep the limiter ceiling", [] {
        for (int sp = 0; sp < 2; ++sp) { Rig g; auto &o = g.p.output; o.spatialEnabled = 1; o.speakerMode = sp; o.width = 2; o.crossfeed = o.surround = o.ambience = 1; o.limiterEnabled = 1; g.commit(true); std::mt19937 rng(5); std::uniform_real_distribution<float> d(-.5f, .5f); Vec l(96000), r(96000), a, b; for (auto &x : l) x = d(rng); for (auto &x : r) x = d(rng); g.run(l, r, a, b); CHECK(peak(a) <= .967, "ceiling %g", peak(a)); Vec z(48000 * 4, 0.f); g.run(z, z, a, b); CHECK(peak(a, 48000 * 3) < 1e-4, "tail does not decay: %g", peak(a, 48000 * 3)); }
    });
    test("processing bypass returns the untouched signal", [] {
        Rig g; for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&g.p.main, ch, 5, 1000, 24, 1, true); g.p.output.masterGainDb = -20; g.p.bypass = 1; g.commit(true); Vec x = sine(1000, .3, 48000, 9600), a, b; g.run(x, x, a, b); double e = 0; for (size_t i = 0; i < x.size(); ++i) e = std::max(e, (double)std::fabs(a[i] - x[i])); CHECK(e < 1e-7, "%g", e);
    });
    test("NaN/Inf input is contained and playback recovers", [] {
        Rig g; for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&g.p.main, ch, 5, 1000, 6, 1, true); g.commit(true); Vec x = sine(1000, .1, 48000, 9600), a, b; x[100] = NAN; x[200] = INFINITY; x[300] = 1e30f; g.run(x, x, a, b); bool ok = true; for (float v : a) ok &= std::isfinite(v) && std::fabs(v) <= 1; CHECK(ok, "non-finite output"); CHECK(std::fabs(db(goertzel(a, 1000, 48000, 4800) / .1) - 6) < .05, "did not recover");
        // A plugin that emits NaN must not take the chain down either.
        st_kernel_set_insert(g.k, [](void *, float *l, float *, int) { l[0] = NAN; }, nullptr); g.run(x, x, a, b); for (float v : a) ok &= std::isfinite(v); STMeters m; st_kernel_read_meters(g.k, &m); CHECK(ok && m.nonFiniteEvents > 0, "events %u", m.nonFiniteEvents);
    });
    test("gate fades in and out", [] { Rig g; Vec x = sine(1000, .3, 48000, 9600), a, b; g.run(x, x, a, b); st_kernel_set_gate(g.k, false); g.run(x, x, a, b); CHECK(st_kernel_gate_settled(g.k) && peak(a, 4800) == 0, "gate %g", peak(a, 4800)); });
    test("analyzer ring returns the latest audio", [] { Rig g; st_kernel_set_analyzer_enabled(g.k, true); Vec x = sine(1000, .3, 48000, 9600), a, b, l(4096), r(4096); g.run(x, x, a, b); CHECK(st_kernel_copy_analyzer(g.k, false, l.data(), r.data(), 4096), "pre"); double e = 0; for (size_t i = 0; i < 4096; ++i) e = std::max(e, (double)std::fabs(l[i] - x[9600 - 4096 + i])); CHECK(e < 1e-6, "%g", e); });
    test("no allocation on the audio path", [] { CHECK(gAllocs == 0, "%d allocations", gAllocs); });

    // Throughput: a deliberately heavy configuration.
    { Rig g; auto &s = g.p.main; for (int b = 0; b < 10; ++b) for (int ch = 0; ch < 2; ++ch) st_strip_set_band(&s, ch, b, s.bands[0][b].frequency, 3, 1, true);
      Vec x = sine(300, .2, 48000, 48000 * 10), a, b; auto t = std::chrono::steady_clock::now(); g.run(x, x, a, b); double eq = std::chrono::duration<double>(std::chrono::steady_clock::now() - t).count();
      s.compressorEnabled = s.bassEnabled = s.clarityEnabled = s.trebleEnabled = s.voiceEnabled = s.nightEnabled = s.levelerEnabled = 1; auto &o = g.p.output; o.spatialEnabled = o.limiterEnabled = o.truePeak = 1; o.crossfeed = o.surround = o.ambience = .5f; Vec ir(48000, .0001f); st_kernel_set_impulse(g.k, ir.data(), ir.data(), 48000); g.commit(true);
      t = std::chrono::steady_clock::now(); g.run(x, x, a, b); double all = std::chrono::duration<double>(std::chrono::steady_clock::now() - t).count(); printf("cpu  EQ only %.2f%% of one core, everything on + 1 s impulse %.2f%% (48 kHz)\n", eq * 10, all * 10); }
    printf("\n%d checks passed, %d failed\n", gPass, gFail);
    return gFail ? 1 : 0;
}
