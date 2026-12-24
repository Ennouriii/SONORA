//  SpatialStage.hpp — mid/side, width, crossfeed, simulated surround, ambience and
//  channel management. Everything glides to unity when disabled.
#pragma once
#include "Biquad.hpp"
#include <vector>

namespace st {

class SpatialStage {
public:
    void prepare(double fs) {
        fs_ = fs;
        const auto cap = (size_t)std::max(64.0, fs * 0.05);
        for (auto &d : side_) d.assign(cap, 0);
        for (auto &d : cross_) d.assign(cap, 0);
        for (auto &d : race_) d.assign(cap, 0);
        const double base[4] = {1117, 1451, 1733, 2039};
        for (int i = 0; i < 4; ++i) { len_[i] = (int)(base[i] * fs / 48000); fdn_[i].assign((size_t)len_[i] + 1, 0); }
        reset();
    }
    void reset() {
        for (auto &d : side_) std::fill(d.begin(), d.end(), 0.0);
        for (auto &d : cross_) std::fill(d.begin(), d.end(), 0.0);
        for (auto &d : race_) std::fill(d.begin(), d.end(), 0.0);
        for (auto &d : fdn_) std::fill(d.begin(), d.end(), 0.0);
        for (double &v : lp_) v = 0;
        for (double &v : damp_) v = 0;
        w_ = 0; for (int &p : fp_) p = 0;
        sideHP_.reset(); sideHP_.invalidate();
    }
    void set(const STOutputParams &p) {
        const bool st = p.stereoEnabled, sp = p.spatialEnabled;
        mid_.set(st ? dbToLin(p.midGainDb) : 1);
        side_g_.set((st ? dbToLin(p.sideGainDb) : 1) * (sp ? p.width : 1));
        sideHP_.type = ST_FILTER_HIGH_PASS;
        const bool mb = st && p.monoBassHz >= 20;
        sideHP_.set(mb ? p.monoBassHz : 120, 0, 0.707); sideHP_.setWet(mb ? 1 : 0);
        crossfeed_.set(sp && !p.speakerMode ? p.crossfeed : 0);
        surround_.set(sp ? p.surround : 0);
        speaker_.set(sp && p.speakerMode ? p.surround : 0);
        ambience_.set(sp ? p.ambience : 0);
        mono_.set(p.mono ? 1 : 0);
        // Balance attenuates the far channel only, so centring never changes level.
        const double b = std::clamp((double)p.balance, -1.0, 1.0);
        out_[0].set(dbToLin(p.channelGainDb[0]) * std::min(1.0, 1 - b));
        out_[1].set(dbToLin(p.channelGainDb[1]) * std::min(1.0, 1 + b));
        // Monitoring sends one channel to both ears.
        mon_[0].set(p.monitor == 2 ? 0 : 1); mon_[1].set(p.monitor == 1 ? 0 : 1); solo_.set(p.monitor ? 1 : 0);
    }
    void snap() { for (Smooth *s : all_) s->snap(); sideHP_.snap(); }

    void process(double *l, double *r, int n, double alpha) {
        for (Smooth *s : all_) s->tick(alpha);
        sideHP_.tick(alpha, fs_);

        if (!(unity(mid_) && unity(side_g_) && sideHP_.idle())) {
            double m[64], s[64], gm = mid_.previous, gs = side_g_.previous;
            const double dm = (mid_.value - gm) / n, ds = (side_g_.value - gs) / n;
            for (int i = 0; i < n; ++i) { gm += dm; gs += ds; m[i] = 0.5 * (l[i] + r[i]) * gm; s[i] = 0.5 * (l[i] - r[i]) * gs; }
            if (!sideHP_.idle()) sideHP_.process(s, n, 0);
            for (int i = 0; i < n; ++i) { l[i] = m[i] + s[i]; r[i] = m[i] - s[i]; }
        }
        if (!(zero(crossfeed_) && zero(surround_) && zero(speaker_) && zero(ambience_))) spatial(l, r, n);

        double mo = mono_.previous, g0 = out_[0].previous, g1 = out_[1].previous, m0 = mon_[0].previous, m1 = mon_[1].previous, so = solo_.previous;
        const double dmo = (mono_.value - mo) / n, d0 = (out_[0].value - g0) / n, d1 = (out_[1].value - g1) / n;
        const double dm0 = (mon_[0].value - m0) / n, dm1 = (mon_[1].value - m1) / n, dso = (solo_.value - so) / n;
        for (int i = 0; i < n; ++i) {
            mo += dmo; g0 += d0; g1 += d1; m0 += dm0; m1 += dm1; so += dso;
            const double c = 0.5 * (l[i] + r[i]);
            const double a = (l[i] + mo * (c - l[i])) * g0 * m0, b = (r[i] + mo * (c - r[i])) * g1 * m1;
            l[i] = a + so * b; r[i] = b + so * a;
        }
    }

private:
    static bool unity(const Smooth &s) { return s.still() && s.value == 1; }
    static bool zero(const Smooth &s) { return s.still() && s.value == 0; }
    static double tap(const std::vector<double> &d, size_t w, int delay) { return d[(w + d.size() - (size_t)delay) % d.size()]; }

    void spatial(double *l, double *r, int n) {
        const size_t cap = side_[0].size();
        const int d1 = (int)(0.0112 * fs_), d2 = (int)(0.0173 * fs_), dx = std::max(1, (int)(0.00028 * fs_)), dr = std::max(1, (int)std::lround(0.000075 * fs_));
        const double k700 = 1 - std::exp(-2 * kPi * 700 / fs_), k6k = 1 - std::exp(-2 * kPi * 6000 / fs_);
        const double k200 = 1 - std::exp(-2 * kPi * 200 / fs_), k5k = 1 - std::exp(-2 * kPi * 5000 / fs_);
        double cf = crossfeed_.previous, su = surround_.previous, sk = speaker_.previous, am = ambience_.previous;
        const double dcf = (crossfeed_.value - cf) / n, dsu = (surround_.value - su) / n, dsk = (speaker_.value - sk) / n, dam = (ambience_.value - am) / n;
        for (int i = 0; i < n; ++i) {
            cf += dcf; su += dsu; sk += dsk; am += dam;
            double L = l[i], R = r[i];
            w_ = (w_ + 1) % cap;

            // Simulated surround: delayed, band-limited side signal fed back out of phase.
            const double s = 0.5 * (L - R);
            lp_[0] += (s - lp_[0]) * k200; lp_[1] += ((s - lp_[0]) - lp_[1]) * k6k;
            side_[0][w_] = lp_[1];
            const double rear = 0.9 * tap(side_[0], w_, d1) + 0.6 * tap(side_[0], w_, d2);
            const double inL = L, inR = R;
            L += su * rear; R -= su * rear;

            // Speaker mode: recursive band-limited crosstalk cancellation.
            const double xl = tap(race_[0], w_, dr), xr = tap(race_[1], w_, dr);
            L -= 0.55 * sk * xr; R -= 0.55 * sk * xl;
            lp_[2] += (L - lp_[2]) * k5k; lp_[3] += (lp_[2] - lp_[3]) * k200;
            lp_[4] += (R - lp_[4]) * k5k; lp_[5] += (lp_[4] - lp_[5]) * k200;
            race_[0][w_] = lp_[2] - lp_[3]; race_[1][w_] = lp_[4] - lp_[5];

            // Headphone crossfeed: low-passed, delayed bleed into the opposite ear.
            lp_[6] += (L - lp_[6]) * k700; lp_[7] += (R - lp_[7]) * k700;
            cross_[0][w_] = lp_[6]; cross_[1][w_] = lp_[7];
            const double bleed = 0.6 * cf, norm = 1 / (1 + 0.5 * bleed);
            const double cl = (L + bleed * tap(cross_[1], w_, dx)) * norm, cr = (R + bleed * tap(cross_[0], w_, dx)) * norm;
            L = cl; R = cr;

            // Ambience: four-line feedback delay network.
            double q[4];
            for (int j = 0; j < 4; ++j) { q[j] = fdn_[j][(size_t)fp_[j]]; damp_[j] += (q[j] - damp_[j]) * k5k; q[j] = damp_[j]; }
            const double a = q[0] + q[1], b = q[0] - q[1], c = q[2] + q[3], d = q[2] - q[3];
            const double h[4] = {0.5 * (a + c), 0.5 * (b + d), 0.5 * (a - c), 0.5 * (b - d)};
            const double feed[4] = {inL, inR, inR, inL};
            for (int j = 0; j < 4; ++j) { fdn_[j][(size_t)fp_[j]] = 0.35 * feed[j] + 0.72 * h[j]; if (++fp_[j] >= len_[j]) fp_[j] = 0; }
            L += am * (q[0] + q[2]) * 0.8; R += am * (q[1] + q[3]) * 0.8;
            l[i] = L; r[i] = R;
        }
    }

    double fs_ = 48000;
    Smooth mid_{1, 1, 1}, side_g_{1, 1, 1}, crossfeed_, surround_, speaker_, ambience_, mono_, solo_;
    Smooth out_[2] = {{1, 1, 1}, {1, 1, 1}}, mon_[2] = {{1, 1, 1}, {1, 1, 1}};
    Smooth *all_[12] = {&mid_, &side_g_, &crossfeed_, &surround_, &speaker_, &ambience_, &mono_, &solo_, &out_[0], &out_[1], &mon_[0], &mon_[1]};
    SmoothBiquad sideHP_;
    std::vector<double> side_[1], cross_[2], race_[2], fdn_[4];
    int len_[4] = {1, 1, 1, 1}, fp_[4] = {0, 0, 0, 0};
    size_t w_ = 0;
    double lp_[8] = {}, damp_[4] = {};
};

} // namespace st
