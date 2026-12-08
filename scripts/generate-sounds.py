#!/usr/bin/env python3
"""Generates ReelBrief's UI sounds (pure Python, no samples, so the sounds are 100% ours).

Design rules (from Not Boring's "The Sound of Software"):
  * opposite actions sound like similar opposites: Start = two notes up, Stop = the same notes down
  * frequent sounds get small variations so they never feel robotic: Flag has 5 variants
  * soft and short: mallet-like tones (fundamental + quickly-decaying overtones), no harsh clicks

Usage:  python3 scripts/generate-sounds.py [output_dir]   (default: Resources/Sounds)
Writes 16-bit 48 kHz mono WAV, then converts to .caf with afconvert when available (macOS).
"""
import math
import os
import shutil
import struct
import subprocess
import sys
import wave

RATE = 48_000


def note(name: str) -> float:
    names = {"C": -9, "C#": -8, "D": -7, "D#": -6, "E": -5, "F": -4, "F#": -3,
             "G": -2, "G#": -1, "A": 0, "A#": 1, "B": 2}
    pitch, octave = name[:-1], int(name[-1])
    return 440.0 * 2 ** ((names[pitch] + 12 * (octave - 4)) / 12)


def mallet(freq: float, dur: float, gain: float = 1.0, bright: float = 1.0, cents: float = 0.0):
    """A soft marimba/glass-like strike: sine fundamental + inharmonic overtones that die fast."""
    f = freq * 2 ** (cents / 1200)
    n = int(RATE * dur)
    partials = [(1.0, 1.0, 1.0), (2.76, 0.32 * bright, 4.0), (5.40, 0.12 * bright, 9.0), (8.93, 0.05 * bright, 16.0)]
    out = []
    for i in range(n):
        t = i / RATE
        attack = min(1.0, t / 0.004)  # 4 ms attack, no click
        s = 0.0
        for ratio, amp, decay_mul in partials:
            s += amp * math.sin(2 * math.pi * f * ratio * t) * math.exp(-t * (6.0 * decay_mul) / max(dur, 0.05))
        out.append(gain * attack * s)
    return out


def mix(length_sec: float, *events):
    """events: (start_sec, samples)."""
    buf = [0.0] * int(RATE * length_sec)
    for start, samples in events:
        o = int(start * RATE)
        for i, v in enumerate(samples):
            if o + i < len(buf):
                buf[o + i] += v
    return buf


def tail(buf, ms: float = 12.0):
    """Short fade-out so nothing ends in a click."""
    n = int(RATE * ms / 1000)
    for i in range(n):
        buf[-1 - i] *= i / n
    return buf


def normalize(buf, peak_db: float = -9.0):
    peak = max(1e-9, max(abs(v) for v in buf))
    target = 10 ** (peak_db / 20)
    return [v * target / peak for v in buf]


def write(path: str, buf):
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, v)) * 32767)) for v in buf))


def sounds():
    low, high = note("G5"), note("D6")
    yield "rec-start", normalize(tail(mix(0.42, (0.00, mallet(low, 0.30)), (0.09, mallet(high, 0.32)))), -10)
    yield "rec-stop", normalize(tail(mix(0.42, (0.00, mallet(high, 0.30)), (0.09, mallet(low, 0.34)))), -10)
    # Flag: one bright "pin" + a quieter octave-down body, with small pitch/timing differences per variant.
    # Louder than the rest: it is short and has to be heard over music while recording.
    for i, (cents, delay, bright) in enumerate([(0, 0.020, 1.0), (-35, 0.024, 0.9), (30, 0.018, 1.1), (-15, 0.026, 1.0), (45, 0.022, 0.85)]):
        pin = mallet(note("A6"), 0.16, 1.0, bright, cents)
        body = mallet(note("A5"), 0.20, 0.45, 0.6, cents)
        yield f"flag-{i + 1}", normalize(tail(mix(0.26, (0.0, pin), (delay, body))), -6)
    # Brief ready: a gentle rising major triad
    yield "brief-ready", normalize(tail(mix(0.95,
        (0.00, mallet(note("C6"), 0.55, 0.9)),
        (0.08, mallet(note("E6"), 0.55, 0.8)),
        (0.16, mallet(note("G6"), 0.70, 0.9)))), -12)
    # Problem: the same two notes as Stop, but a minor third, lower and muted
    yield "problem", normalize(tail(mix(0.5, (0.0, mallet(note("E5"), 0.32, 1.0, 0.5)), (0.12, mallet(note("C#5"), 0.38, 1.0, 0.5)))), -12)


def main():
    out_dir = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "Resources", "Sounds")
    os.makedirs(out_dir, exist_ok=True)
    afconvert = shutil.which("afconvert")
    for name, buf in sounds():
        wav = os.path.join(out_dir, f"{name}.wav")
        write(wav, buf)
        if afconvert:
            caf = os.path.join(out_dir, f"{name}.caf")
            subprocess.run([afconvert, "-f", "caff", "-d", "LEI16", wav, caf], check=True)
            os.remove(wav)
        print("wrote", name)


if __name__ == "__main__":
    main()
