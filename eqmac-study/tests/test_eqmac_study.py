import math
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from eqmac_study.dsp import (  # noqa: E402
    EQ_FREQUENCIES,
    ParametricEqualizer,
    boost_to_software_gain,
    db_to_linear,
    peaking_biquad,
    scalar_to_volume,
    volume_to_scalar,
)
from eqmac_study.ringbuffer import TimeIndexedRingBuffer  # noqa: E402
from eqmac_study.varispeed import VarispeedController  # noqa: E402

SR = 48000


class EqualizerTests(unittest.TestCase):
    def test_zero_gain_is_bypass(self):
        eq = ParametricEqualizer(SR)
        sig = [math.sin(2 * math.pi * 1000 * n / SR) for n in range(512)]
        out = eq.process(sig)
        self.assertTrue(all(abs(a - b) < 1e-9 for a, b in zip(sig, out)))

    def test_peak_gain_at_centre_matches_request(self):
        for gain in (6.0, -6.0, 12.0):
            f = peaking_biquad(SR, 1000, gain, q=1.414)
            mag = abs(f.response(1000, SR))
            self.assertAlmostEqual(20 * math.log10(mag), gain, places=3)

    def test_ten_bands_are_the_eqmac_frequencies(self):
        self.assertEqual(EQ_FREQUENCIES, [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        eq = ParametricEqualizer(SR)
        self.assertEqual(len(eq.gains_db), 10)

    def test_boosting_one_band_raises_only_that_region(self):
        eq = ParametricEqualizer(SR)
        eq.set_gain(0, 9.0)  # 32 Hz band
        self.assertGreater(eq.magnitude_db(32), 8.0)
        self.assertLess(abs(eq.magnitude_db(4000)), 0.5)

    def test_global_gain_applies(self):
        eq = ParametricEqualizer(SR, global_gain_db=-6.0)
        out = eq.process([1.0, 1.0])
        self.assertAlmostEqual(out[0], db_to_linear(-6.0), places=9)

    def test_disabled_passes_through(self):
        eq = ParametricEqualizer(SR)
        eq.set_gain(5, 12)
        eq.enabled = False
        self.assertEqual(eq.process([0.5, -0.5]), [0.5, -0.5])


class VolumeTests(unittest.TestCase):
    def test_scalar_round_trip(self):
        for s in (0.0, 0.25, 0.5, 0.9, 1.0):
            self.assertAlmostEqual(volume_to_scalar(scalar_to_volume(s)), s, places=6)

    def test_full_scale_is_unity(self):
        self.assertAlmostEqual(scalar_to_volume(1.0), 1.0)

    def test_bottom_of_scale_is_silence(self):
        self.assertEqual(scalar_to_volume(0.0), 0.0)

    def test_boost_mapping(self):
        self.assertEqual(boost_to_software_gain(0.5), 0.5)
        self.assertEqual(boost_to_software_gain(1.0), 1.0)
        self.assertAlmostEqual(boost_to_software_gain(2.0), 6.0)


class RingBufferTests(unittest.TestCase):
    def test_write_then_read(self):
        rb = TimeIndexedRingBuffer(channels=2, capacity=16)
        rb.write([[1, 2, 3], [4, 5, 6]], start=0)
        self.assertEqual(rb.read(0, 3), [[1, 2, 3], [4, 5, 6]])

    def test_wraparound_keeps_latest_window(self):
        rb = TimeIndexedRingBuffer(channels=1, capacity=8)
        for block_start in range(0, 24, 4):
            rb.write([[float(block_start + i) for i in range(4)]], start=block_start)
        # Only the last 8 samples remain valid.
        self.assertEqual(rb.read(16, 8), [[16.0, 17.0, 18.0, 19.0, 20.0, 21.0, 22.0, 23.0]])
        # Older times read as silence.
        self.assertEqual(rb.read(0, 4), [[0.0, 0.0, 0.0, 0.0]])

    def test_gap_is_zero_filled(self):
        rb = TimeIndexedRingBuffer(channels=1, capacity=8)
        rb.write([[1.0, 1.0]], start=0)
        rb.write([[2.0, 2.0]], start=6)  # samples 2..5 were skipped
        self.assertEqual(rb.read(0, 8), [[1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 2.0, 2.0]])

    def test_going_backwards_resets_window(self):
        rb = TimeIndexedRingBuffer(channels=1, capacity=8)
        rb.write([[1.0, 2.0, 3.0]], start=0)
        rb.write([[9.0]], start=1)
        self.assertEqual(rb.read(1, 1), [[9.0]])
        self.assertEqual(rb.read(2, 1), [[0.0]])

    def test_oversized_block_rejected(self):
        rb = TimeIndexedRingBuffer(channels=1, capacity=4)
        with self.assertRaises(Exception):
            rb.write([[0.0] * 5], start=0)


class VarispeedTests(unittest.TestCase):
    def test_rate_stays_inside_clamp(self):
        vs = VarispeedController(initial_rate=1.0)
        for _ in range(10_000):
            vs.update(target_offset=100.0, measured_offset=1e9)  # wildly wrong input
        self.assertLessEqual(vs.rate, vs.high + 1e-12)
        self.assertGreaterEqual(vs.rate, vs.low - 1e-12)

    def test_on_target_keeps_rate(self):
        vs = VarispeedController(initial_rate=1.0)
        for _ in range(50):
            vs.update(target_offset=100.0, measured_offset=100.0)
        self.assertAlmostEqual(vs.rate, 1.0, places=9)

    def test_reset_restores_initial_rate(self):
        vs = VarispeedController(initial_rate=1.0)
        vs.update(100.0, 120.0)
        vs.reset()
        self.assertEqual(vs.rate, 1.0)


if __name__ == "__main__":
    unittest.main()
