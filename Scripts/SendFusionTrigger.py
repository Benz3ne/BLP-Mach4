"""
Send Fusion Trigger - push probe data to the Fusion add-in without Mach4,
for testing the add-in on a PC that isn't the CNC.

    python SendFusionTrigger.py New_Kingsbury_84727            Generate Both (shared shoulder)
    python SendFusionTrigger.py New_Kingsbury_84727_Lower      Generate Single Side
    options:  --params-only      update the Fusion parameters only (no toolpaths, no .tap)
              --shoulder 1.6231   override the shoulder length
              --style chamfer|roundover   (with --edge 0.0135 --fillet 0.085)

Writes the same PROBE_COMPLETE_<piano>.txt JSON Mach4's Generate Shaping
Files writes, into the folder the add-in watches: the path in
Fusion360/KeytopParametricUpdate/logs_dir.local.txt if present, otherwise the
CNC share. Checks the add-in's heartbeat first. Shoulder values come from
PlotProbeData (same math as Mach4), so Generate Both sends the middle-C
centered value.
"""

import json
import os
import sys
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)
import PlotProbeData as P  # noqa: E402  (also imports the add-in's math)

ADDIN_DIR = os.path.join(SCRIPT_DIR, "..", "Fusion360", "KeytopParametricUpdate")
CNC_LOGS = r"\\BLPCNC\Mach4Hobby\Profiles\BLP\Logs"


def watch_dir():
    override = os.path.join(ADDIN_DIR, "logs_dir.local.txt")
    if os.path.exists(override):
        with open(override) as f:
            path = f.read().strip()
        if path:
            return path
    return CNC_LOGS


def check_heartbeat(logs):
    hb = os.path.join(logs, "FUSION_HEARTBEAT.txt")
    if not os.path.exists(hb):
        return False, "no heartbeat file -- is the add-in running and pointed at this folder?"
    with open(hb) as f:
        text = f.read().strip()
    age = time.time() - os.path.getmtime(hb)
    if "|" in text:
        return False, f"add-in not ready: {text}"
    if age > 15:
        return False, f"heartbeat is {age:.0f}s old -- add-in stopped?"
    return True, f"add-in ready (heartbeat {age:.0f}s old)"


def option(name, cast=str):
    if name in sys.argv:
        return cast(sys.argv[sys.argv.index(name) + 1])
    return None


def main():
    args = [a for i, a in enumerate(sys.argv[1:], 1)
            if not a.startswith("--") and not sys.argv[i - 1].startswith("--")]
    if not args:
        sys.exit(__doc__)
    logs = watch_dir()
    P.LOGS_DIRS.insert(0, logs)  # find the CSVs where the add-in will look
    print(f"Watch folder: {logs}")

    ok, msg = check_heartbeat(logs)
    print(msg)
    if not ok and "--force" not in sys.argv:
        sys.exit("Not sent (use --force to send anyway).")

    lower_csv, upper_csv = P.pick_runs(args[0])
    single = args[0].endswith(("_Lower", "_Upper"))
    style = {}
    if option("--style"):
        style = {"chamfer_style": option("--style"),
                 "edge_chamfer": option("--edge", float) or 0.0135,
                 "lip_fillet": option("--fillet", float) or 0.085}

    if "--params-only" in sys.argv:
        style["params_only"] = True
        print("Parameters only -- no toolpaths or .tap")

    def piano_id(csv_path):
        return os.path.splitext(os.path.basename(csv_path))[0]

    if single or not (lower_csv and upper_csv):
        csv_path = lower_csv if (lower_csv and (not single or args[0].endswith("_Lower"))) else upper_csv
        h = P.load_half(csv_path)
        shoulder = option("--shoulder", float) or h["shoulder"]
        data = {"csv_path": os.path.abspath(csv_path), "piano_id": piano_id(csv_path),
                "shoulder_override": round(shoulder, 6), **style}
        name = piano_id(csv_path)
        print(f"Generate Single Side: {name}  shoulder {shoulder:.4f}\"  key height {h['key_height']:.4f}\"")
    else:
        lo, up = P.load_half(lower_csv), P.load_half(upper_csv)
        shoulder = option("--shoulder", float) or (lo["junction"] + up["junction"]) / 2
        data = {"dual_section": True, "shoulder_override": round(shoulder, 6), **style,
                "sections": [{"csv_path": os.path.abspath(lower_csv), "piano_id": piano_id(lower_csv)},
                             {"csv_path": os.path.abspath(upper_csv), "piano_id": piano_id(upper_csv)}]}
        name = piano_id(lower_csv)
        print(f"Generate Both: shared shoulder {shoulder:.4f}\"  "
              f"KeyHeightLower {lo['key_height']:.4f}\"  KeyHeightUpper {up['key_height']:.4f}\"")

    trigger = os.path.join(logs, f"PROBE_COMPLETE_{name}.txt")
    with open(trigger, "w") as f:
        json.dump(data, f)
    print(f"Sent: {trigger}\nProgress: DEBUG_<piano>.txt in each piano folder under {logs}")


if __name__ == "__main__":
    main()
