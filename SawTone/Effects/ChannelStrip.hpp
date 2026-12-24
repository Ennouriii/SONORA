//  ChannelStrip.hpp — level control, EQ, tone shaping and dynamics, in that order.
#pragma once
#include "Dynamics.hpp"
#include "GraphicEqualizer.hpp"

namespace st {

class ChannelStrip {
public:
    ChannelStrip() {
        tone_[kBass].type = ST_FILTER_LOW_SHELF;      tone_[kTreble].type = ST_FILTER_HIGH_SHELF;
        tone_[kClarityMud].type = ST_FILTER_PEAKING;  tone_[kClarityPresence].type = ST_FILTER_PEAKING; tone_[kClarityAir].type = ST_FILTER_HIGH_SHELF;
        tone_[kLoudLow].type = ST_FILTER_LOW_SHELF;   tone_[kLoudHigh].type = ST_FILTER_HIGH_SHELF;
        tone_[kVoiceMud].type = ST_FILTER_PEAKING;    tone_[kVoicePresence].type = ST_FILTER_PEAKING;
        tone_[kNightLow].type = ST_FILTER_LOW_SHELF;
        for (auto &f : rumble_) f.type = ST_FILTER_HIGH_PASS;
    }

    void set(const STStripParams &p) {
        eq_.set(p);
        leveler_.set(p.levelerEnabled, p.levelerTargetDb, p.levelerSpeed, p.levelerMaxGainDb);
        tone_[kBass].set(p.bassFrequency, p.bassEnabled ? p.bassGainDb : 0, 0.8);
        tone_[kTreble].set(p.trebleFrequency, p.trebleEnabled ? p.trebleGainDb : 0, 0.707);

        const double c = p.clarityEnabled ? p.clarityAmount : 0;
        tone_[kClarityMud].set(300, -2.5 * c, 0.9);
        tone_[kClarityPresence].set(3200, 5.0 * c, 0.7);
        tone_[kClarityAir].set(9500, 3.0 * c, 0.707);

        // Hearing loses bass (and a little treble) as level drops; the shelves track the
        // attenuation below full volume. A deliberate simplification of ISO 226 contours.
        const double a = p.loudnessEnabled ? p.loudnessAmount * std::clamp((double)p.listeningAttenuationDb, 0.0, 40.0) : 0;
        tone_[kLoudLow].set(110, std::min(0.36 * a, 14.0), 0.6);
        tone_[kLoudHigh].set(9000, std::min(0.12 * a, 5.0), 0.707);

        const double v = p.voiceEnabled ? p.voicePresenceDb : 0;
        tone_[kVoiceMud].set(260, -0.35 * v, 0.9);
        tone_[kVoicePresence].set(2800, v, 0.8);
        rumble_[0].set(p.voiceHighPassHz, 0, 0.5412); rumble_[1].set(p.voiceHighPassHz, 0, 1.3066); // 4th-order Butterworth
        for (auto &f : rumble_) f.setWet(p.voiceEnabled ? 1 : 0);

        comp_.set(p.compressorEnabled, p.compressorThresholdDb, p.compressorRatio, p.compressorAttackMs, p.compressorReleaseMs, p.compressorMakeupDb);
        const double n = std::clamp((double)p.nightAmount, 0.0, 1.0);
        night_.set(p.nightEnabled, -18 - 20 * n, 1.5 + 4.5 * n, 5, 250, 4 + 12 * n);
        tone_[kNightLow].set(90, p.nightEnabled ? -5 * n : 0, 0.707);
    }

    void snap() { eq_.snap(); comp_.snap(); night_.snap(); for (auto &f : tone_) f.snap(); for (auto &f : rumble_) f.snap(); }
    void reset() {
        eq_.reset(); comp_.reset(); night_.reset(); leveler_.reset();
        for (auto &f : tone_) { f.reset(); f.invalidate(); }
        for (auto &f : rumble_) { f.reset(); f.invalidate(); }
    }
    double compressorReductionDb() const { return comp_.reductionDb() + night_.reductionDb(); }
    double levelerGainDb() const { return leveler_.gainDb(); }

    void process(double *l, double *r, int n, double alpha, double fs) {
        leveler_.process(l, r, n, fs);
        eq_.process(l, r, n, alpha, fs);
        for (auto &f : rumble_) run(f, l, r, n, alpha, fs);
        for (auto &f : tone_) run(f, l, r, n, alpha, fs);
        comp_.process(l, r, n, alpha, fs);
        night_.process(l, r, n, alpha, fs);
    }

private:
    enum { kBass, kTreble, kClarityMud, kClarityPresence, kClarityAir, kLoudLow, kLoudHigh, kVoiceMud, kVoicePresence, kNightLow, kToneCount };
    static void run(SmoothBiquad &f, double *l, double *r, int n, double alpha, double fs) {
        f.tick(alpha, fs);
        if (!f.idle()) { f.process(l, n, 0); f.process(r, n, 1); }
    }
    GraphicEqualizer eq_;
    Leveler leveler_;
    SmoothBiquad tone_[kToneCount], rumble_[2];
    Compressor comp_, night_;
};

} // namespace st
