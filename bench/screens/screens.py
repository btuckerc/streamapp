#!/usr/bin/env python3
"""Test StreamApp's privacy shield on rendered fake screens.

    python3 bench/screens/screens.py              # every case: draw, prove the boxes, score on the Mac, write the report
    python3 bench/screens/screens.py --only term-dark,chat-paste
    python3 bench/screens/screens.py --open       # leave the unseen cases out, for use while changing the shield

`films` draws the screens (the film `secrets_screen`) and says where every letter is. The scoring is
`Tests/StreamAppTests/PrivacyScreens.swift`: the shield's own recognition, tracking and planning, timed and scored as
`PrivacyEvaluation` does. It needs macOS: run here on a Mac, else through ssh in a folder of its own there.
"""

import argparse
import hashlib
import inspect
import json
import os
import platform
import re
import shlex
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

import cases
import report

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
FILMS = Path(os.environ.get("FILMS", Path.home() / "hearth/src/films"))
FILM = "secrets_screen"


class Failed(Exception):
    pass


def run(cmd, what, **kw):
    try:
        done = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, **kw)
    except FileNotFoundError as e:
        raise Failed(f"{what}: {e.filename} is not there") from e
    if done.returncode:
        said = re.sub(r"\x1b\[[\d;]*m", "", done.stdout + done.stderr).splitlines()
        # Compiler commands run to thousands of characters; the errors are what matters.
        errors = [line for line in said if re.search(r"\berror:|\u2718|recorded an issue", line)]
        raise Failed(f"{what} failed:\n" + "\n".join(line[:400] for line in (errors or said)[-20:]))
    return done.stdout


def films(*args, **env):
    tool = FILMS / "bin/films"
    if not tool.exists():
        raise Failed(f"no films at {FILMS}; set FILMS to its folder")
    return run([tool, *args], "films", env=os.environ | env)


def wallpaper(path, width, height):
    """Hills at dusk with some hard edges and fine grain, as real wallpapers have. Always the same."""
    rng = np.random.default_rng(3)
    x, y = np.meshgrid(np.linspace(0, 1, width), np.linspace(0, 1, height))
    image = np.stack([0.95 - 0.55 * y, 0.55 - 0.25 * y, 0.45 + 0.25 * y], -1)
    for i in range(6):
        ridge = 0.30 + 0.12 * i + sum(0.05 / k * np.sin(2 * np.pi * (k * (1.3 + 0.4 * i) * x + rng.random())) for k in (1, 2, 5, 11))
        image[y > ridge] = np.array([0.42, 0.30, 0.42]) * (1 - 0.14 * i) + np.array([0.05, 0.10, 0.12])
    for _ in range(60):
        cx, cy, r = rng.random() * width, rng.random() * height * 0.5, 1 + rng.random() * 3
        image[(x * width - cx) ** 2 + (y * height - cy) ** 2 < r * r] = 1
    image += rng.normal(0, 0.012, image.shape)
    Image.fromarray((image.clip(0, 1) * 255).astype(np.uint8)).save(path)


def export(name, folder):
    """The job folder `films render` takes: the job, its fonts and its wallpaper."""
    source = HERE / "jobs" / f"{name}.json"
    if not source.exists():
        raise Failed(f"no job {source}; run `python3 bench/screens/cases.py`")
    job = json.loads(source.read_text())
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "job.json").write_text(source.read_text())
    for font in job["fonts"]:
        found = FILMS / "films" / FILM / "fonts" / font
        if not found.exists():
            raise Failed(f"no font {found}")
        shutil.copyfile(found, folder / font)
    if job.get("wallpaper"):
        wallpaper(folder / job["wallpaper"], job["width"], job["height"])
    return job


def frames_of(movie, width, height):
    size = width * height * 3
    with subprocess.Popen(["ffmpeg", "-v", "error", "-i", str(movie), "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], stdout=subprocess.PIPE) as proc:
        while len(data := proc.stdout.read(size)) == size:
            yield np.frombuffer(data, np.uint8).reshape(height, width, 3)
    if proc.returncode or data:
        raise Failed(f"cannot decode {movie}")


def shot_at(truth, frame):
    for run in truth["frames"]:
        if frame < run["same"]:
            return run["shot"]
        frame -= run["same"]
    raise Failed("the truth ends early")


def prove(truth, pictures, hidden):
    """Compare finished frames with the same frames drawn without every third secret letter. What differs is exactly
    those letters' ink, so it must lie in their boxes and every box must hold some."""
    grow, seen, stray, blank, letters, worst = 1, 0, 0, 0, 0, 0.0
    for (frame, k), without in hidden.items():
        change = np.abs(pictures[frame].astype(np.int16) - without).max(2)
        ink = change > 24
        inside = np.zeros(ink.shape, bool)
        for serial, x, y, w, h, alpha, part in shot_at(truth, frame)["letters"]:
            if serial % 3 != k:
                continue
            x0, y0, x1, y1 = int(x), int(y), int(np.ceil(x + w)), int(np.ceil(y + h))
            inside[max(0, y0 - grow):y1 + grow, max(0, x0 - grow):x1 + grow] = True
            # A cut-off or ghostly letter may leave nothing to see.
            if part >= 0.99 and alpha >= 0.3:
                letters += 1
                blank += change[y0:y1, x0:x1].max(initial=0) <= 12
        seen += int(ink.sum())
        stray += int((ink & ~inside).sum())
    return {"frames": len({f for f, _ in hidden}), "letters": letters, "ink": seen, "stray": stray, "blank": int(blank)}


def draw(name, work):
    """Render one case and check its truth. Leaves `work/set/<name>/` for the Mac."""
    started = time.monotonic()
    out, job_dir = work / "set" / name, work / "jobs" / name
    job = export(name, job_dir)
    stamp = hashlib.sha256()
    for path in [*sorted(job_dir.iterdir()), *sorted((FILMS / "films" / FILM).glob("*.blood"))]:
        stamp.update(path.read_bytes())
    stamp.update("".join(map(inspect.getsource, (draw, prove, wallpaper))).encode())
    engine = (FILMS / ".engines/current").resolve().name
    stamp = stamp.hexdigest() + engine
    note = out / "made.json"
    if note.exists() and (old := json.loads(note.read_text())).get("stamp") == stamp:
        return old["proof"] | {"seconds": 0.0}
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    films("run", FILM, job_dir, "--", "--dump-layout", "f0", "--json", SECRETS_TRUTH=str(out / "truth.json"))
    truth = json.loads((out / "truth.json").read_text())
    movie = work / f"{name}.rgb.mov"
    # Dim themes are the point of some cases, so the engine's contrast rule is off here.
    films("render", FILM, "--job", job_dir, "--out", movie, "--", "--no-verify")
    pick = sorted({0, job["frames"] - 1, *range(3, job["frames"], 11)})
    size = f"{job['width']}x{job['height']}"

    def without(k):
        folder = work / "hidden" / f"{name}-{k}"
        films("run", FILM, job_dir, "--", "--size", size, "--scale", "1", "--shutter-samples", "1", "--stills", folder, "--at", ",".join(f"f{f}" for f in pick), SECRETS_HIDE=str(k))
        found = {(f, k): np.asarray(Image.open(folder / f"f{f}.png").convert("RGB")) for f in pick}
        shutil.rmtree(folder)
        return found

    index, known, pictures = [], {}, {}
    for i, frame in enumerate(frames_of(movie, job["width"], job["height"])):
        key = hashlib.sha256(frame.tobytes()).hexdigest()
        if key not in known:
            known[key] = f"{i:03}.png"
            Image.fromarray(frame).save(out / known[key], compress_level=1)
        index.append(known[key])
        if i in pick:
            pictures[i] = frame
    movie.unlink()
    if len(index) != job["frames"] or sum(r["same"] for r in truth["frames"]) != job["frames"]:
        raise Failed(f"{name}: {len(index)} pictures for {job['frames']} frames")
    truth["pictures"] = index
    (out / "truth.json").write_text(json.dumps(truth, separators=(",", ":")))
    with ThreadPoolExecutor(3) as pool:
        hidden = {k: v for part in pool.map(without, range(3)) for k, v in part.items()}
    proof = prove(truth, pictures, hidden)
    if proof["letters"] == 0:
        raise Failed(f"{name}: no secret letter in the checked frames")
    if proof["blank"] or proof["stray"] > proof["ink"] * 0.001:
        raise Failed(f"{name}: the boxes do not match the picture: {proof}")
    note.write_text(json.dumps({"stamp": stamp, "proof": proof}))
    return proof | {"seconds": round(time.monotonic() - started, 1)}


def score(names, work, results, mac, mac_dir, film=()):
    """Run the shield over the set and bring back `results.json`, pictures and covers."""
    env = {"STREAMAPP_SCREENS": "{set}", "STREAMAPP_SCREENS_OUT": "{out}", "STREAMAPP_SCREENS_ONLY": ",".join(names), "STREAMAPP_SCREENS_FILM": ",".join(film)}
    test = ["swift", "test", "-c", "release", "--no-parallel", "--filter", "PrivacyScreens"]
    if platform.system() == "Darwin":
        run(test, "scoring", cwd=REPO, env=os.environ | {k: v.format(set=work / "set", out=results) for k, v in env.items()})
        return
    ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6", mac]
    try:
        run([*ssh, f"mkdir -p {shlex.quote(mac_dir)}/.build/screens"], "reaching the Mac")
        run(["rsync", "-a", "--delete", "--exclude", ".git", "--exclude", ".build", "--exclude", ".cache", "--exclude", "__pycache__", f"{REPO}/", f"{mac}:{mac_dir}/"], "copying the source to the Mac")
        run(["rsync", "-a", f"{work}/set/", f"{mac}:{mac_dir}/.build/screens/set/"], "copying the screens to the Mac")
        values = " ".join(f'{k}="{v.format(set="$PWD/.build/screens/set", out="$PWD/.build/screens/out")}"' for k, v in env.items())
        said = run([*ssh, f"cd {shlex.quote(mac_dir)} && test -f .build/aec/lib/libstreamapp_aec.a || python3 scripts/build-aec.py; {values} {shlex.join(test)}"], "scoring on the Mac")
        print("\n".join(line for line in said.splitlines() if re.match(r"[\w-]+: \d+ frames|\d+ screens", line)))
        results.mkdir(parents=True, exist_ok=True)
        run(["rsync", "-a", f"{mac}:{mac_dir}/.build/screens/out/", f"{results}/"], "copying the results back")
    except Failed as e:
        raise Failed(f"{e}\nThe screens are drawn and kept in {work}/set; run this again when the Mac answers.") from e


def clip(work, results, out):
    """A video of a few cases, the screen beside what the stream shows, and its poster."""
    fonts = FILMS / "films" / FILM / "fonts"
    head, small = (ImageFont.truetype(str(fonts / f"Inter-{n}.ttf"), s) for n, s in (("SemiBold", 34), ("Regular", 30)))
    movie = out / "screens.mp4"
    cmd = ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "1920x1080", "-r", str(cases.FPS), "-i", "-", "-c:v", "libx264", "-crf", "16", "-preset", "slow", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(movie)]
    with subprocess.Popen(cmd, stdin=subprocess.PIPE) as proc:
        for name, (x, y, caption) in cases.CLIP.items():
            truth = json.loads((work / "set" / name / "truth.json").read_text())
            page = Image.new("RGB", (1920, 1080), "#101214")
            pen = ImageDraw.Draw(page)
            pen.text((20, 40), "On your screen", "#ffffff", head)
            pen.text((970, 40), "On the stream", "#ffffff", head)
            pen.text((20, 1012), caption, "#c4cad0", small)
            for i in range(truth["scored"]):
                for left, picture in ((20, work / "set" / name / truth["pictures"][i]), (970, results / name / f"{i:03}.png")):
                    with Image.open(picture) as image:
                        page.paste(image.convert("RGB").crop((x, y, x + 930, y + 880)), (left, 104))
                proc.stdin.write(page.tobytes())
                if name == cases.POSTER[0] and i == cases.POSTER[1]:
                    page.save(out / "poster.jpg", quality=92)
        proc.stdin.close()
    if proc.returncode:
        raise Failed(f"ffmpeg could not write {movie}")
    return movie


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--only", help="case names, separated by commas")
    p.add_argument("--open", action="store_true", help="leave out the unseen cases")
    p.add_argument("--work", type=Path, default=Path(os.environ.get("STREAMAPP_SCREENS_WORK", REPO / ".cache/screens")), help="where drawn screens are kept")
    p.add_argument("--out", type=Path, default=None, help="where the report goes (default: WORK/report)")
    p.add_argument("--before", type=Path, help="an earlier results.json to compare with")
    p.add_argument("--mac", default="mac", help="ssh name of the Mac")
    p.add_argument("--mac-dir", default="src/streamapp-bloodshot", help="folder of its own on the Mac")
    p.add_argument("--clip", action="store_true", help="also make a video of a few cases, screen beside stream")
    p.add_argument("--draw-only", action="store_true", help="draw and check the screens, score nothing")
    o = p.parse_args()
    names = o.only.split(",") if o.only else list(cases.OPEN if o.open else cases.CASES)
    if unknown := [n for n in names if n not in cases.CASES]:
        raise Failed(f"no case {unknown[0]}; have: {' '.join(cases.CASES)}")
    film = list(cases.CLIP) if o.clip else []
    names += [n for n in film if n not in names]
    o.work.mkdir(parents=True, exist_ok=True)
    proofs = {}
    for name in names:
        proofs[name] = draw(name, o.work)
        print(f"{name}: {proofs[name]}", flush=True)
    if o.draw_only:
        return
    out = o.out or o.work / "report"
    started = time.monotonic()
    results = o.work / "results"
    score(names, o.work, results, o.mac, o.mac_dir, film)
    print(f"scored in {time.monotonic() - started:.0f} s")
    report.write(results, out, names, proofs, o.before)
    if film:
        print(clip(o.work, results, out))
    print(out / "index.html")


if __name__ == "__main__":
    try:
        main()
    except Failed as e:
        sys.exit(f"screens: {e}")
