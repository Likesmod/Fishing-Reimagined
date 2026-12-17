# Generates scripts/fishing_business_sounds/bag_rustle.wav: an ORIGINAL, procedurally made bag rustle (no game audio, no third-party sample).
# Mono, 22.05 kHz, 16-bit, about 0.6 s: a soft cloth swish plus a cluster of short crinkles that thickens and thins out. Fixed random seed, so the same file is produced every time.
# Run: python tools/make_bag_rustle.py [output.wav]      (needs numpy)
import sys, wave
import numpy as np
SR, DUR = 22050, 0.62
rng = np.random.default_rng(3605)
n = int(SR * DUR)
t = np.arange(n) / SR

def band(x, lo, hi):
    f = np.fft.rfft(x); fr = np.fft.rfftfreq(len(x), 1 / SR)
    f[(fr < lo) | (fr > hi)] = 0
    return np.fft.irfft(f, len(x))

# 1. cloth swish: band-limited noise with a slow rise and a fall
swish = band(rng.standard_normal(n), 250, 2600)
env = np.minimum(1, t / 0.12) * np.exp(-np.maximum(0, t - 0.20) * 5.0)
swish = swish / np.abs(swish).max() * env * 0.35

# 2. crinkles: short high-band noise bursts, dense in the middle of the sound
crinkle = np.zeros(n)
for _ in range(34):
    c = rng.beta(2.2, 2.6) * (DUR - 0.05)             # centre of the cluster around 0.3 s
    L = int(rng.uniform(0.003, 0.011) * SR)
    s0 = int(c * SR)
    if s0 + L >= n: continue
    burst = band(rng.standard_normal(L * 4), 1400, 6500)[:L]
    burst *= np.exp(-np.arange(L) / (L * 0.35)) * rng.uniform(0.25, 1.0)
    crinkle[s0:s0 + L] += burst
crinkle = crinkle / np.abs(crinkle).max() * 0.55

x = swish + crinkle
x *= np.minimum(1, t / 0.01) * np.minimum(1, (DUR - t) / 0.06)   # no clicks at the ends
x = x / np.abs(x).max() * 0.6                                      # peak about -4.4 dBFS
pcm = (x * 32767).astype("<i2")
out = sys.argv[1] if len(sys.argv) > 1 else "scripts/fishing_business_sounds/bag_rustle.wav"
with wave.open(out, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(pcm.tobytes())
print("wrote", out, len(pcm), "samples")
