#!/usr/bin/env python3
"""Synthesises the notebook's sounds (no recordings, so no licences to track).

    python3 tool/make_sounds.py

Writes assets/sounds/page_turn.wav (a leaf of paper being turned) and
assets/sounds/pen_scratch.wav (a seamless loop of a pencil on paper, played
quietly and louder the faster the pen moves).
Needs numpy.
"""
import wave
import numpy as np

RATE = 22050
rng = np.random.default_rng(7)


def lowpass(x, cutoff):
    """One-pole low-pass."""
    a = np.exp(-2 * np.pi * cutoff / RATE)
    y = np.empty_like(x)
    acc = 0.0
    for i, v in enumerate(x):
        acc = (1 - a) * v + a * acc
        y[i] = acc
    return y


def highpass(x, cutoff):
    return x - lowpass(x, cutoff)


def write(path, x, peak=0.7):
    x = x / (np.max(np.abs(x)) + 1e-9) * peak
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes((x * 32767).astype("<i2").tobytes())


def page_turn():
    n = int(RATE * 0.62)
    t = np.arange(n) / RATE
    noise = rng.standard_normal(n)
    body = highpass(lowpass(noise, 6500), 900)
    # The leaf lifts, sweeps over and settles: a swell and a long fall.
    env = np.minimum(t / 0.14, 1.0) ** 1.5 * np.exp(-np.maximum(t - 0.16, 0) * 6.5)
    # Fibres catching: the level flutters irregularly.
    flutter = 0.55 + 0.45 * lowpass(rng.standard_normal(n), 60) * 9
    flutter = np.clip(flutter, 0.15, 1.0)
    x = body * env * flutter
    # A few small clicks as the edge slips off the stack.
    for at in (0.02, 0.07, 0.11, 0.19, 0.27):
        i = int(at * RATE)
        k = highpass(rng.standard_normal(60), 2500) * np.hanning(60)
        x[i:i + 60] += k * rng.uniform(0.5, 1.0) * 1.6
    x[: int(0.004 * RATE)] *= np.linspace(0, 1, int(0.004 * RATE))
    write("assets/sounds/page_turn.wav", x)


def resonator(x, freq, q):
    """A band-pass biquad: rings briefly around [freq] after each click."""
    w0 = 2 * np.pi * freq / RATE
    alpha = np.sin(w0) / (2 * q)
    b0, b2 = alpha, -alpha
    a0, a1, a2 = 1 + alpha, -2 * np.cos(w0), 1 - alpha
    y = np.zeros_like(x)
    x1 = x2 = y1 = y2 = 0.0
    for i, v in enumerate(x):
        out = (b0 * v + b2 * x2 - a1 * y1 - a2 * y2) / a0
        y[i] = out
        x2, x1 = x1, v
        y2, y1 = y1, out
    return y


def pen_scratch():
    """Pencil on paper as it really is: thousands of tiny clicks a second,
    each a paper fibre catching the lead, not a smooth hiss."""
    loop = int(RATE * 1.6)
    fade = int(RATE * 0.2)
    n = loop + fade
    t = np.arange(n) / RATE
    # How hard the pencil presses wanders slowly.
    press = lowpass(rng.standard_normal(n), 2.5)
    press = 0.65 + 0.35 * np.clip(press / (press.std() + 1e-9) * 0.6, -1, 1)
    # Clicks arrive at random, a little faster and slower as the hand wobbles.
    rate = 2600 * (1 + 0.35 * np.sin(2 * np.pi * 7 * t + rng.uniform(0, 6))
                   + 0.25 * lowpass(rng.standard_normal(n), 12) * 8)
    hits = rng.random(n) < np.clip(rate, 200, None) / RATE
    # Most fibres are tiny, a few are loud.
    size = rng.lognormal(0.0, 1.1, n) * rng.choice([-1, 1], n)
    clicks = np.where(hits, size, 0.0) * press
    grain = resonator(clicks, 3400, 1.1) + 0.6 * resonator(clicks, 6200, 1.6)
    # The dull rub of the hand and the lead through the paper.
    rub = lowpass(rng.standard_normal(n), 650) * 0.10 * press
    x = grain / (np.abs(grain).max() + 1e-9) + rub / (np.abs(rub).max() + 1e-9) * 0.18
    ramp = np.linspace(0, 1, fade)
    x[:fade] = x[:fade] * ramp + x[loop:] * (1 - ramp)
    x = x[:loop]
    # Loudness by ear, not by the odd big click: scale by the average level
    # and squash the peaks.
    x = np.tanh(x / np.sqrt((x ** 2).mean()) * 0.38)
    write("assets/sounds/pen_scratch.wav", x, peak=0.8)


if __name__ == "__main__":
    page_turn()
    pen_scratch()
    print("done")
