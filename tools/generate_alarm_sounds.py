#!/usr/bin/env python3
"""Generate < 30s 16-bit PCM WAV custom alarm sounds for iOS UNUserNotificationCenter."""

from __future__ import annotations

import math
import pathlib
import struct
import wave

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOUNDS_DIR = ROOT / "Resources" / "Sounds"
SAMPLE_RATE = 22050
DURATION_SEC = 24.0  # Strictly < 30.0s so iOS does not fall back to default quiet tri-tone


def write_wav(path: pathlib.Path, sample_fn) -> None:
    total_frames = int(SAMPLE_RATE * DURATION_SEC)
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(SAMPLE_RATE)
        frames = bytearray()
        for i in range(total_frames):
            t = i / SAMPLE_RATE
            val = sample_fn(t)
            clamped = max(-1.0, min(1.0, val))
            frames.extend(struct.pack("<h", int(clamped * 32767)))
        wf.writeframes(bytes(frames))


def envelope(local_t: float, pulse_len: float, attack: float = 0.012, release: float = 0.03) -> float:
    if local_t < 0.0 or local_t >= pulse_len:
        return 0.0
    if local_t < attack:
        return local_t / attack
    if local_t > pulse_len - release:
        return max(0.0, (pulse_len - local_t) / release)
    return 1.0


def urgent_low_sample(t: float) -> float:
    # Repeating 1.2s cycle: 3 urgent dual-tone pulses + short pause
    cycle = t % 1.2
    for idx, start in enumerate((0.0, 0.24, 0.48)):
        lt = cycle - start
        if 0.0 <= lt < 0.18:
            env = envelope(lt, 0.18)
            f1 = 880.0 if idx % 2 == 0 else 1046.5
            f2 = f1 * 1.5
            sig = 0.65 * math.sin(2.0 * math.pi * f1 * t) + 0.30 * math.sin(2.0 * math.pi * f2 * t)
            return 0.88 * env * sig
    return 0.0


def high_alert_sample(t: float) -> float:
    # Repeating 1.5s cycle: ascending 2-note chime
    cycle = t % 1.5
    if 0.0 <= cycle < 0.25:
        env = envelope(cycle, 0.25)
        return 0.78 * env * (0.7 * math.sin(2.0 * math.pi * 659.25 * t) + 0.3 * math.sin(2.0 * math.pi * 1318.5 * t))
    if 0.28 <= cycle < 0.60:
        env = envelope(cycle - 0.28, 0.32)
        return 0.78 * env * (0.7 * math.sin(2.0 * math.pi * 783.99 * t) + 0.3 * math.sin(2.0 * math.pi * 1567.98 * t))
    return 0.0


def signal_alert_sample(t: float) -> float:
    # Repeating 2.0s cycle: gentle two-pulse sonar ping
    cycle = t % 2.0
    if 0.0 <= cycle < 0.22:
        env = envelope(cycle, 0.22)
        return 0.65 * env * math.sin(2.0 * math.pi * 523.25 * t)
    if 0.35 <= cycle < 0.60:
        env = envelope(cycle - 0.35, 0.25)
        return 0.65 * env * math.sin(2.0 * math.pi * 587.33 * t)
    return 0.0


def main() -> int:
    write_wav(SOUNDS_DIR / "alarm_urgent.wav", urgent_low_sample)
    write_wav(SOUNDS_DIR / "alarm_high.wav", high_alert_sample)
    write_wav(SOUNDS_DIR / "alarm_signal.wav", signal_alert_sample)
    for name in ("alarm_urgent.wav", "alarm_high.wav", "alarm_signal.wav"):
        p = SOUNDS_DIR / name
        print(f"Generated {p.name}: {p.stat().st_size} bytes")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
