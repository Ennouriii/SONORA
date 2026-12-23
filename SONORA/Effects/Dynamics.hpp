//  Dynamics.hpp — compressor, automatic level control and look-ahead limiter.
#pragma once
#include "Biquad.hpp"
#include <vector>

namespace sn {

/// Feed-forward, stereo-linked, log-domain compressor with a 6 dB soft knee.
class Compressor {
public:
    void set(bool on, double thresholdDb, double ratio, double attackMs, double releaseMs, double makeupDb) {
        active_ = on; threshold_ = thresholdDb; slope_ = 1.0 - 1.0 / std::max(ratio, 1.0);
        attack_ = std::max(attackMs, 0.05) * 1e-3; release_ = std::max(releaseMs, 5.0) * 1e-3;
        makeup_.set(on ? makeupDb : 0.0);
    }
    void snap() { makeup_.snap(); }
    void reset() { gr_ = 0; }
    double reductionDb() const { return gr_; }

    void process(double *l, double *r, int n, double alpha, double fs) {
        makeup_.tick(alpha, 1e-4);
        if (!active_ && gr_ == 0 && makeup_.still() && makeup_.value == 0) return;
        const double ca = 1 - std::exp(-1 / (attack_ * fs)), cr = 1 - std::exp(-1 / (release_ * fs));
        double mk = makeup_.previous; const double dm = (makeup_.value - mk) / n;
        constexpr double knee = 6.0;
        for (int i = 0; i < n; ++i) {
            double want = 0;
            if (active_) {
                const double over = linToDb(std::max(std::fabs(l[i]), std::fabs(r[i]))) - threshold_;
                if (over > knee / 2) want = over * slope_;
                else if (over > -knee / 2) want = slope_ * (over + knee / 2) * (over + knee / 2) / (2 * knee);
            }
            gr_ += (want - gr_) * (want > gr_ ? ca : cr);
            if (gr_ < 1e-6) gr_ = 0;
            mk += dm;
            const double g = dbToLin(mk - gr_);
            l[i] *= g; r[i] *= g;
        }
    }

private:
    bool active_ = false;
    double threshold_ = 0, slope_ = 0, attack_ = 0.01, release_ = 0.1, gr_ = 0;
    Smooth makeup_;
};

/// Slow automatic level control. Holds its gain during silence so noise is never pumped up.
class Leveler {
public:
    void set(bool on, double targetDb, double speed, double maxGainDb) {
        active_ = on; target_ = targetDb; maxGain_ = maxGainDb;
        tau_ = 6.0 * std::pow(0.05, std::clamp(speed, 0.0, 1.0));   // 6 s ... 0.3 s
    }
    void snap() {}
    void reset() { ms_ = 0; fast_ = 0; gain_ = 0; prev_ = 0; }
    double gainDb() const { return gain_; }

    void process(double *l, double *r, int n, double fs) {
        prev_ = gain_;
        if (!active_ && gain_ == 0) return;
        double e = 0; for (int i = 0; i < n; ++i) e += l[i] * l[i] + r[i] * r[i];
        e /= 2 * n;
        ms_ += (e - ms_) * blockAlpha(n, 0.4, fs); fast_ += (e - fast_) * blockAlpha(n, 0.03, fs);
        const double level = 10 * std::log10(std::max(ms_, 1e-12)), now = 10 * std::log10(std::max(fast_, 1e-12));
        const bool programme = now > -55 && now > level - 12;   // a pause or fade-out is not quiet programme
        if (!active_) gain_ += (0 - gain_) * blockAlpha(n, 0.05, fs);
        else if (programme) gain_ += (std::clamp(target_ - level, -18.0, maxGain_) - gain_) * blockAlpha(n, tau_, fs);
        if (!active_ && std::fabs(gain_) < 1e-3) gain_ = 0;
        double g = dbToLin(prev_); const double d = (dbToLin(gain_) - g) / n;
        for (int i = 0; i < n; ++i) { g += d; l[i] *= g; r[i] *= g; }
    }

private:
    bool active_ = false;
    double target_ = -18, maxGain_ = 12, tau_ = 2, ms_ = 0, fast_ = 0, gain_ = 0, prev_ = 0;
};

/// Look-ahead peak limiter: sliding-window minimum -> release -> moving average.
/// Because the average only ever covers gains already low enough for the delayed sample,
/// sample peaks cannot exceed the ceiling. The delay is constant whether or not limiting is on.
class Limiter {
public:
    static constexpr double kLookaheadSeconds = 0.0015;

    void prepare(double fs) {
        look_ = std::max(16, (int)std::lround(kLookaheadSeconds * fs));
        window_ = look_ + 1 + kInterpDelay;
        delay_[0].assign((size_t)look_, 0); delay_[1].assign((size_t)look_, 0);
        avg_.assign((size_t)look_, 1.0);
        dqVal_.assign((size_t)window_ + 1, 1.0); dqIdx_.assign((size_t)window_ + 1, 0);
        // 4x interpolator for inter-sample peaks: windowed sinc, 12 taps per phase.
        for (int ph = 0; ph < 3; ++ph) {
            double sum = 0;
            for (int t = 0; t < kTaps; ++t) {
                const double x = t - (kTaps / 2 - 1) - (ph + 1) / 4.0;
                const double w = 0.5 * (1 + std::cos(kPi * x / (kTaps / 2 + 0.5)));
                fir_[ph][t] = (x == 0 ? 1 : std::sin(kPi * x) / (kPi * x)) * w; sum += fir_[ph][t];
            }
            for (double &c : fir_[ph]) c /= sum;
        }
        reset();
    }
    void reset() {
        for (auto &d : delay_) std::fill(d.begin(), d.end(), 0.0);
        std::fill(avg_.begin(), avg_.end(), 1.0);
        for (auto &h : hist_) std::fill(std::begin(h), std::end(h), 0.0);
        sum_ = look_; env_ = 1; pos_ = 0; head_ = tail_ = 0; t_ = 0; hp_ = 0; minGain_ = 1;
    }
    void set(bool on, double ceilingDb, double releaseMs, bool truePeak) {
        active_ = on; ceiling_ = dbToLin(std::min(ceilingDb, 0.0)); release_ = std::max(releaseMs, 5.0) * 1e-3; truePeak_ = truePeak;
    }
    int latency() const { return look_; }
    double takeReductionDb() { const double g = minGain_; minGain_ = 1; return -linToDb(g); }

    /// Returns the number of samples that had to be clamped at 0 dBFS (only possible with limiting off).
    int process(double *l, double *r, int n, double fs) {
        const double rel = 1 - std::exp(-1 / (release_ * fs));
        const double clamp = active_ ? ceiling_ : 1.0;
        int clipped = 0;
        const int cap = window_ + 1;
        for (int i = 0; i < n; ++i) {
            double peak = std::max(std::fabs(l[i]), std::fabs(r[i]));
            if (truePeak_) peak = std::max(peak, interSamplePeak(l[i], r[i]));
            const double want = active_ && peak > ceiling_ ? ceiling_ / peak : 1.0;
            // Monotonic deque holding the minimum over the last `window_` gains.
            while (tail_ != head_ && dqVal_[(size_t)((tail_ + cap - 1) % cap)] >= want) tail_ = (tail_ + cap - 1) % cap;
            dqVal_[(size_t)tail_] = want; dqIdx_[(size_t)tail_] = t_; tail_ = (tail_ + 1) % cap;
            while (dqIdx_[(size_t)head_] <= t_ - window_) head_ = (head_ + 1) % cap;
            ++t_;
            const double lowest = dqVal_[(size_t)head_];
            env_ = lowest < env_ ? lowest : env_ + (lowest - env_) * rel;
            sum_ += env_ - avg_[(size_t)pos_]; avg_[(size_t)pos_] = env_;
            const double g = sum_ / look_;
            minGain_ = std::min(minGain_, g);
            double a = delay_[0][(size_t)pos_] * g, b = delay_[1][(size_t)pos_] * g;
            delay_[0][(size_t)pos_] = l[i]; delay_[1][(size_t)pos_] = r[i];
            if (++pos_ == look_) pos_ = 0;
            if (std::fabs(a) > clamp) { if (!active_) ++clipped; a = std::copysign(clamp, a); }
            if (std::fabs(b) > clamp) { if (!active_) ++clipped; b = std::copysign(clamp, b); }
            l[i] = a; r[i] = b;
        }
        return clipped;
    }

private:
    static constexpr int kTaps = 12, kInterpDelay = 6;
    double interSamplePeak(double l, double r) {
        const double x[2] = {l, r}; double p = 0;
        hp_ = (hp_ + kTaps - 1) % kTaps;
        for (int ch = 0; ch < 2; ++ch) {
            hist_[ch][hp_] = hist_[ch][hp_ + kTaps] = x[ch];
            for (const auto &f : fir_) { double y = 0; for (int t = 0; t < kTaps; ++t) y += f[t] * hist_[ch][hp_ + t]; p = std::max(p, std::fabs(y)); }
        }
        return p;
    }
    bool active_ = true, truePeak_ = false;
    double ceiling_ = 0.988, release_ = 0.08, env_ = 1, sum_ = 1, minGain_ = 1;
    int look_ = 72, window_ = 79, pos_ = 0, head_ = 0, tail_ = 0, hp_ = 0;
    int64_t t_ = 0;
    std::vector<double> delay_[2], avg_, dqVal_;
    std::vector<int64_t> dqIdx_;
    double fir_[3][kTaps] = {}, hist_[2][kTaps * 2] = {};
};

} // namespace sn
