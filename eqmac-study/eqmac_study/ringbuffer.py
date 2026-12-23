"""Time-indexed circular buffer, after eqMac's shared CircularBuffer.swift.

Samples are addressed by absolute sample time, not by a write cursor. This lets a
producer (the Engine's render callback) and a consumer (the Output's render callback)
run on different threads at different cadences, while the consumer asks for
"the samples at time t". This educational version is single-threaded and does
the work per-sample; eqMac does it with block memcpy and atomic bounds.
"""


class RingBufferError(Exception):
    pass


class TimeIndexedRingBuffer:
    def __init__(self, channels, capacity):
        self.channels = channels
        self.capacity = capacity
        self._data = [[0.0] * capacity for _ in range(channels)]
        # Valid window of absolute sample times: [start, end)
        self.start = 0
        self.end = 0

    def write(self, block, start):
        """Write block (list of channel lists, all equal length) at sample time `start`."""
        if len(block) != self.channels:
            raise RingBufferError("channel count mismatch")
        n = len(block[0])
        if any(len(ch) != n for ch in block):
            raise RingBufferError("ragged channels")
        if n == 0:
            return
        if n > self.capacity:
            raise RingBufferError("block larger than buffer capacity")

        # Going backwards in time: discard everything (matches CircularBuffer.write).
        if start < self.end:
            self.start = start
            self.end = start
        # Advance the window so it never spans more than `capacity` samples.
        end = start + n
        if end - self.start > self.capacity:
            self.start = end - self.capacity

        # Zero any skipped gap so stale data is never replayed.
        if start > self.end:
            for t in range(self.end, start):
                self._zero_at(t)

        for i in range(n):
            t = start + i
            slot = t % self.capacity
            for c in range(self.channels):
                self._data[c][slot] = block[c][i]

        self.end = max(self.end, end)

    def read(self, from_time, n):
        """Return `n` frames per channel starting at `from_time`.

        Samples outside the valid window are silence, as in CircularBuffer.read.
        """
        out = [[0.0] * n for _ in range(self.channels)]
        for i in range(n):
            t = from_time + i
            if self.start <= t < self.end:
                slot = t % self.capacity
                for c in range(self.channels):
                    out[c][i] = self._data[c][slot]
        return out

    def _zero_at(self, t):
        slot = t % self.capacity
        for c in range(self.channels):
            self._data[c][slot] = 0.0
