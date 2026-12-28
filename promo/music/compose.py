"""Myta promo score: 120 BPM (beat = 0.5 s = 30 video frames). Every hit sits on the grid.
Pure synthesis, no samples. Writes music/score.wav (48 kHz stereo)."""
import os
import numpy as np
from scipy import signal
from scipy.io import wavfile

SR = 48000
BEAT = 0.5
BAR = 2.0
LEN = 23.0
N = int(LEN * SR)
rng = np.random.default_rng(7)

# visual events (seconds), mirrored from src/Promo.tsx
DROP = 2.0          # hook -> import
DONE = 5.0          # import turns green
CUTS = [7.0, 11.0, 15.0]   # import->settings, settings->features, features->devices
CARDS = [11.5 + 0.25 * i for i in range(6)]
LOGO = 18.0
GROOVE_END = 18.0

L = np.zeros(N); R = np.zeros(N)    # ducked bus
DL = np.zeros(N); DR = np.zeros(N)  # straight bus
SL = np.zeros(N); SR_ = np.zeros(N)  # reverb send
DUCK = np.ones(N)


def hz(m): return 440.0 * 2 ** ((m - 69) / 12)
def tt(n): return np.arange(n) / SR
def lp(x, fc, o=2): b, a = signal.butter(o, min(fc, SR / 2 - 100) / (SR / 2), 'low'); return signal.lfilter(b, a, x)
def hp(x, fc, o=2): b, a = signal.butter(o, fc / (SR / 2), 'high'); return signal.lfilter(b, a, x)


def add(x, start, gain=1.0, pan=0.0, send=0.0, straight=False):
    s = int(round(start * SR))
    if s >= N or s < 0: return
    x = x[: N - s]
    gl, gr = gain * np.cos((pan + 1) * np.pi / 4), gain * np.sin((pan + 1) * np.pi / 4)
    bl, br = (DL, DR) if straight else (L, R)
    bl[s:s + len(x)] += x * gl; br[s:s + len(x)] += x * gr
    SL[s:s + len(x)] += x * gl * send; SR_[s:s + len(x)] += x * gr * send


def env(n, a, r):
    e = np.ones(n); ai, ri = max(int(a * SR), 1), max(int(r * SR), 1)
    e[:ai] = np.linspace(0, 1, ai); e[-ri:] *= np.linspace(1, 0, ri); return e


def saw(f, n, cents):
    ph = np.cumsum(np.full(n, f * 2 ** (cents / 1200) / SR)) + rng.random()
    return 2 * (ph % 1) - 1


CH = {'F': [53, 57, 60, 64], 'Am': [57, 60, 64, 67], 'C': [48, 55, 62, 64], 'G': [55, 59, 62, 67]}
ROOT = {'F': 41, 'Am': 45, 'C': 36, 'G': 43}
PROG = ['F', 'F', 'Am', 'C', 'G', 'F', 'Am', 'C', 'G', 'C', 'C', 'C']  # one per bar

# pad
for i, ch in enumerate(PROG):
    st = i * BAR; dur = min(BAR + 0.4, LEN - st) if i < len(PROG) - 1 else LEN - st
    n = int(dur * SR)
    for m in CH[ch]:
        v = sum(saw(hz(m), n, c) for c in (-8, -2, 5, 11)) / 4
        v = hp(lp(v, 1300 if st < GROOVE_END else 1000), 140)
        add(v * env(n, 0.6 if i == 0 else 0.15, 0.5), st, 0.08, ((m * 37) % 11) / 11 - 0.5, send=0.55)

# kick: every beat, DROP..GROOVE_END, no gaps
def kick():
    n = int(0.4 * SR); t = tt(n)
    x = np.sin(2 * np.pi * np.cumsum(45 + 90 * np.exp(-t * 30)) / SR) * np.exp(-t * 8)
    return np.tanh(1.6 * (x + hp(rng.standard_normal(n), 3000) * np.exp(-t * 400) * 0.2))
K = kick()
for b in np.arange(DROP, GROOVE_END - 1e-6, BEAT):
    add(K, b, 0.42, straight=True)
    s = int(b * SR); dn = int(0.26 * SR)
    DUCK[s:s + dn] = np.minimum(DUCK[s:s + dn], 1 - 0.5 * np.exp(-np.linspace(0, 5, dn)))

# bass: 8ths on the root
for i, ch in enumerate(PROG):
    for k in range(8):
        st = i * BAR + k * BEAT / 2
        if not (DROP <= st < GROOVE_END): continue
        n = int(BEAT / 2 * 0.9 * SR); t = tt(n); f = hz(ROOT[ch])
        x = np.tanh(1.3 * (np.sin(2 * np.pi * f * t) + 0.35 * np.sin(4 * np.pi * f * t))) * env(n, 0.004, 0.04)
        add(x, st, 0.09 if k % 2 else 0.065)

# hats on offbeats, clap on 2 & 4 after the first cut
for b in np.arange(DROP, GROOVE_END - 1e-6, BEAT):
    n = int(0.07 * SR); t = tt(n)
    add(hp(rng.standard_normal(n), 8000) * np.exp(-t * 70), b + BEAT / 2, 0.07, pan=0.2, send=0.1, straight=True)
    if b >= CUTS[0] and round(b / BEAT) % 2 == 1:
        n2 = int(0.22 * SR)
        c = signal.lfilter(*signal.butter(2, [900 / (SR / 2), 2400 / (SR / 2)], 'band'), rng.standard_normal(n2)) * np.exp(-tt(n2) * 24)
        add(c, b, 0.15, send=0.3, straight=True)

# arp: 16ths from the first cut
def pluck(f, n):
    t = tt(n); return (np.sin(2 * np.pi * f * t) + 0.3 * np.sin(4 * np.pi * f * t)) * np.exp(-t * 10)
for i, ch in enumerate(PROG):
    notes = [m + 12 for m in CH[ch]]
    for k in range(16):
        st = i * BAR + k * BEAT / 4
        if not (CUTS[0] <= st < GROOVE_END): continue
        m = notes[[0, 2, 1, 3, 2, 0, 1, 3][k % 8]]
        add(pluck(hz(m), int(0.35 * SR)), st, 0.085 if k % 4 == 0 else 0.06, pan=0.5 * np.sin(k), send=0.4)

def bell(f, n):
    t = tt(n)
    return sum(a * np.sin(2 * np.pi * f * r * t) * np.exp(-t * d) for r, a, d in ((1, 1, 2.4), (2.01, 0.4, 3.6), (3.0, 0.2, 5))) * (1 - np.exp(-t * 400))

add(bell(hz(84), int(2 * SR)), DONE, 0.1, 0.1, send=0.7, straight=True)
add(bell(hz(91), int(2 * SR)), DONE, 0.05, -0.2, send=0.7, straight=True)
for j, (c, m) in enumerate(zip(CARDS, [72, 76, 79, 81, 84, 88])):
    add(bell(hz(m), int(1.2 * SR)), c, 0.055, -0.5 + j * 0.2, send=0.6, straight=True)

# transitions: short noise swell into each cut (one beat), soft air hit on it
def swell(dur):
    n = int(dur * SR); t = tt(n)
    return lp(hp(rng.standard_normal(n), 1500) * (t / dur) ** 3, 9000)
def air():
    n = int(0.8 * SR); t = tt(n)
    return lp(rng.standard_normal(n), 5000) * np.exp(-t * 7)
def boom():
    n = int(2 * SR); t = tt(n)
    return np.tanh(1.4 * np.sin(2 * np.pi * np.cumsum(38 + 55 * np.exp(-t * 9)) / SR) * np.exp(-t * 2.2))

add(boom(), DROP, 0.3, send=0.4, straight=True)
add(boom(), LOGO, 0.26, send=0.6, straight=True)
for j, m in enumerate([60, 67, 71, 74, 79, 83]):
    add(bell(hz(m), int(4 * SR)), LOGO + j * BEAT / 4, 0.045, -0.6 + j * 0.24, send=0.85, straight=True)

# reverb
irn = int(2.4 * SR)
def ir():
    x = rng.standard_normal(irn) * np.exp(-tt(irn) * 2.6); return lp(x, 6000) / np.sqrt((x ** 2).sum())
mixL = L * DUCK + DL + signal.fftconvolve(SL, ir())[:N] * 0.5
mixR = R * DUCK + DR + signal.fftconvolve(SR_, ir())[:N] * 0.5
fade = np.clip(tt(N) / 0.03, 0, 1) * np.clip((LEN - tt(N)) / 1.8, 0, 1) ** 1.5
mix = np.stack([mixL * fade, mixR * fade], 1)
mix = np.tanh(mix * 1.4) / 1.4
mix /= np.abs(mix).max() / 0.89
wavfile.write(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'score.wav'), SR, (mix * 32767).astype(np.int16))
print('wrote score.wav', LEN, 's')
