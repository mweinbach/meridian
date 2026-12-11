"""Synthesize Breakwater's original mono point sources. No sampled recordings.

With NumPy and SciPy installed, run from the project directory using
python3 Scripts/HarborAudio.py Sound
Append --one-shots to render just the three interactive cues.
Meridian applies distance filtering, stereo panning and room response at runtime.
"""

import argparse
from pathlib import Path
import wave

import numpy as np
from scipy.signal import butter, fftconvolve, sosfilt


RATE = 48_000
TAU = 2 * np.pi
rng = np.random.default_rng(295813)


def time(seconds):
    return np.arange(round(seconds * RATE)) / RATE


def put(track, when, sound):
    start = round(when * RATE)
    track[start:start + len(sound)] += sound


def band(signal, low, high):
    return sosfilt(butter(2, [low, high], 'bandpass', fs=RATE, output='sos'), signal)


def noise(t, low, high):
    n = band(rng.normal(size=len(t)), low, high)
    return n / np.std(n)


def drift(t, speed):
    # Independent pressure and speed fluctuations, with continuous transitions.
    knots = np.arange(int(t[-1] * speed) + 2)
    return np.interp(t * speed, knots, rng.normal(size=len(knots)))


def fade(t, attack, decay):
    return -np.expm1(-t / attack) * np.exp(-t / decay)


def reflections(sound, length, color, level):
    # Scattered returns off the quay and the opposite shore. No indoor reverb.
    t = time(length)
    scatter = noise(t, 85, color) * fade(t, length * .034, length * .148)
    scatter[:round(.021 * RATE)] = 0
    wet = fftconvolve(sound, scatter / np.linalg.norm(scatter))
    wet *= level * np.linalg.norm(sound) / np.linalg.norm(wet)
    wet[:len(sound)] += sound
    return wet


def impact(modes, pitch, contact, split=0):
    # Each row describes a resonant frequency, strength and e-fold decay time.
    t = time(7 * max(decay for _, _, decay in modes))
    out = np.zeros_like(t)
    for hz, strength, decay in modes:
        phase = TAU * hz * pitch * t
        strength *= rng.uniform(.82, 1.18)
        vibration = np.sin(phase)
        if split:
            vibration += .58 * np.sin(phase * (1 + split * rng.uniform(.5, 1.6)))
        out += strength * vibration * fade(t, contact, decay)
    tap = time(.055)
    put(out, 0, .44 * noise(tap, 380, min(8100, 5 / contact)) * fade(tap, contact, .006))
    return out


def strain(duration, rate, pitch):
    # Stick-slip friction. The line catches, accelerates and releases as the
    # load comes off. Irregular slips excite the same timber as the initial hit.
    t = time(duration)
    load = np.sin(np.pi * t / duration) ** .72
    speed = rate * (.18 + .82 * load) * (1 + .18 * drift(t, 23))
    slip = np.diff(np.floor(np.cumsum(speed) / RATE), prepend=0)
    force = slip * load * rng.uniform(.34, 1.21, size=len(t))
    body = impact([(153, .59, .029), (329, .51, .016), (537, .33, .014),
                   (845, .17, .009), (1236, .08, .006)], pitch, .0014)
    result = fftconvolve(force, body)
    result[:len(t)] += .072 * load * noise(t, 110, 1800)
    return result


def fenders():
    out = np.zeros(round(21.287 * RATE))
    timber = [(82, .81, .078), (146, .83, .054), (258, .51, .032),
              (373, .36, .025), (628, .15, .018), (1130, .09, .009)]
    for when, level, length, speed in [(.66, .45, .53, 57), (3.15, .89, .78, 80),
                                       (8.27, .37, .32, 46), (10.54, .61, .67, 68),
                                       (15.18, .96, .48, 39), (19.24, .45, .86, 72)]:
        pitch = rng.uniform(.84, 1.13)
        put(out, when, level * impact(timber, pitch, .0024))
        put(out, when + .041, level * .42 * strain(length, speed, pitch))
        if level > .55:
            put(out, when + length * .77, level * .44 * impact(timber, pitch * .94, .004))
    return out


def tackle():
    out = np.zeros(round(24.613 * RATE))
    ring = [(417, .32, .044), (793, .45, .053), (1337, .79, .069),
            (1849, .5, .043), (2920, .38, .03), (3814, .19, .019), (5495, .07, .011)]
    for when, level, contacts in [(1.97, .58, 3), (5.87, .95, 5), (11.48, .34, 2),
                                  (14.02, .69, 4), (22.2, .43, 3)]:
        put(out, when - .09, level * .22 * strain(.32, 35, 1.6))
        for i in range(contacts):
            pitch = rng.choice([.88, 1.04, 1.37]) * rng.uniform(.99, 1.012)
            strike = impact(ring, pitch, .00038, .009)
            put(out, when, level * rng.uniform(.46, 1) * .89**i * strike)
            when += rng.uniform(.028, .144)
    return out


def buoy():
    out = np.zeros(round(30.791 * RATE))
    bronze = [(182.3, .46, .64), (355, .79, .49), (427.8, .47, .34),
              (547.5, .32, .29), (724, .73, .4), (1068, .4, .223),
              (1360, .24, .15), (1917, .18, .093), (2434, .12, .066),
              (3302, .07, .052), (4010, .04, .038)]
    for when, strength in [(4.29, .85), (5.04, .26), (12.83, .46),
                           (19.33, .91), (19.82, .35), (25.41, .3)]:
        bell = impact(bronze, 1, .00091, .0028)
        put(out, when, strength * reflections(bell, .58, 2300, .18))
    return out


WASHES = [(.22, .68, 2.32), (2.55, .3, 1.82), (3.89, .87, 2.46),
          (6.62, .39, 2.17), (8.19, 1, 2.53), (11.1, .61, 2.92)]


def wash():
    out = np.zeros(round(14.173 * RATE))
    # Short impacts under the landing, followed by draining water and small
    # rising bubble resonances. Broad open-air surf comes from the simulation.
    for when, level, length in WASHES:
        t = time(length)
        wash = fade(t, .115, length / 4.1) * np.clip(1 + .32 * drift(t, 10), .2, 2)
        lap = wash * (.55 * noise(t, 73, 301) + .28 * noise(t, 360, 900))
        lap += .24 * fade(t, .18, .49) * noise(t, 720, 3310)
        lap += .35 * fade(t, .009, .101) * noise(t, 170, 1600)
        for _ in range(round(length * 102)):
            start = rng.beta(1.35, 3.46) * (length - .105)
            hz = np.exp(rng.uniform(np.log(275), np.log(4350)))
            b = time(.102)
            phase = TAU * hz * b * (1 + rng.uniform(.35, 3.2) * b)
            bubble = np.sin(phase) * fade(b, .00054, 6.13 / (hz + 236))
            put(lap, start, rng.uniform(.04, .47) * bubble)
        lap *= np.clip((length - t) / .21, 0, 1)
        put(out, when, level * lap)
    return out


def contact_loop(samples):
    # Crossfade the active portions of the six takes into a continuous bed.
    # Keep the bubble detail but let in-engine wave pressure set the envelope.
    block = round(RATE * .08)
    hop, overlap = 13 * block, 2 * block
    loop = np.zeros(hop * len(WASHES))
    angle = np.linspace(0, np.pi / 2, overlap)
    indexes = np.arange(hop + overlap)
    for i, (when, _, _) in enumerate(WASHES):
        grain = samples[round((when + .035) * RATE) + indexes]
        rms = np.sqrt((grain.reshape(-1, block) ** 2).mean(axis=1))
        grain /= np.interp(indexes, (np.arange(len(rms)) + .5) * block, rms)
        grain[:overlap] *= np.sin(angle)
        grain[-overlap:] *= np.cos(angle)
        loop[(i * hop + indexes) % len(loop)] += grain
    return .68 * np.tanh(loop * .132)


def horn():
    # A diaphragm driven by an air valve. Low pressure at either end makes
    # the pitch sag. Slow flutter and turbulent breath ride the same envelope.
    out = np.zeros(round(39.827 * RATE))
    t = time(3.48)
    pressure = np.interp(t, [0, .053, .156, .41, 1.49, 2.52, 2.7, 2.81, 3.02, 3.48],
                         [0, .08, .77, .98, 1, .97, .89, .52, 0, 0])
    pressure *= 1 + .023 * drift(t, 15) + .012 * drift(t, 66)
    hz = 82.6 + 23.7 * pressure + .85 * drift(t, 3) + .3 * np.sin(TAU * 12.9 * t)
    phase = TAU * np.cumsum(hz) / RATE
    tone = np.zeros_like(t)
    for i, level in enumerate([.83, 1, .61, .35, .26, .24, .17, .081,
                               .037, .061, .032, .025, .018, .01], 1):
        jitter = .013 * i * drift(t, 180)
        tone += level * np.sin(phase * i + jitter + rng.uniform(0, TAU))
    tone += .13 * np.sin(phase / 2) * (1 + .38 * drift(t, 8))
    tone *= pressure * (1 + .061 * drift(t, 25) + .064 * np.sin(phase / 7.34))
    breath = .081 * noise(t, 110, 680) + .042 * noise(t, 490, 1650)
    air = np.interp(t, [0, .071, .38, 2.59, 2.86, 3.48], [0, 2, .55, .52, 1.65, 0])
    blast = band(np.tanh(.79 * tone) + air * breath, 49, 1590)
    # Wait for the opening roll of thunder to clear.
    put(out, 16.27, reflections(blast, 2.72, 905, .29))
    put(out, 16.74, .105 * band(blast, 85, 596))
    return out


def gulls():
    out = np.zeros(round(33.479 * RATE))
    # Two distant phrases. Pitch, turbulent airflow and throat resonances
    # change during each cry, with an unstable lower register at the tail.
    for when, level, duration, pitch in [(6.38, .71, .685, 1030), (7.21, .46, .31, 902),
                                         (21.97, .81, .55, 923), (22.6, .47, .43, 952),
                                         (23.24, .34, .26, 891)]:
        t = time(duration)
        u = t / duration
        hz = pitch * np.interp(u, [0, .085, .26, .47, .78, .92, 1],
                               [.58, .8, 1.02, .982, .81, .62, .56])
        flutter = .016 * np.sin(TAU * (24 * t + 5 * t * t))
        hz *= 1 + flutter + .021 * drift(t, 48) + .007 * drift(t, 305)
        phase = TAU * np.cumsum(hz) / RATE
        voice = np.sin(phase) + .59 * np.sin(2 * phase + .6) + .3 * np.sin(3 * phase + 1.5)
        rough = .32 * np.sin(phase * .5) + .59 * np.sin(phase * 1.5 + .21)
        voice += rough * np.clip((u - .3) * 2, 0, 1)
        voice += .29 * noise(t, 950, 2930)
        voice *= np.sin(np.pi * u**.72)**.84 * (1 + .19 * drift(t, 67))
        cry = band(voice, 490, 2950)
        put(out, when, level * reflections(cry, .92, 2850, .32))
    return out


def watch_bell():
    # A short clapper contact excites the rim. Slightly split bronze modes
    # beat against one another as the higher partials die away.
    return impact([(396.2, .47, .467), (792.6, .91, .444), (947.3, .43, .338),
                   (1217, .32, .24), (1603, .75, .306), (2227, .36, .155),
                   (2774, .24, .108), (3337, .21, .11), (4315, .16, .06),
                   (5392, .12, .037), (6845, .051, .024)], 1, .00042, .0027)


def door_roll():
    t = time(.9)
    speed = np.interp(t, [0, .041, .165, .4, .54, .64, .665], [0, .52, .96, 1, .88, .37, 0])
    travel = np.cumsum(speed) / RATE
    # A pair of worn wheels load the track unevenly as the door accelerates.
    load = speed * (1 + .18 * drift(t, 24) + .15 * np.sin(TAU * 12.4 * travel))
    timber = [(89, .74, .032), (162, .58, .026), (255, .47, .019), (427, .3, .012)]
    rail = [(321, .45, .019), (655, .37, .017), (1120, .23, .011), (1832, .17, .009)]
    out = load * (.13 * noise(t, 65, 234) + .036 * noise(t, 730, 2820))
    for turns, phase in [(12.4, .39), (14.7, .78)]:
        contacts = np.diff(np.floor(travel * turns + phase), prepend=0)
        force = load * (contacts * rng.uniform(.3, .54, len(t)) + .008 * rng.normal(size=len(t)))
        wheel = impact(rail, rng.uniform(.93, 1.08), .00072)
        out += fftconvolve(force, wheel)[:len(t)]
    put(out, 0, .27 * impact(timber, 1.03, .0017))
    put(out, .658, .57 * impact(timber, .96, .0022))
    put(out, .672, .15 * impact(rail, .98, .00064))
    return out


def relay():
    # The spring releases, the catch seats against brass and the lever rebounds.
    out = np.zeros(round(.16 * RATE))
    spring = [(684, .35, .009), (1823, .54, .012), (2971, .39, .008), (4728, .24, .005)]
    latch = [(348, .46, .015), (829, .68, .013), (1386, .67, .011),
             (2334, .48, .009), (3310, .3, .007), (5811, .15, .004)]
    put(out, 0, .39 * impact(spring, 1, .00023))
    put(out, .009, impact(latch, 1, .00029))
    put(out, .027, .22 * impact(spring, .86, .00033))
    return out


def write(path, source, ticks=None, *, contact=False):
    samples = band(source, 39, 8100)
    if ticks:
        # Align the cue to whole simulation ticks with 10 ms of silence at each end.
        clip = np.zeros(round(ticks * RATE / 60))
        n = min(len(samples), len(clip) - 960)
        clip[480:480 + n] = samples[:n]
        clip[480 + n - 960:480 + n] *= .5 + .5 * np.cos(np.linspace(0, np.pi, 960))
        samples = clip
    samples *= .68 / np.max(np.abs(samples))
    # Quantize only the active tails. Preserve digital silence across seams.
    active = np.abs(samples) > .5 / 32768
    samples[active] += rng.triangular(-1, 0, 1, np.count_nonzero(active)) / 32768
    if contact:
        samples = contact_loop(samples)
    pcm = np.rint(samples * 32768).astype('<i2')
    if not contact:
        assert not pcm[:480].any() and not pcm[-480:].any()
    with wave.open(str(path), 'wb') as wav:
        wav.setparams((1, 2, RATE, len(pcm), 'NONE', 'not compressed'))
        wav.writeframes(pcm.tobytes())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--one-shots', action='store_true')
    args = parser.parse_args()
    directory = args.directory
    directory.mkdir(parents=True, exist_ok=True)
    if not args.one_shots:
        for name, source in [('Fenders', fenders), ('Hoist', tackle), ('BellBuoy', buoy),
                             ('PileWash', wash), ('NorthLight', horn), ('Gulls', gulls)]:
            write(directory / (name + '.wav'), source(), contact=source is wash)
    rng = np.random.default_rng(1940)
    for name, source, ticks in [('WatchBell', watch_bell, 200), ('DoorRoll', door_roll, 46),
                                ('Relay', relay, 10)]:
        write(directory / (name + '.wav'), source(), ticks)
