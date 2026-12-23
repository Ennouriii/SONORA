//  FFT.hpp — power-of-two real FFT. vDSP on Apple platforms; a small portable
//  radix-2 fallback lets the kernel's unit tests run elsewhere.
#pragma once
#include <cmath>
#include <complex>
#include <vector>
#ifdef __APPLE__
#include <Accelerate/Accelerate.h>
#endif

namespace sn {

/// Spectra use split layout with DC in re[0] and Nyquist in im[0]; n/2 bins.
class RealFFT {
public:
    explicit RealFFT(int n) : n_(n), log2n_((int)std::lround(std::log2((double)n))) {
#ifdef __APPLE__
        setup_ = vDSP_create_fftsetup((vDSP_Length)log2n_, kFFTRadix2);
#else
        work_.resize((size_t)n);
        tw_.resize((size_t)n / 2);
        for (int i = 0; i < n / 2; ++i) tw_[(size_t)i] = std::polar(1.0, -2.0 * 3.14159265358979323846 * i / n);
#endif
    }
    ~RealFFT() {
#ifdef __APPLE__
        if (setup_) vDSP_destroy_fftsetup(setup_);
#endif
    }
    RealFFT(const RealFFT &) = delete;
    RealFFT &operator=(const RealFFT &) = delete;
    int size() const { return n_; }

    void forward(const float *x, float *re, float *im) {
#ifdef __APPLE__
        DSPSplitComplex s{re, im};
        vDSP_ctoz(reinterpret_cast<const DSPComplex *>(x), 2, &s, 1, (vDSP_Length)n_ / 2);
        vDSP_fft_zrip(setup_, &s, 1, (vDSP_Length)log2n_, FFT_FORWARD);
        float half = 0.5f; // vDSP's real transform is scaled by 2
        vDSP_vsmul(re, 1, &half, re, 1, (vDSP_Length)n_ / 2);
        vDSP_vsmul(im, 1, &half, im, 1, (vDSP_Length)n_ / 2);
#else
        for (int i = 0; i < n_; ++i) work_[(size_t)i] = x[i];
        run(false);
        for (int i = 0; i < n_ / 2; ++i) { re[i] = (float)work_[(size_t)i].real(); im[i] = (float)work_[(size_t)i].imag(); }
        im[0] = (float)work_[(size_t)n_ / 2].real();
#endif
    }
    /// Normalised inverse. Destroys the spectrum.
    void inverse(float *re, float *im, float *x) {
#ifdef __APPLE__
        DSPSplitComplex s{re, im};
        vDSP_fft_zrip(setup_, &s, 1, (vDSP_Length)log2n_, FFT_INVERSE);
        vDSP_ztoc(&s, 1, reinterpret_cast<DSPComplex *>(x), 2, (vDSP_Length)n_ / 2);
        float scale = 1.0f / (float)n_;
        vDSP_vsmul(x, 1, &scale, x, 1, (vDSP_Length)n_);
#else
        work_[0] = re[0]; work_[(size_t)n_ / 2] = im[0];
        for (int i = 1; i < n_ / 2; ++i) { work_[(size_t)i] = {re[i], im[i]}; work_[(size_t)(n_ - i)] = {re[i], -im[i]}; }
        run(true);
        for (int i = 0; i < n_; ++i) x[i] = (float)(work_[(size_t)i].real() / n_);
#endif
    }

private:
    int n_, log2n_;
#ifdef __APPLE__
    FFTSetup setup_ = nullptr;
#else
    std::vector<std::complex<double>> work_, tw_;
    void run(bool inv) {
        for (int i = 1, j = 0; i < n_; ++i) {
            int bit = n_ >> 1;
            for (; j & bit; bit >>= 1) j ^= bit;
            j ^= bit;
            if (i < j) std::swap(work_[(size_t)i], work_[(size_t)j]);
        }
        for (int len = 2; len <= n_; len <<= 1)
            for (int i = 0; i < n_; i += len)
                for (int k = 0; k < len / 2; ++k) {
                    auto w = tw_[(size_t)(k * (n_ / len))]; if (inv) w = std::conj(w);
                    auto u = work_[(size_t)(i + k)], v = work_[(size_t)(i + k + len / 2)] * w;
                    work_[(size_t)(i + k)] = u + v; work_[(size_t)(i + k + len / 2)] = u - v;
                }
    }
#endif
};

} // namespace sn
