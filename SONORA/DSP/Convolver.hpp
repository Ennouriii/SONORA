//  Convolver.hpp — uniformly partitioned overlap-save FFT convolution (stereo).
//  All memory is allocated in the constructor, on a control thread.
#pragma once
#include "FFT.hpp"
#include <algorithm>
#include <cstring>
#include <vector>

namespace sn {

class Convolver {
public:
    static constexpr int kPartition = 256;                 // also the latency, in frames
    static constexpr int kFFT = kPartition * 2;

    Convolver(const float *l, const float *r, int frames)
        : fft_(kFFT), parts_((frames + kPartition - 1) / kPartition), acc_(kFFT) {
        const float *ir[2] = {l, r};
        for (int ch = 0; ch < 2; ++ch) {
            auto &c = ch_[ch];
            c.H.assign((size_t)parts_ * kFFT, 0); c.X.assign((size_t)parts_ * kFFT, 0);
            c.in.assign(kFFT, 0); c.out.assign(kPartition, 0); c.dry.assign(kPartition, 0);
            std::vector<float> block(kFFT);
            for (int p = 0; p < parts_; ++p) {
                std::fill(block.begin(), block.end(), 0.0f);
                const int n = std::min(kPartition, frames - p * kPartition);
                std::copy(ir[ch] + p * kPartition, ir[ch] + p * kPartition + n, block.begin());
                float *h = &c.H[(size_t)p * kFFT];
                fft_.forward(block.data(), h, h + kPartition);
            }
        }
        time_.assign(kFFT, 0);
    }

    /// In place. The dry path is delayed to stay phase-coherent with the wet path.
    void process(double *l, double *r, int n, double mixFrom, double mixTo) {
        double *io[2] = {l, r};
        double mix = mixFrom; const double dm = (mixTo - mixFrom) / n;
        for (int i = 0; i < n; ++i) {
            mix += dm;
            for (int ch = 0; ch < 2; ++ch) {
                auto &c = ch_[ch];
                const float x = (float)io[ch][i];
                const double wet = c.out[(size_t)pos_], dry = c.dry[(size_t)pos_];
                c.in[(size_t)(kPartition + pos_)] = x; c.dry[(size_t)pos_] = x;
                io[ch][i] = dry + mix * (wet - dry);
            }
            if (++pos_ == kPartition) { pos_ = 0; transform(); }
        }
    }

private:
    struct Channel { std::vector<float> H, X, in, out, dry; };

    void transform() {
        head_ = (head_ + parts_ - 1) % parts_;
        for (auto &c : ch_) {
            float *X = &c.X[(size_t)head_ * kFFT];
            fft_.forward(c.in.data(), X, X + kPartition);
            std::memcpy(c.in.data(), c.in.data() + kPartition, sizeof(float) * kPartition);
            std::fill(acc_.begin(), acc_.end(), 0.0f);
            float *re = acc_.data(), *im = re + kPartition;
            float dc = 0, ny = 0;
            for (int p = 0; p < parts_; ++p) {
                const float *x = &c.X[(size_t)((head_ + p) % parts_) * kFFT], *h = &c.H[(size_t)p * kFFT];
                const float *xi = x + kPartition, *hi = h + kPartition;
                dc += x[0] * h[0]; ny += xi[0] * hi[0];     // bins 0 and N/2 are packed as two reals
                for (int k = 0; k < kPartition; ++k) {      // auto-vectorised
                    re[k] += x[k] * h[k] - xi[k] * hi[k];
                    im[k] += x[k] * hi[k] + xi[k] * h[k];
                }
            }
            re[0] = dc; im[0] = ny;
            fft_.inverse(re, im, time_.data());
            std::memcpy(c.out.data(), time_.data() + kPartition, sizeof(float) * kPartition);
        }
    }

    RealFFT fft_;
    int parts_, head_ = 0, pos_ = 0;
    std::vector<float> acc_, time_;
    Channel ch_[2];
};

} // namespace sn
