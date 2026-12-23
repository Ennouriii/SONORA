//  GraphicEqualizer.hpp — ten serial peaking biquads per channel.
#pragma once
#include "Biquad.hpp"

namespace sn {

class GraphicEqualizer {
public:
    void set(const SNStripParams &p) {
        preamp_.set(p.eqEnabled ? dbToLin(p.eqPreampDb) : 1.0);
        for (int ch = 0; ch < 2; ++ch)
            for (int b = 0; b < SN_BANDS; ++b) {
                const auto &bp = p.bands[ch][b];
                // Disabling a band glides its gain to 0 dB, where the filter is exactly identity.
                band_[ch][b].set(bp.frequency, p.eqEnabled && bp.enabled ? bp.gainDb : 0.0, bp.q);
            }
    }
    void snap() { preamp_.snap(); for (auto &c : band_) for (auto &b : c) b.snap(); }
    void reset() { for (auto &c : band_) for (auto &b : c) { b.reset(); b.invalidate(); } }

    void process(double *l, double *r, int n, double alpha, double fs) {
        preamp_.tick(alpha);
        if (!(preamp_.still() && preamp_.value == 1)) {
            double g = preamp_.previous; const double d = (preamp_.value - g) / n;
            for (int i = 0; i < n; ++i) { g += d; l[i] *= g; r[i] *= g; }
        }
        double *x[2] = {l, r};
        for (int ch = 0; ch < 2; ++ch)
            for (auto &b : band_[ch]) { b.tick(alpha, fs); if (!b.idle()) b.process(x[ch], n, 0); }
    }

private:
    Smooth preamp_{1, 1, 1};
    SmoothBiquad band_[2][SN_BANDS];
};

} // namespace sn
