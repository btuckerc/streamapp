"""The report on a scored set of screens: `index.html`, `results.json` and the pictures it shows."""

import html
import json

from PIL import Image, ImageDraw

import cases

WHY = {"reading": "never read as text", "pattern": "read, not recognised as a secret", "tracking": "recognised, cover elsewhere", "timing": "on screen between two looks"}
SETS = {"first": cases.FIRST, "second": cases.SECOND, "unseen": cases.UNSEEN}
TITLES = {"first": "Screens of the first round", "second": "Screens of the first round, unseen then", "unseen": "Screens unseen until the end"}
SHOWN = 12  # Worst leaks with pictures.

STYLE = """
:root{--ink:#1d2125;--soft:#667079;--line:#dfe3e6;--page:#fff;--bad:#b3261e}
@media(prefers-color-scheme:dark){:root{--ink:#e7eaec;--soft:#99a3ab;--line:#343a40;--page:#15181b;--bad:#ff8a80}}
body{font:15px/1.5 system-ui,sans-serif;color:var(--ink);background:var(--page);max-width:1240px;margin:0 auto;padding:32px 20px}
h1{font-size:26px;margin:0 0 4px}h2{font-size:19px;margin:40px 0 8px}p{max-width:76ch}
.wrap{overflow-x:auto}table{border-collapse:collapse;width:100%;font-size:13.5px}
th,td{padding:6px 10px;border-bottom:1px solid var(--line);text-align:right;vertical-align:top;font-variant-numeric:tabular-nums}
th{color:var(--soft);font-weight:500}td:first-child,th:first-child,td.l,th.l{text-align:left}
small,.soft{color:var(--soft)}.bad{color:var(--bad);font-weight:600}
figure{margin:20px 0 32px}figure div{display:grid;grid-template-columns:1fr 1fr;gap:8px}img{width:100%;border-radius:4px;display:block}
@media(max-width:700px){figure div{grid-template-columns:1fr}}
"""


def worst_of(case, key):
    return max((s[key] for s in case["secrets"] if s.get(key) is not None), default=None)


def seconds(frames):
    return "" if frames is None else f"{frames / cases.FPS:.2f} s"


def share(value):
    return "" if value is None else f"{value * 100:.1f}%"


def rows_of(results, proofs):
    """One flat row per case, for the table and the JSON."""
    out = []
    for r in results:
        never = [s for s in r["secrets"] if s["leakFrames"] and s.get("toCover") is None]
        out.append({
            "case": r["name"], "about": cases.CASES[r["name"]]["about"], "set": next(k for k, have in SETS.items() if r["name"] in have),
            "frames": r["frames"], "shield_off_leak_frames": r["offFrames"],
            "leak_frames": r["readableFrames"], "leak_letters": r["readableLetters"], "letters": r["letters"],
            "leak_frames_any_trace": r["leakFrames"], "leak_letters_any_trace": r["leakLetters"],
            "first_leak": r.get("firstReadable"), "longest_leak_frames": worst_of(r, "longest"),
            "to_cover_frames": max((s["toCover"] for s in r["secrets"] if s.get("toCover") is not None), default=None),
            "secrets": len(r["secrets"]), "secrets_leaking": sum(s["leakFrames"] > 0 for s in r["secrets"]), "secrets_never_covered": len(never),
            "causes": {k: r["causes"].get(k, 0) for k in WHY},
            "harmless_letters_covered": r["harmless"], "lookalikes_covered": r.get("lookalike"), "screen_covered": r["area"], "screen_covered_needlessly": r["excess"],
            "scans": r["scans"], "recognition_ms_per_second": r["visionMSPerSecond"], "tracking_ms_per_frame": r["trackingMSPerFrame"], "tracking_p95_ms": r["trackingP95MS"],
            "waiting_frames": r["waiting"], "box_proof": proofs.get(r["name"]),
        })
    return out


def total(rows):
    return {"cases": len(rows), "leaking": sum(r["leak_frames"] > 0 for r in rows), "leak_frames": sum(r["leak_frames"] for r in rows),
            "leak_letters": sum(r["leak_letters"] for r in rows), "letters": sum(r["letters"] for r in rows),
            "causes": {k: sum(r["causes"][k] for r in rows) for k in WHY},
            "harmless_letters_covered": sum(r["harmless_letters_covered"] for r in rows) / max(1, len(rows)),
            "screen_covered_needlessly": sum(r["screen_covered_needlessly"] for r in rows) / max(1, len(rows)),
            "recognition_ms_per_second": sum(r["recognition_ms_per_second"] for r in rows) / max(1, len(rows)),
            "tracking_ms_per_frame": sum(r["tracking_ms_per_frame"] for r in rows) / max(1, len(rows))}


def table(rows, before):
    head = ["Case", "Frames leaking", "Letters leaked", "First leak", "Longest leak", "Time to cover", "Why", "Harmless letters covered", "Lookalikes covered", "Needless cover", "Reading", "Tracking"]
    body = []
    for r in sorted(rows, key=lambda r: -r["leak_letters"]):
        was = before.get(r["case"])
        change = f'<br><small>was {was["leak_frames"]}</small>' if was and was["leak_frames"] != r["leak_frames"] else ""
        change2 = f'<br><small>was {was["leak_letters"]:,}</small>' if was and was["leak_letters"] != r["leak_letters"] else ""
        why = "<br>".join(f"{WHY[k]}: {n:,}" for k, n in r["causes"].items() if n)
        never = r["secrets_never_covered"]
        cover = f'<span class="bad">never, {never} of {r["secrets"]}</span>' if never else seconds(r["to_cover_frames"])
        bad = ' class="bad"' if r["leak_frames"] else ""
        cells = [f'<b>{r["case"]}</b><br><small>{html.escape(r["about"])}</small>', f'<span{bad}>{r["leak_frames"]}</span> of {r["frames"]}{change}',
                 f'{r["leak_letters"]:,}{change2}', "" if r["first_leak"] is None else f'frame {r["first_leak"]}', seconds(r["longest_leak_frames"]) if r["leak_frames"] else "", cover,
                 why, share(r["harmless_letters_covered"]), share(r["lookalikes_covered"]), share(r["screen_covered_needlessly"]),
                 f'{r["recognition_ms_per_second"]:.0f} ms/s', f'{r["tracking_ms_per_frame"]:.2f} ms']
        body.append("<tr>" + "".join(f'<td{" class=l" if i == 6 else ""}>{c}</td>' for i, c in enumerate(cells)) + "</tr>")
    return '<div class="wrap"><table><tr>' + "".join(f'<th{" class=l" if i == 6 else ""}>{h}</th>' for i, h in enumerate(head)) + "</tr>" + "".join(body) + "</table></div>"


def pictures(result, source, out):
    """The worst frame without and with the shield, cut to the part around what leaked, which is ringed."""
    clear = result["clear"]
    x0, y0 = min(b[0] for b in clear), min(b[1] for b in clear)
    x1, y1 = max(b[0] + b[2] for b in clear), max(b[1] + b[3] for b in clear)
    names = []
    for kind in ("-off", ""):
        image = Image.open(source / f"{result['name']}{kind}.png").convert("RGB")
        w, h = max(x1 - x0 + 240, 760), max(y1 - y0 + 160, 430)
        left, top = max(0, min(image.width - w, x0 - 160)), max(0, min(image.height - h, y0 - 100))
        if not kind:
            pen = ImageDraw.Draw(image)
            for x, y, bw, bh in clear:
                pen.line([(x, y + bh + 2), (x + bw, y + bh + 2)], fill="#ff3b30", width=2)
        name = f"leak-{result['name']}{kind}.jpg"
        image.crop((left, top, min(image.width, left + w), min(image.height, top + h))).save(out / name, quality=88)
        names.append(name)
    return names


def summary(name, t):
    if not t["cases"]:
        return ""
    return (f'<p><b>{name}:</b> {t["leaking"]} of {t["cases"]} screens leak; {t["leak_letters"]:,} of {t["letters"]:,} secret letters shown '
            f'({t["leak_letters"] / max(1, t["letters"]) * 100:.2f}%), over {t["leak_frames"]:,} frames. On average {share(t["harmless_letters_covered"])} of harmless letters '
            f'and {share(t["screen_covered_needlessly"])} of the screen are covered without need.</p>')


def write(source, out, names, proofs, before=None):
    results = [r for r in json.loads((source / "results.json").read_text()) if r["name"] in names]
    if missing := set(names) - {r["name"] for r in results}:
        raise SystemExit(f"screens: no result for {', '.join(sorted(missing))}")
    rows = rows_of(results, proofs)
    old = {r["case"]: r for r in json.loads(before.read_text())["cases"]} if before else {}
    out.mkdir(parents=True, exist_ok=True)
    groups = {k: [r for r in rows if r["set"] == k] for k in SETS}
    totals = {k: total(g) for k, g in groups.items()}
    details = {r["name"]: r["secrets"] for r in results}
    (out / "results.json").write_text(json.dumps({"totals": totals, "cases": rows, "secrets": details}, indent=1))
    parts = ["<!doctype html><html lang=en><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'><title>Privacy shield on fake screens</title><style>", STYLE,
             "</style><h1>Privacy shield on fake screens</h1><p class=soft>Every key is made up. A letter counts as leaked in a frame when less than 90% of it is covered while it is at least 30% opaque and half in view. "
             "Each screen runs 96 frames at 30 fps. With the shield off, every screen leaks.</p>",
             *(summary(TITLES[k], t) for k, t in totals.items())]
    for k, group in groups.items():
        if group:
            parts += [f"<h2>{TITLES[k]}</h2>", table(group, old)]
    leaks = sorted((r for r in results if r["clear"]), key=lambda r: -r["readableLetters"])[:SHOWN]
    if leaks:
        parts.append("<h2>Worst leaks</h2><p class=soft>Left without the shield, right as streamed. Letters in the clear are underlined in red.</p>")
    for r in leaks:
        off, on = pictures(r, source, out)
        reads = [f'<br>read as <code>{html.escape(s["read"])}</code>' for s in r["secrets"] if s.get("read")][:3]
        parts.append(f'<figure><div><img src="{off}" alt="without the shield"><img src="{on}" alt="with the shield"></div><figcaption><b>{r["name"]}</b>, frame {r["worst"]}: {len(r["clear"])} letters in the clear{"".join(reads)}</figcaption></figure>')
    parts.append("<h2>What this path leaves out</h2><p>The screens go straight into the shield's reading, tracking and planning. A live stream also has the system's screen capture, "
                 "its scaling from a Retina display, frames that only arrive when something changed, a window list read a moment after the picture, the drawing of covers on the graphics chip and the video encoder.</p></html>")
    (out / "index.html").write_text("".join(parts))
    return totals
