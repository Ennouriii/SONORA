//  Biquad.hpp — RBJ cookbook biquads with parameter smoothing.
#pragma once
#include "SawToneKernel.h"
#include <algorithm>
#include <cmath>

namespace st {

constexpr double kPi = 3.14159265358979323846;

inline double dbToLin(double db) { return std::pow(10.0, db * 0.05); }
inline double linToDb(double x) { return 20.0 * std::log10(std::max(x, 1e-10)); }

/// Per-block smoothing coefficient for a time constant `tau` in seconds.
inline double blockAlpha(double frames, double tau, double fs) { return 1.0 - std::exp(-frames / (tau * fs)); }

/// Block-rate exponential smoother; stages interpolate linearly from `previous` to `value`.
struct Smooth {
    double value = 0, target = 0, previous = 0;
    void snap() { value = previous = target; }
    void set(double v) { target = v; }
    void tick(double alpha, double epsilon = 1e-6) {
        previous = value;
        if (value == target) return;
        value += (target - value) * alpha;
        if (std::fabs(target - value) < epsilon) value = target;
    }
    bool still() const { return value == target && previous == target; }
};

/// A stereo biquad (transposed direct form II, double precision) whose frequency, gain and Q
/// glide to their targets. Coefficients are recomputed on every control tick while moving.
class SmoothBiquad {
public:
    STFilterType type = ST_FILTER_PEAKING;

    void set(double frequency, double gainDb, double q) { lf_.set(std::log2(std::max(frequency, 1.0))); g_.set(gainDb); lq_.set(std::log2(std::max(q, 0.01))); }
    void setWet(double w) { wet_.set(w); }
    void snap() { lf_.snap(); g_.snap(); lq_.snap(); wet_.snap(); dirty_ = true; }
    void reset() { for (auto &s : s_) s[0] = s[1] = 0; }
    void invalidate() { dirty_ = true; }

    void tick(double alpha, double fs) {
        // A filter that is currently inaudible has no reason to glide in frequency.
        if (isFlat() && g_.target != 0) { lf_.snap(); lq_.snap(); dirty_ = true; }
        const bool moving = !(lf_.still() && g_.still() && lq_.still());
        lf_.tick(alpha, 1e-5); g_.tick(alpha, 1e-3); lq_.tick(alpha, 1e-5); wet_.tick(alpha, 1e-4);
        if (moving || dirty_) {
            c_ = st_biquad_design(type, std::exp2(lf_.value), g_.value, std::exp2(lq_.value), fs);
            dirty_ = false;
        }
    }

    /// Gain-type filters at exactly 0 dB are identity; skip them once their state has decayed.
    bool idle() const { return (isGainType() ? isFlat() : (wet_.still() && wet_.value == 0)) && quiet(); }

    void process(double *x, int n, int ch) {
        double s1 = s_[ch][0], s2 = s_[ch][1];
        const STBiquadCoeffs c = c_;
        if (wet_.still() && wet_.value == 1) {
            for (int i = 0; i < n; ++i) {
                const double in = x[i], y = c.b0 * in + s1;
                s1 = c.b1 * in - c.a1 * y + s2; s2 = c.b2 * in - c.a2 * y; x[i] = y;
            }
        } else {
            double w = wet_.previous; const double dw = (wet_.value - wet_.previous) / n;
            for (int i = 0; i < n; ++i) {
                const double in = x[i], y = c.b0 * in + s1;
                s1 = c.b1 * in - c.a1 * y + s2; s2 = c.b2 * in - c.a2 * y; w += dw; x[i] = in + w * (y - in);
            }
        }
        s_[ch][0] = std::fabs(s1) < 1e-18 ? 0 : s1;
        s_[ch][1] = std::fabs(s2) < 1e-18 ? 0 : s2;
    }

private:
    bool isGainType() const { return type <= ST_FILTER_HIGH_SHELF; }
    bool isFlat() const { return isGainType() && g_.value == 0 && g_.previous == 0; }
    bool quiet() const { return std::fabs(s_[0][0]) + std::fabs(s_[0][1]) + std::fabs(s_[1][0]) + std::fabs(s_[1][1]) < 1e-9; }
    Smooth lf_{std::log2(1000.0), std::log2(1000.0), std::log2(1000.0)}, g_, lq_, wet_{1, 1, 1};
    STBiquadCoeffs c_{1, 0, 0, 0, 0};
    double s_[2][2] = {{0, 0}, {0, 0}};
    bool dirty_ = true;
};

} // namespace st
