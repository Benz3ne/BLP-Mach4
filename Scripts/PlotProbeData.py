"""
Plot Probe Data - visualize probed points and the keytop outlines Fusion builds.

    python PlotProbeData.py                      most recent probe run
    python PlotProbeData.py New_Kingsbury_84727  that piano (both halves if probed)
    python PlotProbeData.py <folder or .csv>     one specific run

When both halves of a piano have been probed (same name, _Lower and _Upper),
they're drawn side by side as one keyboard with the key fronts lined up, all
keytops drawn at the shared shoulder length that Generate Both centers on
middle C, the probed wood shoulders overlaid, and a shoulder profile below.

Key math is imported from the Fusion add-in (KeytopParametricUpdate.py) so
the plot always matches what Fusion builds. The middle-C weighting mirrors
ProbeScripts.JunctionShoulderFromCSV in Macros/ProbeScripts.mcs.
"""

import glob
import math
import os
import statistics as st
import sys
import types

# ---------- add-in math (adsk stubbed so it imports outside Fusion) ----------
_adsk = types.ModuleType("adsk")
for _sub in ("core", "fusion", "cam"):
    _m = types.ModuleType("adsk." + _sub)
    setattr(_adsk, _sub, _m)
    sys.modules["adsk." + _sub] = _m
_adsk.core.CustomEventHandler = object
sys.modules.setdefault("adsk", _adsk)
sys.dont_write_bytecode = True

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(SCRIPT_DIR, "..", "Fusion360", "KeytopParametricUpdate"))
import KeytopParametricUpdate as K  # noqa: E402

K.log = lambda msg: None

KEY_LENGTH = 6.195          # full key length, for drawing only
KEY_SPACING = 1.7           # white key pitch in the jig
SECTION_BOUNDARY_KEY = 44   # last Lower key (E4); Upper starts at 45 (F4)
JUNCTION_SIGMA = 2.0        # white keys -- same as Mach4
SHOULDER_GUIDELINE = 0.015  # Lower/Upper difference at middle C that gets flagged

LOGS_DIRS = [r"C:\Mach4Hobby\Profiles\BLP\Logs", os.path.join(SCRIPT_DIR, "..", "Logs")]


# ---------- data ----------

def logs_dir():
    for d in LOGS_DIRS:
        if os.path.isdir(d):
            return d
    sys.exit("No Logs folder found (looked in: " + ", ".join(LOGS_DIRS) + ")")


def csv_for(folder_path):
    name = os.path.basename(os.path.normpath(folder_path))
    path = os.path.join(folder_path, name + ".csv")
    return path if os.path.exists(path) else None


def white_keys_from_boundary(k):
    if k <= SECTION_BOUNDARY_KEY:
        count = sum(K.is_white_key(j) for j in range(k + 1, SECTION_BOUNDARY_KEY + 1))
    else:
        count = sum(K.is_white_key(j) for j in range(SECTION_BOUNDARY_KEY + 1, k))
    return count + 0.5


def load_half(csv_path):
    """Everything needed to draw one half, in its own fixture coordinates."""
    data = K.parse_csv(csv_path)
    shoulder, key_height = K.calculate_global_params(data)
    fronts = [p["Y"] for d in data.values() for p in d["3"]]
    front_med = K.median(fronts) if fronts else 0.0
    corr = K.CONFIG["shoulder_probe_correction"]

    readings = []  # (key, x, shoulder length)
    for key, d in data.items():
        for p in d["4"]:
            readings.append((key, p["X"], abs(p["Y"] - front_med) + corr))

    # Middle-C weighted median (mirrors ProbeScripts.JunctionShoulderFromCSV)
    junction = None
    if readings:
        vw = sorted((v, math.exp(-0.5 * (white_keys_from_boundary(k) / JUNCTION_SIGMA) ** 2))
                    for k, x, v in readings)
        total = sum(w for v, w in vw)
        acc = 0.0
        for v, w in vw:
            acc += w
            if acc >= total / 2:
                junction = v
                break
        if total < 0.5:  # too few readings near middle C -- same fallback as Mach4
            junction = shoulder

    keys = {}
    for key in sorted(data):
        if not K.is_white_key(key):
            continue
        params = K.process_key(key, data[key])
        if params:
            key_fronts = [p["Y"] for p in data[key]["3"]]
            params["front_rel"] = (K.median(key_fronts) - front_med) if key_fronts else 0.0
            keys[key] = params

    name = os.path.basename(os.path.dirname(csv_path))
    return {"name": name, "csv": csv_path, "data": data, "shoulder": shoulder, "key_height": key_height,
            "front_med": front_med, "readings": readings, "junction": junction, "keys": keys}


def pick_runs(arg):
    """Returns (lower_csv, upper_csv) -- either may be None for a single half."""
    logs = logs_dir()
    if arg and arg.lower().endswith(".csv"):
        target = arg
    elif arg and os.path.isdir(arg):
        target = csv_for(arg)
    elif arg:
        # A folder name, or a piano name without the _Lower/_Upper suffix
        exact = csv_for(os.path.join(logs, arg))
        if exact:
            target = exact
        else:
            lower = csv_for(os.path.join(logs, arg + "_Lower"))
            upper = csv_for(os.path.join(logs, arg + "_Upper"))
            if not (lower or upper):
                sys.exit(f"No probe data found for '{arg}' in {logs}")
            return lower, upper
    else:
        runs = [c for c in (csv_for(os.path.join(logs, f)) for f in os.listdir(logs)) if c]
        if not runs:
            sys.exit(f"No probe CSV files found in {logs}")
        target = max(runs, key=os.path.getmtime)

    folder = os.path.dirname(os.path.abspath(target))
    name = os.path.basename(folder)
    for mine, other in (("_Lower", "_Upper"), ("_Upper", "_Lower")):
        if name.endswith(mine):
            sibling = csv_for(os.path.join(os.path.dirname(folder), name[: -len(mine)] + other))
            return (target, sibling) if mine == "_Lower" else (sibling, target)
    return target, None


# ---------- drawing ----------

def outline(params, shoulder, x_offset):
    """Keytop outline from the Fusion parameters, front edge at the key's own
    front (relative to its half's median front), rotated by the key's Angle."""
    key = params["key"]
    half_w = params["Width"] / 2
    y0 = params["front_rel"]
    ys, yt = y0 + shoulder, y0 + KEY_LENGTH
    stype = K.key_shoulders(key)
    rs, ls = params["RStep"], params["LStep"]

    pts = [(-half_w, y0), (half_w, y0)]
    if stype in ("right", "both"):
        pts += [(half_w, ys), (half_w - rs, ys), (half_w - rs, yt)]
    else:
        pts += [(half_w, yt)]
    if stype in ("left", "both"):
        pts += [(-half_w + ls, yt), (-half_w + ls, ys), (-half_w, ys)]
    else:
        pts += [(-half_w, yt)]
    pts.append(pts[0])

    a = math.radians(params["Angle"])
    c, s = math.cos(a), math.sin(a)
    cx = params["X"] + x_offset
    return [(cx + x * c - (y - y0) * s, y0 + x * s + (y - y0) * c) for x, y in pts]


VIEW_Y = (-0.3, KEY_LENGTH + 0.2)  # whole key, front to tail

# How the add-in uses the side (X edge) probes -- fixture Y, see calculate_key_params:
BAND_SPLIT_Y = K.CONFIG["band_split_y"]  # front band <= this < tail band
CLOSE_KEYS = 3.5                         # white keys each side of the Lower/Upper boundary in the close-up
FRONT_LIP_Y = -0.5                       # mirrors _flat_y: front points below this are ignored for width


def classify_walls(key_data):
    """Splits one key's side probes the way the add-in does, and picks out the
    points that actually set its width (front band) and steps (tail band)."""
    groups = {"lip": [], "front": [], "tail": []}
    defining = []
    for dr in ("1", "2"):
        pts = [(p["X"], p["Y"]) for p in key_data.get(dr, [])]
        front = [p for p in pts if p[1] <= BAND_SPLIT_Y]
        tail = [p for p in pts if p[1] > BAND_SPLIT_Y]
        flat = [p for p in front if p[1] >= FRONT_LIP_Y] or front
        groups["lip"] += [p for p in front if p[1] < FRONT_LIP_Y]
        groups["front"] += [p for p in front if p not in groups["lip"]]
        groups["tail"] += tail
        if flat:
            defining.append(min(flat) if dr == "1" else max(flat))  # outermost wall -> width
        if tail:
            defining.append(min(tail, key=lambda p: p[1]))           # front-most tail point -> step
    return groups, defining


def draw_keys(ax, halves, x_offsets, shared, colors, label_size):
    """Keytop outlines at the shoulder being cut, with every probed point."""
    labelled = set()

    def lab(text):
        if text in labelled:
            return None
        labelled.add(text)
        return text

    for sec, h in halves.items():
        off, col = x_offsets[sec], colors[sec]
        fm = h["front_med"]
        lip, front, tail, defining, fronts, zs = [], [], [], [], [], []
        for key, d in h["data"].items():
            groups, used = classify_walls(d)
            lip += groups["lip"]
            front += groups["front"]
            tail += groups["tail"]
            defining += used
            fronts += [(p["X"], p["Y"]) for p in d["3"]]
            zs += [(p["X"], p["Y"]) for p in d["5"]]

        def plot(pts, **kw):
            if pts:
                ax.scatter([x + off for x, y in pts], [y - fm for x, y in pts], **kw)

        plot(lip, s=14, marker="x", c="0.6", zorder=2, label=lab("Side probe -- front lip (ignored for width)"))
        plot(front, s=12, c="tab:green", zorder=2, label=lab("Side probe -- front band (sets width)"))
        plot(tail, s=12, c="tab:purple", zorder=2, label=lab("Side probe -- tail band (sets steps)"))
        plot(defining, s=60, facecolors="none", edgecolors="k", linewidths=1, zorder=5,
             label=lab("Point that sets width / step"))
        plot(fronts, s=30, marker="^", c="k", zorder=4, label=lab("Front edge probe (+Y)"))
        plot(zs, s=16, marker="s", c="tab:brown", zorder=4, label=lab("Key height probe (Z)"))
        if h["readings"]:
            ax.scatter([x + off for k, x, v in h["readings"]], [v for k, x, v in h["readings"]],
                       marker="v", s=30, c=col, zorder=4, label=f"{sec} probed wood shoulder")

        xs = [p["X"] + off for p in h["keys"].values()]
        if xs:
            x0, x1 = min(xs) - 0.9, max(xs) + 0.9
            ax.hlines(BAND_SPLIT_Y - fm, x0, x1, colors="tab:purple", linestyles=(0, (4, 3)), lw=0.8,
                      label=lab(f"Front/tail band split (fixture Y {BAND_SPLIT_Y:g})"))
            ax.hlines(FRONT_LIP_Y - fm, x0, x1, colors="0.5", linestyles=(0, (1, 2)), lw=0.8,
                      label=lab(f"Front lip cutoff (fixture Y {FRONT_LIP_Y:g})"))

        for key, params in h["keys"].items():
            params["key"] = key
            pts = outline(params, shared, off)
            ax.plot([p[0] for p in pts], [p[1] for p in pts], "-", c="k", lw=0.9, zorder=3)
            ax.text(params["X"] + off, params["front_rel"] + 0.6, str(key), fontsize=label_size,
                    ha="center", va="center", clip_on=True,
                    bbox=dict(boxstyle="round,pad=0.15", fc="white", ec="none", alpha=0.85))
    ax.axhline(shared, c="k", ls="--", lw=1, label=f"Keytop shoulder: {shared:.4f}\"")
    ax.set_ylim(*VIEW_Y)
    ax.set_ylabel("Y from key front (in)")
    ax.grid(True, alpha=0.25)


def draw(halves, x_offsets, shared, title, plt):
    both = len(halves) == 2
    fig = plt.figure(figsize=(18, 14 if both else 11))
    gs = fig.add_gridspec(3 if both else 2, 1, height_ratios=([1, 3.2, 1.4] if both else [2.2, 1.6]))
    fig.subplots_adjust(left=0.05, right=0.98, top=0.93, bottom=0.06, hspace=0.45)
    fig.suptitle(title, fontsize=12)
    colors = {"Lower": "tab:blue", "Upper": "tab:orange"}

    # Overview: whole keyboard, X squeezed so it fits -- shapes are not to scale
    ax = fig.add_subplot(gs[0])
    draw_keys(ax, halves, x_offsets, shared, colors, 6)
    if both:
        ax.set_title("Whole keyboard (not to scale -- see close-up for true shapes)", fontsize=9)
        ax.set_xlabel("Keyboard X (in) -- Lower and Upper placed side by side", fontsize=8)
    else:
        ax.set_title("Whole half (not to scale -- zoom in for true shapes)", fontsize=9)
        ax.set_xlabel("Fixture X (in)", fontsize=8)

    bx = None
    if both:
        up = halves["Upper"]
        bx = x_offsets["Upper"] + up["keys"].get(45, {"X": 1.75})["X"] - KEY_SPACING / 2

        # Close-up at true scale around middle C -- where the halves meet
        close = fig.add_subplot(gs[1])
        draw_keys(close, halves, x_offsets, shared, colors, 8)
        close.set_aspect("equal")
        close.set_xlim(bx - CLOSE_KEYS * KEY_SPACING, bx + CLOSE_KEYS * KEY_SPACING)
        close.axvline(bx, c="red", lw=1, alpha=0.6)
        close.text(bx, VIEW_Y[1] - 0.12, "Lower | Upper (E4 | F4)", color="red", ha="center",
                   va="top", fontsize=8, bbox=dict(fc="white", ec="none", alpha=0.85))
        close.set_title("Lower/Upper transition at middle C -- close-up, true scale (1:1 X and Y): "
                        "keytop outlines, probed points by band, wood shoulders", fontsize=9)
        close.legend(loc="center left", bbox_to_anchor=(1.005, 0.5), fontsize=7)
        close.set_xlabel("Keyboard X (in)", fontsize=8)
        ax.axvline(bx, c="red", lw=1, alpha=0.6)
        ax.axvspan(bx - CLOSE_KEYS * KEY_SPACING, bx + CLOSE_KEYS * KEY_SPACING, color="red", alpha=0.06)
    else:
        ax.legend(loc="center left", bbox_to_anchor=(1.005, 0.5), fontsize=7)

    # ---- shoulder profile ----
    prof = fig.add_subplot(gs[-1])
    for sec, h in halves.items():
        off, col = x_offsets[sec], colors[sec]
        if h["readings"]:
            prof.scatter([x + off for k, x, v in h["readings"]], [v for k, x, v in h["readings"]],
                         marker="v", s=30, c=col, zorder=3, label=f"{sec} readings")
        xs = [params["X"] + off for params in h["keys"].values()]
        if xs:
            prof.hlines(h["shoulder"], min(xs), max(xs), colors=col, linestyles=":", lw=1.5,
                        label=f"{sec} own value (single side): {h['shoulder']:.4f}\"")
            if len(halves) == 2 and h["junction"] is not None:
                prof.hlines(h["junction"], min(xs), max(xs), colors=col, linestyles="-.", lw=1,
                            label=f"{sec} near middle C: {h['junction']:.4f}\"")
    prof.axhline(shared, c="k", ls="--", lw=1.2,
                 label=(f"Shared (Generate Both): {shared:.4f}\"" if both else f"Keytop shoulder: {shared:.4f}\""))
    prof.set_ylabel("Shoulder length (in)")
    prof.set_xlabel("Keyboard X (in)")
    prof.grid(True, alpha=0.25)
    prof.set_xlim(ax.get_xlim())

    if both:
        prof.axvline(bx, c="red", lw=1, alpha=0.6)
        # keys that carry most of the middle-C weight (within ~3 keys)
        prof.axvspan(bx - 3 * KEY_SPACING, bx + 3 * KEY_SPACING, color="red", alpha=0.06)
        diff = halves["Lower"]["junction"] - halves["Upper"]["junction"]
        note = f"Shoulder profile -- Lower vs Upper at middle C: {diff:+.4f}\""
        if abs(diff) > SHOULDER_GUIDELINE:
            note += f"  (over {SHOULDER_GUIDELINE}\": keys each side of middle C ~{abs(diff) / 2:.4f}\" off)"
        prof.set_title(note, fontsize=9, color="red" if abs(diff) > SHOULDER_GUIDELINE else "black")
    else:
        prof.set_title("Shoulder profile", fontsize=9)

    prof.legend(loc="center left", bbox_to_anchor=(1.005, 0.5), fontsize=7)
    fig.subplots_adjust(right=0.86)
    return fig


def main():
    lower_csv, upper_csv = pick_runs(sys.argv[1] if len(sys.argv) > 1 else None)
    halves = {}
    if lower_csv:
        halves["Lower"] = load_half(lower_csv)
    if upper_csv:
        halves["Upper"] = load_half(upper_csv)

    x_offsets = {"Lower": 0.0, "Upper": 0.0}
    if len(halves) == 2:
        lo, up = halves["Lower"]["keys"], halves["Upper"]["keys"]
        # Place Upper right after Lower: key 45 one pitch past key 44
        x44 = lo[44]["X"] if 44 in lo else 1.75 + 25 * KEY_SPACING
        x45 = up[45]["X"] if 45 in up else 1.75
        x_offsets["Upper"] = x44 + KEY_SPACING - x45
        shared = (halves["Lower"]["junction"] + halves["Upper"]["junction"]) / 2
        title = (f"{halves['Lower']['name']} + {halves['Upper']['name']} -- full keyboard, "
                 f"shared shoulder {shared:.4f}\" centered on middle C")
    else:
        h = next(iter(halves.values()))
        shared = h["shoulder"]
        title = f"{h['name']} -- shoulder {shared:.4f}\" (other half not probed yet)"

    for sec, h in halves.items():
        print(f"{h['name']}: shoulder {h['shoulder']:.4f}\"  near middle C {h['junction'] or 0:.4f}\"  "
              f"key height {h['key_height']:.4f}\"  ({len(h['keys'])} keys, {len(h['readings'])} shoulder readings)")
    print(f"Keytop shoulder drawn: {shared:.4f}\"")

    import matplotlib.pyplot as plt
    draw(halves, x_offsets, shared, title, plt)
    try:
        plt.get_current_fig_manager().window.state("zoomed")
    except Exception:
        pass
    plt.show()


if __name__ == "__main__":
    main()
