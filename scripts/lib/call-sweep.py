"""The loop of scripts/call-sweep: switch the call-sweep scenario through its cases, read each screen's frames and
screenshot with agent-device, and check them with scripts/call-frames and the predicates below."""
import argparse
import datetime
import itertools
import json
import os
import re
import shlex
import subprocess
import sys
import time

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip()
BUNDLE = "no.paeonia.app"
AXES = {
    "own": ["off", "front", "back", "both-back", "both-front"],
    "partner": ["off", "front", "back", "both-back", "both-front"],
    "hold": ["upright", "left", "right"],
    "controls": ["shown", "hidden"],
    "place": ["place", "none", "turn"],
}
# Cases beyond the matrix, each over every hold and both control states with this person's front or back camera:
# their own screen shared, so its notice shows, Robin's screen shared, with and without its turn button, and the
# previews tucked away.
EXTRAS = {"own": ["front", "back"], "partner": ["front"], "hold": AXES["hold"], "controls": AXES["controls"],
          "place": ["share", "screen", "screen-turn", "tucked"]}
# The picture that is big: as the case opens, or after a tap on the preview.
BIG = ["first", "tapped"]
PICTURES = ("calls.video.local", "calls.video.partner", "calls.video.partner.other", "calls.video.local.other",
            "calls.video.partnerScreen")
PILLS = ("presence.pill", "calls.place", "calls.partnerTime")
CORNERS = ("top-leading", "top-trailing", "bottom-leading", "bottom-trailing")


def case_id(values):
    return ".".join(values)


def full_matrix():
    return [case_id(v) for axes in (AXES, EXTRAS) for v in itertools.product(*axes.values())]


def pairwise(axes):
    """A few cases that hold every pair of values of two axes, picked greedily from the full matrix."""
    names = list(axes)
    cases = [dict(zip(names, v)) for v in itertools.product(*axes.values())]
    uncovered = {(a, x, b, y) for a, b in itertools.combinations(names, 2) for x in axes[a] for y in axes[b]}
    picked = []
    while uncovered:
        best = max(cases, key=lambda c: sum((a, c[a], b, c[b]) in uncovered
                                            for a, b in itertools.combinations(names, 2)))
        picked.append(case_id(best[n] for n in names))
        uncovered -= {(a, best[a], b, best[b]) for a, b in itertools.combinations(names, 2)}
    return picked


class Device:
    def __init__(self, udid):
        self.ad = shlex.split(os.environ["AD"])
        self.udid = udid
        self.container = None
        self.scale = None
        self.runner = True

    def run(self, *args, check=True):
        result = subprocess.run(self.ad + list(args), capture_output=True, text=True)
        if check and result.returncode != 0:
            raise RuntimeError(f"agent-device {' '.join(args)} failed: {result.stderr.strip() or result.stdout.strip()}")
        return result.stdout

    def launch(self, first):
        launch = ["-paeonia-scenario", "call-sweep", "-paeonia-scenario-hide-controls", "YES",
                  "-paeonia-scenario-call-case", first]
        self.run("open", BUNDLE, "--relaunch", *[f"--launch-args={a}" for a in launch])
        self.container = subprocess.run(["xcrun", "simctl", "get_app_container", self.udid, BUNDLE, "data"],
                                        capture_output=True, text=True, check=True).stdout.strip()

    def show(self, case, timeout=10):
        """Asks the scenario for `case` and waits until it says the case is on screen."""
        tmp = os.path.join(self.container, "tmp")
        if not os.path.isdir(tmp):
            sys.exit(f"The app's container is gone, so something else reinstalled the app on {self.udid}. Hold the "
                     "simulator for the whole sweep, and run no test on it meanwhile.")
        with open(os.path.join(tmp, "paeonia-call-sweep-case.new"), "w") as f:
            f.write(case)
        os.replace(os.path.join(tmp, "paeonia-call-sweep-case.new"), os.path.join(tmp, "paeonia-call-sweep-case"))
        shown = os.path.join(tmp, "paeonia-call-sweep-shown")
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                if open(shown).read().strip() == case:
                    return
            except FileNotFoundError:
                pass
            time.sleep(0.05)
        raise RuntimeError(f"the app did not show {case} within {timeout} s")

    def capture(self, stem, shot=True, timeout=4.0):
        """The screen's frames once two snapshots in a row agree, as <stem>.json, and a screenshot as <stem>.png."""
        previous, deadline = None, time.time() + timeout
        while True:
            snapshot = self.run("snapshot", "-i", "--json")
            # Digits are left out of the labels, because the call's clock ticks every second.
            shown = json.loads(snapshot)["data"]["nodes"]
            rects = sorted((n.get("identifier") or "", json.dumps(n.get("rect"), sort_keys=True),
                            re.sub(r"\d", "#", n.get("label") or "")) for n in shown)
            if rects == previous or time.time() > deadline:
                break
            previous = rects
            time.sleep(0.15)
        with open(stem + ".json", "w") as f:
            f.write(snapshot)
        if shot:
            self.screenshot(stem + ".png", json.loads(snapshot)["data"]["nodes"])
        return stem + ".json"

    def screenshot(self, path, shown):
        """At one pixel a point, through the XCTest runner, which takes half the time of the default capture but
        only at the screen's own density, so the first one measures it. A simulator whose runner can't hand its
        file back (2026-12-05) takes the default capture, which is a pixel a point already."""
        if not self.runner:
            self.run("screenshot", path)
            return
        runner = ["--capture-backend=runner"]
        if self.scale is None:
            try:
                self.run("screenshot", path, *runner)
            except RuntimeError:
                self.runner = False
                self.run("screenshot", path)
                return
            with open(path, "rb") as f:
                pixels = int.from_bytes(f.read(24)[16:20], "big")
            points = max(n["rect"]["x"] + n["rect"]["width"] for n in shown if "rect" in n)
            self.scale = f"{points / pixels:.4f}"
        self.run("screenshot", path, *runner, "--scale", self.scale)

    def tap(self, x, y):
        self.run("press", str(round(x)), str(round(y)))

    def throw(self, x1, y1, x2, y2):
        self.run("swipe", *[str(round(v)) for v in (x1, y1, x2, y2)], "--no-post-gesture-stabilization")


def nodes(path):
    return json.load(open(path))["data"]["nodes"]


def frames(path):
    found = {}
    for n in nodes(path):
        if n.get("identifier") and "rect" in n:
            found[n["identifier"]] = n["rect"]
    return found


def screen(path):
    rects = [n["rect"] for n in nodes(path) if "rect" in n]
    return max(r["x"] + r["width"] for r in rects), max(r["y"] + r["height"] for r in rects)


def area(r):
    return r["width"] * r["height"]


def overlap(a, b):
    w = min(a["x"] + a["width"], b["x"] + b["width"]) - max(a["x"], b["x"])
    h = min(a["y"] + a["height"], b["y"] + b["height"]) - max(a["y"], b["y"])
    return w > 1 and h > 1


def pictures(f):
    return {k: f[k] for k in PICTURES if k in f and f[k]["width"] > 1 and f[k]["height"] > 1}


def big_picture(f):
    shown = pictures(f)
    return max(shown, key=lambda k: area(shown[k])) if shown else None


def preview(f, width, height, hidden):
    """What a tap brings forward and a drag throws: the inset over this person's main picture, or else the
    smallest picture that is not big. Over the full shared screen, while the controls hide, the person's own preview
    has faded out (CallSharedScreenMode.hides)."""
    shown = pictures(f)
    if hidden and "calls.video.partnerScreen" in shown and big_picture(f) == "calls.video.partnerScreen":
        shown.pop("calls.video.local", None)
    screen_box = {"x": 0, "y": 0, "width": width, "height": height}
    if len(shown) < 2:
        return None, None
    if "calls.video.local" in shown and area(shown["calls.video.local"]) < 0.3 * width * height:
        return "calls.video.local", screen_box
    if "calls.video.local.other" in shown:
        return "calls.video.local.other", shown["calls.video.local"]
    small = [k for k, r in shown.items() if area(r) < 0.3 * width * height]
    if not small:
        return None, None
    return min(small, key=lambda k: area(shown[k])), screen_box


def face(r):
    """The middle of a picture, where a face is."""
    return {"x": r["x"] + r["width"] / 4, "y": r["y"] + r["height"] / 4, "width": r["width"] / 2,
            "height": r["height"] / 2}


def label(path, identifier):
    return next((n.get("label") or "" for n in nodes(path) if n.get("identifier") == identifier), "") or (
        # Some snapshots list the scenario's marker without its identifier, as a bare element labelled with its state.
        next((n["label"] for n in nodes(path) if n.get("type") == "Other" and n.get("label") in ("shown", "hidden")),
             "") if identifier == "calls.hud" else "")


def check_text_cover(path, f, fail):
    """No small picture covers a line of text it does not hold, such as the partner's name, time or place. A
    picture that spans the screen's width or height is big, even a narrow one shown whole, and lies under the
    text, as call-frames --hidden counts small pictures."""
    width, height = screen(path)
    texts = [n for n in nodes(path) if n.get("type") == "StaticText" and not n.get("identifier") and "rect" in n]
    for k, r in pictures(f).items():
        if area(r) >= 0.3 * width * height or r["width"] >= 0.9 * width or r["height"] >= 0.9 * height:
            continue
        for n in texts:
            t = n["rect"]
            inside = r["x"] - 1 <= t["x"] and t["x"] + t["width"] <= r["x"] + r["width"] + 1 and \
                r["y"] - 1 <= t["y"] and t["y"] + t["height"] <= r["y"] + r["height"] + 1
            if not inside and overlap(r, t):
                fail(f"{k} covers the text \"{n.get('label')}\"")


def check_faces(f, fail):
    for pill in PILLS:
        if pill not in f:
            continue
        for k, r in pictures(f).items():
            if overlap(f[pill], face(r)):
                fail(f"{pill} lies over the face area of {k}")


def drawn_hold(path, hold):
    """How the screen is drawn: without the partner's video it stays upright and only its symbols turn, so its top
    bar stays in the top leading corner."""
    minimize = frames(path).get("calls.minimize")
    return "upright" if minimize and minimize["x"] < 40 and minimize["y"] < 120 else hold


def stage_hold(path, hold):
    """How the pictures lie: turned with the phone, as the overlay's marker (calls.chrome) says, even while the
    controls stay upright."""
    words = label(path, "calls.chrome").split(";")[0].split()
    if len(words) == 2 and words[0] == "turn":
        return "upright" if words[1] == "none" else words[1]
    return drawn_hold(path, hold)


def call_frames(path, hold, fail, corner=None, turn_button=False):
    """Checks the controls as the app says they are (calls.hud), since a tap or a drag shows hidden ones, and a
    screen without the partner's camera keeps them up."""
    flags = ["--controls" if label(path, "calls.hud") == "shown" else "--hidden"]
    if turn_button:
        flags.append("--turn-button")
    hold = drawn_hold(path, hold)
    if hold != "upright":
        flags += ["--turned", hold]
    if corner:
        flags += ["--corner", corner]
    out = subprocess.run([os.path.join(ROOT, "scripts", "call-frames"), *flags, path], capture_output=True, text=True)
    for line in out.stdout.splitlines():
        if line.strip().startswith("FAIL"):
            fail("call-frames " + " ".join(flags) + ": " + line.strip()[5:])
    if out.returncode not in (0, 1):
        fail("call-frames crashed: " + out.stderr.strip().splitlines()[-1])


def seen_to_screen(x, y, width, height, hold):
    """A point as the person sees the screen, back on the screen (scripts/call-frames' seen_rect, reversed)."""
    if hold == "left":
        return width - y, x
    if hold == "right":
        return y, height - x
    return x, y


def throw_target(corner, box, width, height, hold):
    """A point just inside `corner` of `box`, as seen, on the screen."""
    vertical, horizontal = corner.split("-")
    if hold == "upright":
        sx, sy, sw, sh = box["x"], box["y"], box["width"], box["height"]
    else:
        seen = to_seen(box, width, height, hold)
        sx, sy, sw, sh = seen["x"], seen["y"], seen["width"], seen["height"]
    x = sx + (0.1 if horizontal == "leading" else 0.9) * sw
    y = sy + (0.1 if vertical == "top" else 0.9) * sh
    return seen_to_screen(x, y, width, height, hold)


def to_seen(r, width, height, hold):
    if hold == "left":
        return {"x": r["y"], "y": width - (r["x"] + r["width"]), "width": r["height"], "height": r["width"]}
    if hold == "right":
        return {"x": height - (r["y"] + r["height"]), "y": r["x"], "width": r["height"], "height": r["width"]}
    return dict(r)


def center(r):
    return r["x"] + r["width"] / 2, r["y"] + r["height"] / 2


def sweep_case(device, case, out, settle, fail_for):
    parts = dict(zip(AXES, case.split(".")))
    hold = parts["hold"]
    # The rotate-screen button applies while the phone's hold differs from the call's, and only over a video.
    turn_button = parts["place"] in ("turn", "screen-turn") and (parts["own"] != "off" or parts["partner"] != "off")
    folder = os.path.join(out, "cases", case)
    os.makedirs(folder, exist_ok=True)
    device.show(case)
    time.sleep(settle)
    path = device.capture(os.path.join(folder, "first"))
    fail = fail_for(case, "first")
    f = frames(path)
    width, height = screen(path)
    small, box = preview(f, width, height, label(path, "calls.hud") == "hidden")
    # Thrown nowhere yet, a preview starts in the bottom corner on the side away from the call's buttons, as seen:
    # they run down the trailing side of a phone turned left and the leading side turned right.
    start = None
    if small and box["width"] == width and small != "calls.video.local.other":
        start = "bottom-leading" if stage_hold(path, hold) == "left" else "bottom-trailing"
    call_frames(path, hold, fail, corner=start, turn_button=turn_button)
    check_faces(f, fail)
    if label(path, "calls.hud") == "shown":
        check_text_cover(path, f, fail)
    if not small:
        return {"first": path[:-5] + ".png"}
    big, main = big_picture(f), label(path, "calls.strips").split(" main ")[-1]
    tile, last = f[small], path
    for corner in CORNERS:
        throw_fail = fail_for(case, f"throw-{corner}")
        tx, ty = throw_target(corner, box, width, height, stage_hold(last, hold))
        x, y = center(tile)
        # A short swipe is a tap, so a throw toward the corner the picture is already in still travels 80 pt.
        length = max(((tx - x) ** 2 + (ty - y) ** 2) ** 0.5, 1)
        reach = max(length * 0.6, 80) / length
        device.throw(x, y, min(max(x + (tx - x) * reach, 2), width - 2), min(max(y + (ty - y) * reach, 2), height - 2))
        time.sleep(settle)
        thrown = device.capture(os.path.join(folder, f"throw-{corner}"), shot=False)
        call_frames(thrown, hold, throw_fail, corner=corner, turn_button=turn_button)
        tile, last = frames(thrown).get(small, tile), thrown
        big, main = big_picture(frames(thrown)), label(thrown, "calls.strips").split(" main ")[-1]
    device.tap(*center(tile))
    time.sleep(settle)
    tapped = device.capture(os.path.join(folder, "tapped"))
    fail = fail_for(case, "tapped")
    after = frames(tapped)
    if small == "calls.video.local.other":
        swapped = label(tapped, "calls.strips").split(" main ")[-1] != main
    else:
        swapped = big_picture(after) != big or area(after.get(small, tile)) > 2 * area(tile)
    if not swapped:
        fail(f"a tap on {small} left {big} big" + (f" and the {main} camera main" if small.endswith("other") else ""))
    call_frames(tapped, hold, fail, turn_button=turn_button)
    check_faces(after, fail)
    if label(tapped, "calls.hud") == "shown":
        check_text_cover(tapped, after, fail)
    return {"first": path[:-5] + ".png", "tapped": tapped[:-5] + ".png"}


def contact_sheets(shots, out):
    """One sheet per pair of axes, the big picture among them: a row per value of the first, a column per value
    of the second, each cell the first shot taken with both values."""
    tool = os.path.expanduser("~/.local/bin/agent-contact-sheet")
    if not os.access(tool, os.X_OK):
        print("No ~/.local/bin/agent-contact-sheet, so no contact sheets.", file=sys.stderr)
        return
    axes = dict(AXES, big=BIG)
    sheets = os.path.join(out, "sheets")
    os.makedirs(sheets, exist_ok=True)
    for a, b in itertools.combinations(axes, 2):
        cells, legend = [], []
        for x in axes[a]:
            for y in axes[b]:
                match = next((png for (case, big), png in shots.items()
                              if dict(zip(AXES, case.split(".")), big=big)[a] == x
                              and dict(zip(AXES, case.split(".")), big=big)[b] == y), None)
                if match:
                    cells.append(match)
                    legend.append(f"{a}={x} {b}={y}: {os.path.relpath(match, out)}")
        if not cells:
            continue
        sheet = os.path.join(sheets, f"{a}-{b}.png")
        subprocess.run([tool, "--out", sheet, "--cols", str(len(axes[b])), *cells], capture_output=True)
        with open(sheet[:-4] + ".txt", "w") as f:
            f.write("\n".join(legend) + "\n")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--udid", required=True)
    parser.add_argument("--quick", action="store_true")
    parser.add_argument("--case", action="append", default=[])
    parser.add_argument("--settle", type=float, default=0.3)
    parser.add_argument("--shard", help="i/n: only every n-th case from the i-th, for n sweeps on n simulators")
    parser.add_argument("--out", help="the output folder, for sweeps that run side by side")
    args = parser.parse_args()
    cases = args.case or (pairwise(AXES) + pairwise(EXTRAS) if args.quick else full_matrix())
    if args.shard:
        index, count = map(int, args.shard.split("/"))
        cases = cases[index::count]
    if not cases:
        sys.exit(f"No cases to sweep: --shard {args.shard} is past the last one.")
    out = os.path.expanduser(args.out or f"~/agent-shots/paeonia/{datetime.date.today()}-sweep")
    os.makedirs(out, exist_ok=True)
    failures = []

    def fail_for(case, state):
        return lambda text: failures.append(f"{case} {state}: {text}")

    device = Device(args.udid)
    started = time.time()
    device.launch(cases[0])
    shots = {}
    # Written as each case ends, so a sweep still running already says what failed.
    with open(os.path.join(out, "failures.txt"), "w") as log:
        for i, case in enumerate(cases, 1):
            before = len(failures)
            try:
                for state, png in sweep_case(device, case, out, args.settle, fail_for).items():
                    shots[(case, state)] = png
            except RuntimeError as error:
                # The app may have quit, which would fail every case after this one, so the next starts it again.
                failures.append(f"{case}: {error} (the sweep opened the app again)")
                device.launch(cases[min(i, len(cases) - 1)])
            log.writelines(line + "\n" for line in failures[before:])
            log.flush()
            print(f"[{i}/{len(cases)}] {case}: "
                  + ("ok" if len(failures) == before else "; ".join(failures[before:])), file=sys.stderr)
    contact_sheets(shots, out)
    print(f"{len(cases)} cases in {time.time() - started:.0f} s, {len(failures)} failures. Output: {out}")
    for line in failures:
        print(line)
    sys.exit(1 if failures else 0)


main()
