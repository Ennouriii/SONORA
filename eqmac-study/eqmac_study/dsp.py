"""Parametric EQ (RBJ peaking biquads) and dB volume helpers.

Mirrors eqMac's 10-band parametric EQ (32 Hz .. 16 kHz, bandwidth 0.5 octave)
and its dB <-> scalar volume mapping (-96 dB .. 0 dB, see VolumeConverter.swift).
"""
import cmath
import math

EQ_FREQUENCIES = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
MIN_VOLUME_DB = -96.0
MAX_VOLUME_DB = 0.0


class Biquad:
    """Direct-form I second-order section."""

    def __init__(self, b0, b1, b2, a1, a2):
        self.b0, self.b1, self.b2 = b0, b1, b2
        self.a1, self.a2 = a1, a2
        self._x1 = self._x2 = self._y1 = self._y2 = 0.0

    def process(self, samples):
        out = []
        b0, b1, b2, a1, a2 = self.b0, self.b1, self.b2, self.a1, self.a2
        x1, x2, y1, y2 = self._x1, self._x2, self._y1, self._y2
        for x in samples:
            y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2, x1 = x1, x
            y2, y1 = y1, y
            out.append(y)
        self._x1, self._x2, self._y1, self._y2 = x1, x2, y1, y2
        return out

    def response(self, freq, sample_rate):
        """Complex frequency response H(e^jw) at `freq` Hz."""
        z1 = cmath.exp(-1j * 2 * math.pi * freq / sample_rate)
        z2 = z1 * z1
        num = self.b0 + self.b1 * z1 + self.b2 * z2
        den = 1 + self.a1 * z1 + self.a2 * z2
        return num / den


def peaking_biquad(sample_rate, centre_hz, gain_db, q):
    """RBJ Audio EQ Cookbook peaking filter. gain_db = 0 is an exact bypass."""
    A = 10 ** (gain_db / 40.0)
    w0 = 2 * math.pi * centre_hz / sample_rate
    alpha = math.sin(w0) / (2 * q)
    cos_w0 = math.cos(w0)
    b0 = 1 + alpha * A
    b1 = -2 * cos_w0
    b2 = 1 - alpha * A
    a0 = 1 + alpha / A
    a1 = -2 * cos_w0
    a2 = 1 - alpha / A
    return Biquad(b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)


def bandwidth_to_q(bandwidth_octaves):
    """Convert bandwidth in octaves to the RBJ Q factor.

    eqMac sets bandwidth = 0.5 octave on every band (Equalizer.swift).
    """
    ln2 = math.log(2)
    return 1 / (2 * math.sinh(ln2 / 2 * bandwidth_octaves))


class ParametricEqualizer:
    """A chain of peaking bands, like AVAudioUnitEQ with parametric bands."""

    def __init__(self, sample_rate=48000, frequencies=EQ_FREQUENCIES,
                 bandwidth_octaves=0.5, global_gain_db=0.0):
        self.sample_rate = sample_rate
        self.frequencies = list(frequencies)
        self.q = bandwidth_to_q(bandwidth_octaves)
        self.global_gain_db = global_gain_db
        self.gains_db = [0.0] * len(self.frequencies)
        self.enabled = True
        self._filters = []
        self._rebuild()

    def set_gain(self, index, gain_db):
        self.gains_db[index] = gain_db
        self._rebuild()

    def set_gains(self, gains_db):
        if len(gains_db) != len(self.frequencies):
            raise ValueError("expected %d gains" % len(self.frequencies))
        self.gains_db = list(gains_db)
        self._rebuild()

    def _rebuild(self):
        self._filters = [
            peaking_biquad(self.sample_rate, f, g, self.q)
            for f, g in zip(self.frequencies, self.gains_db)
        ]

    def process(self, samples):
        if not self.enabled:
            return list(samples)
        out = [s * db_to_linear(self.global_gain_db) for s in samples]
        for f in self._filters:
            out = f.process(out)
        return out

    def magnitude_db(self, freq):
        """Combined magnitude response in dB at `freq` (for tests / plotting)."""
        h = 1 + 0j
        for f in self._filters:
            h *= f.response(freq, self.sample_rate)
        return linear_to_db(abs(h)) + self.global_gain_db


def db_to_linear(db):
    return 10 ** (db / 20.0)


def linear_to_db(lin):
    if lin <= 0:
        return MIN_VOLUME_DB
    return 20 * math.log10(lin)


def volume_to_scalar(linear):
    """Linear gain -> 0..1 slider position on the -96..0 dB curve (VolumeConverter.toScalar)."""
    db = max(MIN_VOLUME_DB, linear_to_db(linear))
    return (db - MIN_VOLUME_DB) / (MAX_VOLUME_DB - MIN_VOLUME_DB)


def scalar_to_volume(scalar):
    """0..1 slider position -> linear gain (VolumeConverter.fromScalar)."""
    db = scalar * (MAX_VOLUME_DB - MIN_VOLUME_DB) + MIN_VOLUME_DB
    if db <= MIN_VOLUME_DB:
        return 0.0
    return db_to_linear(db)


def boost_to_software_gain(gain):
    """eqMac boost: gain in (1, 2] remaps linearly to software gain 1..6 (Volume.swift)."""
    if gain <= 1:
        return gain
    return 1 + (gain - 1) * (6 - 1)
