#!/usr/bin/env python3
"""Optional tool for fitting the GZ302 speaker presets from an ASUS Dolby profile.

Usage: python3 -I audio/fit_presets.py path/to/profile.xml > presets.json

Requires NumPy and SciPy. The installer uses the checked-in presets. Keep the
vendor XML outside the repository. Only the static frequency response is fitted.
"""
import json
import sys
import xml.etree.ElementTree as ET

import numpy as np
from scipy.optimize import least_squares
from scipy.signal import sosfreqz

FS = 48000.0
PRESETS = ("dynamic", "movie", "music", "game", "voice")


def speaker_filters(vl):
    if vl.find("speaker-peq-enable").get("value") != "1":
        raise ValueError("Expected enabled speaker EQ")
    filters = []
    for band in vl.find("speaker-peq-filters"):
        if band.get("speaker") != "0" or band.get("enabled") != "1":
            continue
        if band.get("type") != "1":
            raise ValueError("Expected peaking filters")
        filters.append({"type": "peaking", "f": float(band.get("f0")),
                        "q": float(band.get("q")), "g": float(band.get("gain"))})
    return filters


# RBJ cookbook biquads, matching PipeWire's builtin bq_* filters.
def biquad(kind, f, q, g):
    a = 10 ** (g / 40.0)
    w = 2 * np.pi * f / FS
    cw, sw = np.cos(w), np.sin(w)
    al = sw / (2 * q)
    if kind == "peaking":
        b = [1 + al * a, -2 * cw, 1 - al * a]
        den = [1 + al / a, -2 * cw, 1 - al / a]
    elif kind == "lowshelf":
        s = 2 * np.sqrt(a) * al
        b = [a * ((a + 1) - (a - 1) * cw + s), 2 * a * ((a - 1) - (a + 1) * cw), a * ((a + 1) - (a - 1) * cw - s)]
        den = [(a + 1) + (a - 1) * cw + s, -2 * ((a - 1) + (a + 1) * cw), (a + 1) + (a - 1) * cw - s]
    elif kind == "highshelf":
        s = 2 * np.sqrt(a) * al
        b = [a * ((a + 1) + (a - 1) * cw + s), -2 * a * ((a - 1) + (a + 1) * cw), a * ((a + 1) + (a - 1) * cw - s)]
        den = [(a + 1) - (a - 1) * cw + s, 2 * ((a - 1) - (a + 1) * cw), (a + 1) - (a - 1) * cw - s]
    elif kind == "highpass":
        b = [(1 + cw) / 2, -(1 + cw), (1 + cw) / 2]
        den = [1 + al, -2 * cw, 1 - al]
    else:
        raise ValueError(kind)
    return np.array(b + den) / den[0]


def response_db(sections, grid):
    if not sections:
        return np.zeros_like(grid)
    sos = np.array([biquad(s["type"], s["f"], s["q"], s.get("g", 0.0)) for s in sections])
    _, h = sosfreqz(sos, worN=grid, fs=FS)
    return 20 * np.log10(np.abs(h) + 1e-12)


def fit_progressive(freqs, curve_db, grid, n_peaks=7):
    """Add peaks at the largest remaining error, then refit every section."""
    target = np.interp(np.log10(grid), np.log10(freqs), curve_db)
    offset0 = float(np.median(curve_db))

    def solve(secs_init, off_init, ridge_g=0.01):
        kinds = [s["type"] for s in secs_init]
        x0 = [off_init]
        lo, hi = [-12.0], [12.0]
        for s in secs_init:
            q_max = 1.5 if s["type"] != "peaking" else 8.0
            x0 += [
                np.log10(np.clip(s["f"], 45.0, 19500.0)),
                np.clip(s["q"], 0.36, q_max - 0.01),
                np.clip(s["g"], -11.9, 11.9),
            ]
            lo += [np.log10(40.0), 0.35, -12.0]
            hi += [np.log10(20000.0), q_max, 12.0]

        def unpack(x):
            out = []
            for i, k in enumerate(kinds):
                lf, q, g = x[1 + 3 * i : 4 + 3 * i]
                out.append({"type": k, "f": float(10 ** lf), "q": float(q), "g": float(g)})
            return float(x[0]), out

        def err(x):
            off, secs = unpack(x)
            return response_db(secs, grid) + off - target

        def resid(x):
            off, secs = unpack(x)
            pen = [ridge_g * s["g"] for s in secs] + [0.15 * (off - offset0)]
            pen += [
                0.4 * max(0.0, s["q"] - 1.8) if (s["type"] == "peaking" and s["f"] < 200.0) else 0.0
                for s in secs
            ]
            return np.concatenate([err(x) / np.sqrt(len(grid)), np.array(pen)])

        res = least_squares(resid, x0, bounds=(lo, hi), max_nfev=15000)
        off, secs = unpack(res.x)
        e = err(res.x)
        return off, secs, float(np.sqrt(np.mean(e ** 2))), float(np.max(np.abs(e))), e

    secs = [
        {"type": "lowshelf", "f": 130.0, "q": 0.707, "g": 0.0},
        {"type": "highshelf", "f": 12000.0, "q": 0.707, "g": 0.0},
    ]
    off, secs, _, _, e = solve(secs, offset0)
    for _ in range(n_peaks):
        i = int(np.argmax(np.abs(e)))
        f_new = float(grid[i])
        g_new = float(np.clip(-e[i], -10.0, 10.0))
        q_new = 1.4 if f_new < 200.0 else 2.8
        secs = secs + [{"type": "peaking", "f": f_new, "q": q_new, "g": g_new}]
        off, secs, _, _, e = solve(secs, off)
    off, secs, rms, max_err, _ = solve(secs, off, ridge_g=0.008)
    return off, secs, rms, max_err


def profile_data(root, ptype):
    ep = next(e for e in root.iter("endpoint") if e.get("type") == "internal_speaker")
    prof = next(p for p in ep.iter("profile") if p.get("type") == ptype)
    vl, cp = prof.find("tuning-vlldp"), prof.find("tuning-cp")
    if vl.find("audio-optimizer-enable").get("value") != "1":
        raise ValueError(f"Expected an enabled optimizer for {ptype}")
    left = vl.find("audio-optimizer-bands/ch_00").get("value")
    if left != vl.find("audio-optimizer-bands/ch_01").get("value"):
        raise ValueError(f"Expected matching stereo channels for {ptype}")
    curve = np.array([int(v) / 16.0 for v in left.split(",")])
    ieq_on = cp.find("ieq-enable").get("value") == "1"
    ieq_amount = int(cp.find("ieq-amount").get("value"))
    ieq_name = cp.find("ieq-bands-set").get("preset")
    de_on = cp.find("dialog-enhancer-enable").get("value") == "1"
    de_amount = int(cp.find("dialog-enhancer-amount").get("value"))
    return speaker_filters(vl), curve, ieq_on, ieq_amount, ieq_name, de_on, de_amount


def main():
    if len(sys.argv) != 2:
        sys.exit("Usage: fit_presets.py PROFILE.xml")
    root = ET.parse(sys.argv[1]).getroot()
    freqs = np.array(root.find("constant/band_20_freq").get("fs_48000").split(","), float)
    version = root.find("tuning_version").get("value")
    grid = np.geomspace(100, 20000, 400)
    hp = {"type": "highpass", "f": 80.0, "q": 0.7071}
    out = {"tuning_version": version, "topology": "hp, peq x2, fit x9, dialog", "presets": {}}
    for name in PRESETS:
        peq, curve, ieq_on, ieq_amount, ieq_name, de_on, de_amount = profile_data(root, name)
        if len(peq) != 2:
            raise ValueError(f"Expected two speaker filters for {name}")
        target = curve.copy()
        if ieq_on:
            ieq = np.array([int(v) for v in root.find(f"constant/{ieq_name}").get("target").split(",")]) / 16.0
            ieq = ieq * ieq_amount / 100.0
            # Applied as a tilt: remove its mid-band mean so presets keep the
            # same loudness and only the voicing changes.
            mid = (freqs >= 200) & (freqs <= 5000)
            target = target + ieq - ieq[mid].mean()
        off, secs, rms, max_err = fit_progressive(freqs, target, grid, n_peaks=7)
        # Fixed order (low shelf, peaks by frequency, high shelf) so every
        # preset has the same section types at the same positions.
        secs = ([s for s in secs if s["type"] == "lowshelf"]
                + sorted((s for s in secs if s["type"] == "peaking"), key=lambda s: s["f"])
                + [s for s in secs if s["type"] == "highshelf"])
        dialog = {"type": "peaking", "f": 2500.0, "q": 0.7, "g": round(de_amount / 16.0 * 6.0, 2) if de_on else 0.0}
        sections = [hp] + peq + [{**s, "f": round(s["f"], 1), "q": round(s["q"], 4), "g": round(s["g"], 2)} for s in secs] + [dialog]
        out["presets"][name] = {
            "sections": sections,
            "g_in": round(10 ** (off / 20.0), 4),
            "broadband_offset_db": round(off, 2),
            "fit_rms_db": round(rms, 3),
            "fit_max_err_db": round(max_err, 3),
            "ieq": f"{ieq_name} {ieq_amount}%" if ieq_on else "off",
            "dialog_db": dialog["g"],
        }
        print(f"{name}: RMS error {rms:.3f} dB, peak error {max_err:.2f} dB", file=sys.stderr)
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
