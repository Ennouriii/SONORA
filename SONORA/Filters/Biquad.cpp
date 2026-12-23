//  Biquad.cpp — coefficient design and analytic response, shared by audio path and UI.
#include "Biquad.hpp"

double sn_max_filter_frequency(double fs) { return fs * 0.49; }

SNBiquadCoeffs sn_biquad_design(SNFilterType type, double f, double gainDb, double q, double fs) {
    // R. Bristow-Johnson, "Cookbook formulae for audio EQ biquad filter coefficients".
    f = std::clamp(f, 1.0, sn_max_filter_frequency(fs));
    q = std::clamp(q, 0.05, 50.0);
    const double w = 2.0 * sn::kPi * f / fs, cw = std::cos(w), sw = std::sin(w);
    const double alpha = sw / (2.0 * q), A = std::pow(10.0, gainDb / 40.0);
    double b0 = 1, b1 = 0, b2 = 0, a0 = 1, a1 = 0, a2 = 0;
    switch (type) {
    case SN_FILTER_PEAKING:
        b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A;
        a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A;
        break;
    case SN_FILTER_LOW_SHELF: {
        const double r = 2 * std::sqrt(A) * alpha;
        b0 = A * ((A + 1) - (A - 1) * cw + r); b1 = 2 * A * ((A - 1) - (A + 1) * cw); b2 = A * ((A + 1) - (A - 1) * cw - r);
        a0 = (A + 1) + (A - 1) * cw + r; a1 = -2 * ((A - 1) + (A + 1) * cw); a2 = (A + 1) + (A - 1) * cw - r;
        break;
    }
    case SN_FILTER_HIGH_SHELF: {
        const double r = 2 * std::sqrt(A) * alpha;
        b0 = A * ((A + 1) + (A - 1) * cw + r); b1 = -2 * A * ((A - 1) + (A + 1) * cw); b2 = A * ((A + 1) + (A - 1) * cw - r);
        a0 = (A + 1) - (A - 1) * cw + r; a1 = 2 * ((A - 1) - (A + 1) * cw); a2 = (A + 1) - (A - 1) * cw - r;
        break;
    }
    case SN_FILTER_HIGH_PASS:
        b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2;
        a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha;
        break;
    case SN_FILTER_LOW_PASS:
        b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2;
        a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha;
        break;
    }
    return {b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0};
}

double sn_biquad_magnitude_db(SNBiquadCoeffs c, double f, double fs) {
    const double w = 2.0 * sn::kPi * f / fs, c1 = std::cos(w), s1 = std::sin(w), c2 = std::cos(2 * w), s2 = std::sin(2 * w);
    const double nr = c.b0 + c.b1 * c1 + c.b2 * c2, ni = c.b1 * s1 + c.b2 * s2;
    const double dr = 1 + c.a1 * c1 + c.a2 * c2, di = c.a1 * s1 + c.a2 * s2;
    return 10.0 * std::log10(std::max((nr * nr + ni * ni) / (dr * dr + di * di), 1e-20));
}
