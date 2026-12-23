"""Drift compensation: a PID-nudged resampling rate, after Output.swift.

Two devices run on separate crystal clocks, so the buffer slowly fills or drains.
eqMac measures the distance between the writer and the reader, and adjusts a
varispeed rate by a tiny amount every 100 ms. The rate is clamped to +/-0.2 %.
"""


class VarispeedController:
    # Constants copied from Output.swift
    CYCLES_PER_SECOND = 10
    BOUNDS = 0.002
    KP = 0.0001
    KI = 0.0
    KD = 0.0001

    def __init__(self, initial_rate=1.0):
        self.initial_rate = initial_rate
        self.rate = initial_rate
        self.low = initial_rate * (1 - self.BOUNDS)
        self.high = initial_rate * (1 + self.BOUNDS)
        self.integral = 0.0
        self.prev_error = 0.0
        self._history = []
        self._dt = 1.0 / self.CYCLES_PER_SECOND

    def update(self, target_offset, measured_offset):
        """One control tick.

        target_offset:   the desired distance between writer and reader (safetyOffset).
        measured_offset: the most recent measured distance (lastSafetyOffset).
        Returns the new rate.
        """
        self._history.insert(0, measured_offset)
        if len(self._history) > self.CYCLES_PER_SECOND:
            del self._history[self.CYCLES_PER_SECOND:]
        average = sum(self._history) / len(self._history)

        error = 1.0 - target_offset / average
        p = self.KP * error
        self.integral += error * self._dt
        i = self.KI * self.integral
        d = self.KD * (error - self.prev_error) / self._dt
        self.prev_error = error

        new_rate = self.rate + (p + i + d)
        self.rate = min(max(new_rate, self.low), self.high)
        return self.rate

    def reset(self):
        self.rate = self.initial_rate
        self.integral = 0.0
        self.prev_error = 0.0
        self._history = []
