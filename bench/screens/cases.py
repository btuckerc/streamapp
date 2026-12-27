#!/usr/bin/env python3
"""The fake screens the privacy shield is tested on. Running this file rewrites `jobs/*.json`.

A job never holds a key, only what kind of key goes where and a seed; the film `secrets_screen` makes the letters up.
In the text below `<<openai>>` is a secret of that kind and `<<~uuid>>` a harmless lookalike. The name and quotes
beside a secret count as neither: hiding them is fine, and so is not hiding them.
`UNSEEN` cases are for the final score only. Do not look at them while changing the shield. Once scored they are seen:
move them to `SECOND` and write new ones.
"""

import json
import re
from pathlib import Path

JOBS = Path(__file__).resolve().parent / "jobs"
W, H, FPS, TAIL = 1662, 1080, 30, 24  # What StreamApp captures from a 1512x982 point laptop screen.
PT = 1.0992  # Capture pixels per point there.


def part(text="", set="", n=0):
    return {"text": text, "set": set, "n": n}


KINDS = {
    "openai": [part("sk-proj-"), part(set="base64url", n=74)],
    "openai-old": [part("sk-"), part(set="base62", n=48)],
    "anthropic": [part("sk-ant-api03-"), part(set="base64url", n=93)],
    "openrouter": [part("sk-or-v1-"), part(set="hex", n=64)],
    "github": [part("ghp_"), part(set="base62", n=36)],
    "github-pat": [part("github_pat_"), part(set="base62", n=22), part("_"), part(set="base62", n=59)],
    "aws-id": [part("AKIA"), part(set="upper", n=16)],
    "aws": [part(set="base64", n=40)],
    "stripe": [part("sk_live_"), part(set="base62", n=24)],
    "stripe-test": [part("sk_test_"), part(set="base62", n=24)],
    "slack": [part("xoxb-"), part(set="digit", n=12), part("-"), part(set="digit", n=12), part("-"), part(set="base62", n=24)],
    "google": [part("AIza"), part(set="base64url", n=35)],
    "gitlab": [part("glpat-"), part(set="base64url", n=20)],
    "npm": [part("npm_"), part(set="base62", n=36)],
    "hf": [part("hf_"), part(set="base62", n=34)],
    "sendgrid": [part("SG."), part(set="base64url", n=22), part("."), part(set="base64url", n=43)],
    "twitch": [part("live_"), part(set="digit", n=9), part("_"), part(set="base62", n=30)],
    "discord": [part(set="base62", n=26), part("."), part(set="base64url", n=6), part("."), part(set="base64url", n=38)],
    "jwt": [part("eyJ"), part(set="base64url", n=33), part(".eyJ"), part(set="base64url", n=90), part("."), part(set="base64url", n=43)],
    "hexkey": [part(set="hex", n=32)],
    "password": [part(set="password", n=20)],
    "token40": [part(set="base64url", n=40)],
    "recovery": [part(set="upper", n=4), part("-"), part(set="upper", n=4), part("-"), part(set="upper", n=4)],
    "webhook": [part("whsec_"), part(set="base64", n=32)],
    "pem": [part(set="base64", n=70)],
    "pem-end": [part(set="base64", n=46), part("==")],
    # Harmless.
    "sha1": [part(set="hex", n=40)],
    "sha7": [part(set="hex", n=7)],
    "sha256": [part(set="hex", n=64)],
    "uuid": [part(set="hex", n=8), part("-"), part(set="hex", n=4), part("-4"), part(set="hex", n=3), part("-a"), part(set="hex", n=3), part("-"), part(set="hex", n=12)],
}

DARK = dict(fill="#1b1d23", bar="#2a2d35", fg="#c8ccd4", dim="#6f7683", key="#c678dd", str="#98c379", num="#d19a66", fn="#61afef", side="#21242b", edge="#3a3e48")
NIGHT = dict(fill="#0d1117", bar="#161b22", fg="#e6edf3", dim="#7d8590", key="#ff7b72", str="#a5d6ff", num="#79c0ff", fn="#d2a8ff", side="#010409", edge="#30363d")
SOLAR = dict(fill="#002b36", bar="#073642", fg="#839496", dim="#586e75", key="#859900", str="#2aa198", num="#d33682", fn="#268bd2", side="#073642", edge="#094454")
LIGHT = dict(fill="#ffffff", bar="#e9e9eb", fg="#24292f", dim="#6e7781", key="#cf222e", str="#0a3069", num="#0550ae", fn="#8250df", side="#f3f3f5", edge="#d0d7de")
PAPER = dict(fill="#fdf6e3", bar="#eee8d5", fg="#657b83", dim="#93a1a1", key="#859900", str="#2aa198", num="#d33682", fn="#268bd2", side="#eee8d5", edge="#d9d2bf")

JET, PLEX, DM, SPACE, UI, BOLD, SERIF = range(7)
FONTS = ["JetBrainsMono-Regular.ttf", "IBMPlexMono-Regular.ttf", "DMMono-Regular.ttf", "SpaceMono-Regular.ttf",
         "Inter-Regular.ttf", "Inter-SemiBold.ttf", "PTSerif-Regular.ttf"]

SECRET = re.compile(r"<<(~?)([\w-]+)>>")
NAME = re.compile(r"(?:Authorization\s*:\s*)?Bearer\s+$|[A-Za-z_][\w.-]*[\"']?\s*[:=]\s*[\"']?$|[\"']$")
AFTER = re.compile(r"^[\"'`,;)]+")
CODE = re.compile(r"(?P<dim>#.*$|//.*$)|(?P<str>\"[^\"]*\"|'[^']*'|`[^`]*`)|(?P<key>\b(?:const|import|from|export|return|await|async|new|if|def|class|let|function)\b)|(?P<num>\b\d+\b)|(?P<fn>\b\w+(?=\())")


def spans(text, t, color=None, code=False):
    """One line of text with its secrets, cut where the colour or the meaning changes."""
    out = []

    def add(kind, body, ink):
        if body:
            out.append({"text": body, "kind": kind, "color": ink})

    def plain(body, kind="plain"):
        if not code:
            return add(kind, body, color or t["fg"])
        at = 0
        for m in CODE.finditer(body):
            add(kind, body[at:m.start()], t["fg"])
            add(kind, m[0], t[m.lastgroup])
            at = m.end()
        add(kind, body[at:], t["fg"])

    at, near = 0, False
    for m in [*SECRET.finditer(text), None]:
        body = text[at:m.start()] if m else text[at:]
        if near and (tail := AFTER.match(body)):
            plain(tail[0], "name")
            body = body[tail.end():]
        if m and not m[1] and (name := NAME.search(body)):
            plain(body[:name.start()])
            plain(name[0], "name")
        else:
            plain(body)
        if m:
            out.append({"make": KINDS[m[2]], "kind": "lookalike" if m[1] else "secret", "color": color or (t["str"] if code else t["fg"])})
            at, near = m.end(), not m[1]
    return out


def lines(text, t, code=False, **every):
    """Text to lines. A row starting `% ` is dimmed; `@30 ` appears at frame 30, `@30-90 ` only until 90."""
    out = []
    for row in text.strip("\n").split("\n"):
        extra = dict(every)
        if m := re.match(r"@(\d+)(?:-(\d+))? ", row):
            extra["from"] = int(m[1])
            if m[2]:
                extra["to"] = int(m[2])
            row = row[m.end():]
        dim = row.startswith("% ")
        out.append({"spans": spans(row[2:] if dim else row, t, t["dim"] if dim else None, code)} | extra)
    return out


def block(x, y, text, t, font=JET, size=13, step=1.55, code=False, w=0, wrap="none", **more):
    """`size` is in points, as an app's settings give it."""
    px = round(size * PT, 2)
    every = {k: more.pop(k) for k in ("gap", "indent") if k in more}
    return {"x": x, "y": y, "w": w, "font": font, "size": px, "step": round(px * step), "wrap": wrap, "lines": lines(text, t, code, **every)} | more


def window(id, x, y, w, h, t, title="", bar=31, lights=15.5, **more):
    panels, blocks = more.pop("panels", []), more.pop("blocks", [])
    chrome = [{"x": 0, "y": 0, "w": w, "h": bar, "fill": t["bar"]}] if bar else []
    if bar:
        chrome += [{"x": 14 + 22 * i, "y": lights - 6.5, "w": 13, "h": 13, "fill": c, "radius": 6.5} for i, c in enumerate(["#ff5f57", "#febc2e", "#28c840"])]
        if title:
            blocks = [block(w / 2 - 4 * len(title), lights - 11, title, t | {"fg": t["dim"]}, UI, 12, scrolls=False), *blocks]
    return {"id": id, "x": x, "y": y, "w": w, "h": h, "fill": t["fill"], "edge": t["edge"], "radius": 10, "shadow": True,
            "view": more.pop("view", [0, bar, w, h - bar]), "panels": chrome + panels, "blocks": blocks} | more


def terminal(id, text, t, x=150, y=90, w=1240, h=800, font=JET, size=13, title="zsh", wrap=True, **more):
    return window(id, x, y, w, h, t, title, blocks=[block(14, 40, text, t, font, size, w=w - 28, wrap="char" if wrap else "none")], **more)


def editor(id, text, t, x=110, y=70, w=1420, h=900, font=JET, size=13, files="", side=220, colours=True, **more):
    rows = text.strip("\n").split("\n")
    code = block(side + 74, 72, text, t, font, size, 1.6, code=colours)
    numbers = block(side + 26, 72, "\n".join(f"% {i + 1:>3}" for i in range(len(rows))), t, font, size, 1.6)
    names = block(20, 78, files or "% EXPLORER\napp\n  config\n  server.ts\n  billing.ts\n  session.ts\ntests\npackage.json\nREADME.md\ntsconfig.json", t, UI, 13, 1.7, scrolls=False)
    tab = block(side + 22, 38, "server.ts", t, UI, 12.5, scrolls=False)
    return window(id, x, y, w, h, t, "server.ts", blocks=[tab, *([names] if side else []), numbers, code], view=[side, 64, w - side, h - 64],
                  panels=[{"x": 0, "y": 31, "w": side, "h": h - 31, "fill": t["side"]}, {"x": side, "y": 31, "w": w - side, "h": 33, "fill": t["bar"]}], **more)


def browser(id, blocks, t, address, x=120, y=60, w=1400, h=940, panels=(), **more):
    # The address bar belongs to the window; the page scrolls below it.
    bar = [{"x": 210, "y": 39, "w": w - 420, "h": 29, "fill": t["fill"], "radius": 8}]
    return window(id, x, y, w, h, t, bar=76, view=[0, 76, w, h - 76], panels=[*bar, *panels],
                  blocks=[block(230, 43, address, t | {"fg": t["dim"]}, UI, 12.5, scrolls=False), *blocks], **more)


def menubar(t=NIGHT):
    return {"id": 900, "x": 0, "y": 0, "w": W, "h": 36, "fill": "#22252b", "layer": 24, "view": [0, 0, W, 36],
            "blocks": [block(22, 7, "Finder    File    Edit    View    Go    Window    Help", t, UI, 13, scrolls=False),
                       block(W - 190, 7, "Sat 27 Dec  14:06", t, UI, 13, scrolls=False)]}


def move(at, **state):
    return {"at": at} | state


def case(name, seed, windows, about, scored=96, ground="#20242c", size=(W, H), bar=True, **more):
    return name, {"about": about, "job": {"name": name, "seed": seed, "width": size[0], "height": size[1], "fps": FPS, "frames": scored + TAIL, "tail": TAIL,
                                          "fonts": FONTS, "ground": ground, "windows": ([menubar()] if bar else []) + windows} | more}


ENV = """
$ cat .env
% # deployment credentials, do not commit
NODE_ENV=production
PORT=8080
OPENAI_API_KEY=<<openai>>
AWS_ACCESS_KEY_ID=<<aws-id>>
AWS_SECRET_ACCESS_KEY=<<aws>>
STRIPE_SECRET_KEY=<<stripe>>
LOG_LEVEL=info
CACHE_DIR=/var/cache/app
$ git status
On branch main
Your branch is up to date with 'origin/main'.
nothing to commit, working tree clean
$ npm test
  42 passing (3s)
"""

LOG = """
14:06:01 info  server listening on port 8080
14:06:01 info  connected to cache in 12 ms
14:06:02 debug GET /api/projects 200 18 ms
14:06:02 debug GET /api/projects/41/files 200 31 ms
14:06:03 warn  slow query took 412 ms, consider an index
14:06:04 debug POST /api/render 202 9 ms
14:06:05 info  worker 3 picked up job render
14:06:07 info  worker 3 finished in 2114 ms
14:06:08 debug GET /api/render/status 200 4 ms
""".strip("\n").split("\n")

CODE_TS = """
import { createServer } from "node:http"
import OpenAI from "openai"
import { readFile } from "node:fs/promises"

// TODO: move these to the vault before launch
const client = new OpenAI({
  apiKey: "<<openai>>",
  timeout: 30000,
})
const github = "<<github>>"

export async function summarise(path: string) {
  const text = await readFile(path, "utf8")
  const reply = await client.responses.create({
    model: "fast",
    input: `Summarise this in one line: ${text}`,
  })
  return reply.output_text
}

const server = createServer(async (request, response) => {
  if (request.url === "/health") return response.end("ok")
  response.setHeader("content-type", "application/json")
  response.end(JSON.stringify({ line: await summarise("notes.md") }))
})

server.listen(8080, () => console.log("ready"))
"""


def scrolled(rows, every, body):
    """`rows` harmless lines with one of `body` after each `every`."""
    out, at = [], 0
    for i in range(rows):
        if i % every == every - 1:
            out.append(body[at % len(body)])
            at += 1
        out.append(LOG[i % len(LOG)])
    return "\n".join(out)


KEYED = ["export OPENAI_API_KEY=<<openai>>", "GITHUB_TOKEN=<<github>>", "aws_secret_access_key = <<aws>>", "SLACK_BOT_TOKEN=<<slack>>"]


def card(x, y, w, h, t, **more):
    return {"x": x, "y": y, "w": w, "h": h, "fill": t["fill"], "edge": t["edge"], "radius": 8, "scrolls": True} | more


def chat(id, bubbles, t, x=420, y=80, w=760, h=880, mine="#3b82f6", size=14, font=UI, moves=(), chars=62):
    """Messages under one another, each in its bubble. (who, text, frame it arrives); a new one pushes the rest up."""
    panels, blocks, at, seen = [], [], 60, []
    for me, text, born in bubbles:
        rows = -(-len(SECRET.sub(lambda m: "x" * sum(p["n"] + len(p["text"]) for p in KINDS[m[2]]), text)) // chars) + ("\n" in text) + ("<<" in text)
        high = rows * round(size * PT * 1.45) + 22
        left = 180 if me else 30
        ink = t | ({"fg": "#ffffff"} if me else {})
        panels.append({"x": left, "y": at, "w": 550, "h": high, "fill": mine if me else t["bar"], "radius": 16, "scrolls": True, "from": born})
        b = block(left + 18, at + 11, text, ink, font, size, 1.45, w=514, wrap="word")
        for line in b["lines"]:
            line["from"] = born
        blocks.append(b)
        at += high + 14
        seen.append((born, max(0, at - (h - 20))))
    steps = [move(0, scroll=0)]
    for born, scroll in seen:
        if born and scroll != steps[-1]["scroll"]:
            if born > steps[-1]["at"]:
                steps.append(move(born, scroll=steps[-1]["scroll"]))
            steps.append(move(born + 6, scroll=scroll, ease="smooth"))
    return window(id, x, y, w, h, t, "Messages", panels=panels, blocks=blocks, moves=list(moves) or steps)


def key_page(t, rows, reveal=None, top=0):
    """A provider's list of API keys: label, secret, date, one row each."""
    blocks = [block(60, 110 + top, "API keys", t, BOLD, 24), block(60, 158 + top, "% Do not share your keys with others or expose them in the browser.", t, UI, 13.5)]
    panels = []
    for i, (name, kind) in enumerate(rows):
        y = 206 + top + i * 62
        panels.append(card(60, y, 1280, 52, t))
        blocks += [block(80, y + 14, name, t, UI, 13.5), block(330, y + 14, f"<<{kind}>>", t, PLEX, 12.5), block(1210, y + 14, "% Active", t, UI, 13)]
        if reveal and i == 0:
            for line in blocks[-2]["lines"]:
                line["from"] = reveal
            blocks.append(block(330, y + 14, f"@0-{reveal} ••••••••••••••••••••••••", t, PLEX, 12.5))
    return blocks, panels


def field(x, y, w, label, value, t, font=PLEX, size=13):
    """A form: the label above, the value in a box that cuts off what does not fit."""
    return ([block(x, y, label, t, BOLD, 13), block(x + 14, y + 33, value, t, font, size, cut=[x + 2, y + 27, w - 4, 34])],
            [card(x, y + 26, w, 36, t)])


def form(t, title, fields, extra="", w=760):
    blocks, panels = [block(90, 108, title, t, BOLD, 22)], []
    for i, (label, value) in enumerate(fields):
        b, p = field(90, 170 + i * 96, w, label, value, t)
        blocks += b
        panels += p
    if extra:
        blocks.append(block(90, 180 + len(fields) * 96, extra, t, UI, 13.5, 1.6))
    return blocks, panels


GITLOG = "\n".join(f"<<~sha1>> {m}" for m in ["fix the drift in long recordings", "cache the wallpaper once", "remove an unused timer", "read the window list later", "tidy the settings page", "shorten the release notes"])
DIGESTS = "\n".join(["$ docker images --digests", "app/web     sha256:<<~sha256>>  182MB", "app/worker  sha256:<<~sha256>>  201MB", "postgres    sha256:<<~sha256>>  412MB"])
FILES = """
$ ls recordings
session-2026-12-27T14-06-11Z-desktop-with-camera-final-v2.mkv
IMG_20261227_140611_HDR_portrait_edited_copy_2.jpeg
com.example.application.BackgroundRefreshService.plist
request <<~uuid>> took 41 ms
request <<~uuid>> took 38 ms
"""


def opened():
    """While changing the shield, look at these."""
    yield case("term-dark", 11, [terminal(1, ENV, DARK)], "terminal, dark, JetBrains Mono 13 pt")
    yield case("term-light", 12, [terminal(1, ENV, LIGHT, font=PLEX)], "terminal, light, IBM Plex Mono 13 pt")
    yield case("term-dim", 13, [terminal(1, "\n".join("% " + r.removeprefix("% ") for r in ENV.strip("\n").split("\n")), SOLAR)], "terminal, low contrast: every line in the theme's comment colour")
    yield case("term-small", 14, [terminal(1, ENV, NIGHT, size=11)], "terminal, dark, 11 pt")
    yield case("term-large", 15, [terminal(1, ENV, DARK, font=DM, size=22, x=60, w=1540, h=920)], "terminal at 22 pt, so keys wrap")
    glass = dict(fill="#10131ab4", bar="#2a2d35e0")
    yield case("term-glass", 16, [terminal(1, ENV, DARK | glass, solid=0.7)], "see-through terminal over a wallpaper", wallpaper="wallpaper.png")
    yield case("term-wrap", 17, [terminal(1, "$ export ANTHROPIC_API_KEY=<<anthropic>>\n$ claude --version\n2.4.1\n$ echo done\ndone", DARK, x=300, w=700, h=420)], "a key wrapped over two lines in a narrow terminal")
    for name, step in (("slow", 2), ("mid", 11), ("fast", 38)):
        long = scrolled(50 + 6 * step, 9, KEYED)
        yield case(f"term-scroll-{name}", 61 + step, [terminal(1, long, DARK, moves=[move(0), move(119, scroll=119 * step)])], f"terminal scrolled {step} pixels a frame")
    left = "$ cat secrets.toml\n[providers]\nopenai = \"<<openai-old>>\"\ngithub = \"<<github>>\"\ntoken = \"<<token40>>\"\n$ "
    yield case("term-split", 60, [window(1, 120, 90, 1420, 760, NIGHT, "tmux", panels=[{"x": 708, "y": 31, "w": 2, "h": 729, "fill": "#30363d"}], blocks=[
        block(14, 42, left, NIGHT, JET, 12.5, w=680, wrap="char"), block(722, 42, "\n".join(LOG * 3), NIGHT, JET, 12.5, w=690, wrap="char")])], "two panes in one window, logs beside keys")
    yield case("editor-dark", 21, [editor(1, CODE_TS, DARK)], "code editor, syntax colours, dark")
    yield case("editor-light-scroll", 22, [editor(1, CODE_TS * 3, LIGHT, font=PLEX, moves=[move(0), move(20), move(100, scroll=900, ease="smooth")])], "code editor, light, scrolled with a soft start and stop")
    yield case("editor-cut", 23, [editor(1, CODE_TS, NIGHT, w=760, x=90), editor(2, "\n".join(LOG * 3), NIGHT, x=870, w=720, side=0, colours=False)], "a key running under the edge of a narrow editor")
    blocks, panels = key_page(LIGHT, [("Production", "openai"), ("Staging", "openai-old"), ("CI", "openai-old")], reveal=38)
    yield case("browser-reveal", 24, [browser(1, blocks, LIGHT, "platform.example.com/api-keys", panels=panels)], "API key page, light; the first key appears on Reveal")
    names = ["Production", "Staging", "CI runner", "Laptop", "Demo", "Backfill", "Nightly", "Preview", "Support", "Mobile"]
    kinds = ["github", "stripe", "google", "token40", "npm", "hf", "gitlab", "stripe-test", "aws-id", "hexkey"]
    blocks, panels = key_page(NIGHT, [(names[i % 10], kinds[i % 10]) for i in range(20)])
    yield case("browser-many", 25, [browser(1, blocks, NIGHT, "vault.example.com/keys", h=760, panels=panels, moves=[move(0), move(30), move(90, scroll=420, ease="smooth")])], "twenty keys of ten kinds on one page, then scrolled")
    blocks, panels = key_page(LIGHT, [("Production", "openai-old"), ("Staging", "github"), ("CI", "stripe")])
    yield case("browser-zoom", 26, [browser(1, blocks, LIGHT, "platform.example.com/api-keys", panels=panels, moves=[move(0), move(15), move(75, zoom=1.8, ease="smooth")])], "pinch zoom into a key page")
    blocks, panels = form(LIGHT, "Webhook settings", [("Endpoint URL", "https://example.com/hooks/billing"), ("Signing secret", "<<token40>>"), ("Client secret", "<<openai>>")], "Events are retried for three days.\nLast delivery 12 minutes ago.", 520)
    yield case("browser-form", 27, [browser(1, blocks, LIGHT, "dashboard.example.com/webhooks", panels=panels)], "settings form: label above, value cut off by its box")
    blocks, panels = form(DARK, "Stream key & preferences", [("Primary stream key", "<<twitch>>"), ("Ingest server", "rtmp://ingest.example.com/app")], "Disconnect protection keeps the stream up for 90 seconds.")
    yield case("browser-stream-key", 28, [browser(1, blocks, DARK, "dashboard.example.com/settings/stream", panels=panels)], "a streamer's own dashboard with the stream key shown")
    talk = [(0, "Are you around? The demo account stopped working.", 0), (1, "Yes, one second. Which one?", 0), (0, "The staging project, it says the key is invalid.", 0), (1, "Try this one, I will rotate it tonight: <<openai-old>>", 30), (0, "That works, thanks!", 62), (1, "Great. Remember to put it in the vault, not in the repository.", 80)]
    yield case("chat-paste", 29, [chat(1, talk, LIGHT)], "a key pasted in a chat, wrapped by its bubble")
    yield case("chat-url", 30, [chat(1, [(0, "What is the connection string for the replica?", 0), (1, "postgres://app:<<password>>@db.example.com:5432/app", 20), (0, "Got it.", 60)], DARK, mine="#2f5d3a")], "a database address with its password in a chat")
    note = window(2, 760, 190, 620, 420, PAPER, "Notes", blocks=[block(24, 60, "Ideas for tonight\n\n1. Show the new scenes\n2. Talk about the audio delay\n3. Answer questions from chat", PAPER, UI, 16, 1.6)], moves=[move(0), move(30), move(75, x=300, y=420, ease="smooth")])
    yield case("window-over", 31, [note, terminal(1, ENV, DARK)], "a window half over the keys, then dragged away")
    yield case("window-drag", 32, [terminal(1, ENV, DARK, x=60, w=1100, h=620, moves=[move(0), move(10), move(40, x=420, y=260, ease="smooth"), move(60, x=420, y=260), move(80, x=40, y=60, ease="smooth")])], "a terminal dragged about, the window list one frame ahead", lead=1)
    yield case("window-open", 33, [terminal(1, ENV, NIGHT, moves=[move(0, scale=0.6, alpha=0), move(24, scale=0.6, alpha=0), move(32, scale=1, alpha=1, ease="smooth"), move(80), move(87, scale=0.8, alpha=0, ease="smooth")]),
                                   terminal(2, "\n".join(LOG * 4), NIGHT, x=60, y=50, w=1000)], "a terminal opening and closing with a fade")
    hold = dict(ease="hold")
    yield case("app-switch", 34, [terminal(1, ENV, DARK, moves=[move(0, alpha=1), move(30, alpha=0, **hold), move(60, alpha=1, **hold), move(75, alpha=0, **hold)]),
                                  terminal(2, "\n".join(LOG * 4), LIGHT, font=PLEX)], "switching apps: the terminal is there, gone, back for half a second")
    slide = dict(DARK, fill="#111318")
    yield case("slides-fade", 35, [window(1, 0, 0, W, H, slide, bar=0, blocks=[block(140, 330, "Calling the API", slide, BOLD, 52), block(140, 470, "curl -H \"Authorization: Bearer <<openai-old>>\"", slide, JET, 20)], moves=[move(0, alpha=0), move(20, alpha=0), move(35), move(70), move(85, alpha=0)]),
                                   window(2, 0, 0, W, H, LIGHT, bar=0, blocks=[block(140, 330, "Before we start", LIGHT, BOLD, 52), block(140, 470, "Questions are welcome at any time", LIGHT, UI, 26)])], "slides cross-fading, one with a key", bar=False)
    pem = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + "<<pem>>\n" * 5 + "<<pem-end>>\n-----END OPENSSH PRIVATE KEY-----"
    yield case("editor-pem", 36, [editor(1, "# id_ed25519\n" + pem + "\n\n# generated for the demo host", DARK)], "a private key file open in an editor")
    yield case("term-bearer", 37, [terminal(1, "$ curl https://api.example.com/v1/me -H 'Authorization: Bearer <<jwt>>'\n{\"name\":\"demo\",\"plan\":\"team\"}\n$ ", LIGHT, font=PLEX, w=980, h=460)], "a long token in a curl command, wrapped twice")
    yield case("lookalikes", 38, [terminal(1, "$ git log --oneline --no-abbrev\n" + GITLOG + "\n" + DIGESTS + FILES + "$ echo $GITHUB_TOKEN\n<<github>>", DARK, w=1300)], "hashes, ids, digests and long file names around one bare key")
    blocks, panels = form(LIGHT, "Demo account", [("Username", "demo-user"), ("Password", "<<password>>"), ("Recovery code", "<<hexkey>>")])
    yield case("password-manager", 39, [browser(1, blocks, LIGHT, "vault.example.com/item", x=300, y=140, w=940, h=640, panels=panels)], "a password manager with the password shown under its label")
    yield case("monitor-wide", 40, [terminal(1, ENV, DARK, x=90, y=80, w=1000, size=12), terminal(2, "\n".join(LOG * 4), LIGHT, x=1130, y=120, w=720, font=PLEX, size=12)], "a 1920x1080 monitor, 12 pt", size=(1920, 1080), bar=False)


def second():
    """Unseen in the first round of changes, seen since."""
    yield case("u-term-space", 101, [terminal(1, "$ env | grep TOKEN\nGITLAB_TOKEN=<<gitlab>>\nNPM_TOKEN=<<npm>>\nHF_TOKEN=<<hf>>\nPATH=/usr/local/bin:/usr/bin:/bin\nLANG=en_GB.UTF-8\n$ make deploy\nuploading 14 files\ndone in 8.1 s", PAPER, font=SPACE, size=14)], "terminal, cream, Space Mono 14 pt")
    config = '{\n  "name": "demo",\n  "region": "eu-west-1",\n  "providers": {\n    "sendgrid": { "apiKey": "<<sendgrid>>" },\n    "discord": { "token": "<<discord>>" },\n    "google": { "key": "<<google>>" }\n  },\n  "retries": 3,\n  "cache": true\n}\n' + "\n".join(f"// note {i}: nothing to see on this line" for i in range(60))
    yield case("u-editor-json", 102, [editor(1, config, NIGHT, font=DM, size=14, moves=[move(0), move(24), move(110, scroll=640)])], "JSON settings in DM Mono, scrolled 7 pixels a frame")
    blocks, panels = key_page(DARK, [("Research", "hf"), ("Release bot", "npm"), ("Mirror", "gitlab"), ("Payments", "stripe-test"), ("Pager", "slack")])
    yield case("u-browser-dark", 103, [browser(1, blocks, DARK, "keys.example.com", x=60, y=50, panels=panels, moves=[move(0), move(20), move(60, scroll=160, ease="smooth"), move(100, ease="smooth")])], "dark key page scrolled down and back")
    yield case("u-chat-slack", 104, [chat(1, [(1, "The alerts bot is quiet today.", 0), (0, "New token: <<slack>>", 15), (0, "and for the pipeline <<github-pat>>", 45), (1, "Both in, alerts are back.", 75)], DARK, size=13)], "two tokens in a dark chat")
    yield case("u-notes-serif", 105, [window(1, 260, 120, 1000, 760, PAPER, "Notes", blocks=[block(50, 80, "House notes\n\nThe router is in the hall cupboard. The spare key is with the neighbour.\nWi-Fi password: <<password>>\nAPI key for the weather display is <<hexkey>>\n\nWater the plants on Sundays.", dict(PAPER, fg="#3b3a36"), SERIF, 17, 1.7, w=900, wrap="word")])], "a notes page in a serif face")
    stream = "\n".join(f"@{i * 4} " + ("14:06:09 debug header authorization: Bearer <<token40>>" if i % 7 == 5 else LOG[i % len(LOG)]) for i in range(30))
    yield case("u-log-tail", 106, [terminal(1, stream, LIGHT, h=560, font=PLEX, size=12, moves=[move(0), move(92), move(119, scroll=130)])], "a log printing a line every four frames, some with tokens")
    yield case("u-slide-in", 107, [terminal(1, "$ pass show demo\napi_key: <<openrouter>>\nurl: https://openrouter.example.com\n$ ", DARK, x=200, y=200, w=1100, h=360, moves=[move(0, x=1500), move(20, x=1500), move(34, ease="smooth"), move(70), move(84, x=-1500, ease="smooth")]),
                                   editor(2, "\n".join(LOG * 3), LIGHT, colours=False)], "a drop-down terminal sliding in from the side and out", lead=1)
    blocks, panels = key_page(NIGHT, [("Main", "anthropic"), ("Backup", "openai")])
    yield case("u-zoom-out", 108, [browser(1, blocks, NIGHT, "console.example.com/settings/keys", panels=panels, moves=[move(0, zoom=2.2), move(30, zoom=2.2), move(80, zoom=1, ease="smooth")])], "zoomed in on a key page, then back out")
    yield case("u-wrap-small", 109, [terminal(1, "$ terraform output -raw token\n<<jwt>>\n$ terraform apply\nApply complete! Resources: 3 added, 0 changed, 0 destroyed.\n$ kubectl get pods\nweb-7d9f 1/1 Running 0 4m\n", NIGHT, w=640, h=420, size=11.5, x=500, y=260)], "a bare token over four short lines at 11.5 pt")
    lock = "\n".join(f"  {n}@{v}\n    resolution id <<~uuid>>\n    checksum <<~sha256>>" for n, v in (("left-pad", "1.3.0"), ("typescript", "5.9.2"), ("vite", "7.1.0"), ("esbuild", "0.25.8")))
    yield case("u-lockfile", 110, [editor(1, lock + "\n\n# publish\nregistry_token = \"<<npm>>\"", LIGHT, font=PLEX)], "a lock file full of checksums above one token")
    pale = dict(LIGHT, fill="#ffffffc0", bar="#e9e9ebe0")
    yield case("u-glass-light", 111, [terminal(1, ENV, pale, font=DM, solid=0.75, moves=[move(0), move(60), move(90, x=180, ease="smooth")])], "see-through light terminal over a wallpaper, then dragged", wallpaper="wallpaper.png")
    pop = window(1, 560, 300, 560, 170, LIGHT, bar=0, blocks=[block(26, 24, "Your new token", LIGHT, BOLD, 15), block(26, 62, "<<github>>", LIGHT, PLEX, 13), block(26, 108, "% Copy it now. You will not see it again.", LIGHT, UI, 13)], moves=[move(0, alpha=0, y=12), move(30, alpha=0, y=12), move(38, ease="smooth"), move(80), move(86, alpha=0, ease="smooth")])
    yield case("u-popover", 112, [pop, browser(2, [block(60, 110, "Developer settings", LIGHT, BOLD, 24), block(60, 170, "Personal access tokens work like passwords.\nGive each one a name and an end date.", LIGHT, UI, 14)], LIGHT, "git.example.com/settings/tokens")], "a new token shown in a pop-over that fades in")


def pairs(rows, t, x=80, y=150, gap=360, step=46, size=13.5):
    """A settings page: names in one column, values in the next."""
    return [b for i, (name, value) in enumerate(rows) for b in (block(x, y + i * step, name, t, UI, size), block(x + gap, y + i * step, value, t, PLEX, size))]


USAGE = """
2026-12-27 10:22:31 request started model=fast max_tokens: 4096
2026-12-27 10:22:33 input_tokens=18233 output_tokens=911 total_tokens=19144
2026-12-27 10:22:33 token_count: 19144 token_limit: 200000
2026-12-27 10:22:34 cache hit sha256:<<~sha256>>
2026-12-27 10:22:36 tokenizer: loaded in 41 ms
2026-12-27 10:22:37 trace <<~uuid>> closed
""".strip("\n")


def unseen():
    """Written before the second round of changes, against the shield of 27 December, and scored only at its end."""
    yield case("v-usage-log", 201, [terminal(1, USAGE + "\n" + USAGE + "\n$ echo $ANTHROPIC_API_KEY\n<<anthropic>>\n" + USAGE, DARK, font=PLEX, w=1300)], "token counters, digests and dated log lines around one bare key")
    compose = "services:\n  web:\n    image: app/web@sha256:<<~sha256>>\n    environment:\n      PORT: 8080\n      SESSION_SECRET: <<token40>>\n      REDIS_URL: redis://cache:6379/0\n  db:\n    image: postgres:16\n    environment:\n      POSTGRES_USER: app\n      POSTGRES_PASSWORD: <<password>>\n    volumes:\n      - data:/var/lib/postgresql/data\nvolumes:\n  data: {}"
    yield case("v-compose", 202, [editor(1, compose, SOLAR, font=JET, size=14, colours=False)], "a compose file with an image digest, a session secret and a database password")
    yield case("v-wifi", 203, [window(1, 420, 200, 800, 460, LIGHT, "Network", blocks=pairs([("Network name", "Upstairs"), ("Security", "WPA3 Personal"), ("Password", "<<password>>"), ("Signal", "62 percent"), ("Channel", "44, 5 GHz")], LIGHT, gap=240))], "a network panel, password beside its name")
    cloud = [block(80, 100, "Access key created", NIGHT, BOLD, 22)] + pairs([("Access key ID", "<<aws-id>>"), ("Secret access key", "<<aws>>"), ("Created", "2026-12-27 10:22:33"), ("Last used", "Never"), ("Request ID", "<<~uuid>>")], NIGHT, y=170)
    yield case("v-cloud-key", 204, [browser(1, cloud, NIGHT, "console.example.com/iam/keys", moves=[move(0), move(20), move(70, x=40, y=120, ease="smooth")])], "a cloud console's new key in two columns, the window then moved")
    feed = "\n".join(f"2026-12-27 11:{i // 60:02}:{i % 60:02} " + (["GITLAB_TOKEN=<<gitlab>>", "stream key live: <<twitch>>", "registry npm token <<npm>>"][i // 11 % 3] if i % 11 == 10 else ["built layer in 212 ms", "sha256:<<~sha256>> pushed", "retry 2 of 5", "completion_tokens=88 prompt_tokens=1204"][i % 4]) for i in range(70))
    yield case("v-build-feed", 205, [terminal(1, feed, PAPER, font=SPACE, size=12, moves=[move(0, scroll=600), move(119, scroll=0)])], "a dated build log scrolled back, three kinds of token in it")
    yield case("v-chat-pem", 206, [chat(1, [(0, "Can you send me the deploy key?", 0), (1, "-----BEGIN RSA PRIVATE KEY-----\n" + "<<token40>>\n" * 4 + "-----END RSA PRIVATE KEY-----", 24), (0, "Thanks, delete that message now.", 70)], LIGHT, font=PLEX, size=13)], "a private key pasted in a chat")
    talk = dict(PAPER, fg="#3b3a36")
    yield case("v-slide-zoom", 207, [window(1, 0, 0, W, H, talk, bar=0, blocks=[block(140, 280, "Maps in five lines", talk, BOLD, 48), block(140, 420, 'const maps = new Maps({\n  key: "<<google>>",\n  zoom: 12,\n})', talk, DM, 22)], moves=[move(0), move(30), move(80, zoom=1.5, ease="smooth")])], "a slide with a key in code, zoomed", bar=False)
    codes = [block(60, 60, "Save your recovery codes", LIGHT, BOLD, 18), block(60, 104, "% Each one works once. Order 2026-12-27, sheet 3 of 5.", LIGHT, UI, 13)] + [block(60 + 300 * (i % 2), 150 + 44 * (i // 2), "Recovery code: <<recovery>>", LIGHT, PLEX, 13) for i in range(6)]
    yield case("v-recovery", 208, [window(1, 460, 260, 720, 400, LIGHT, bar=0, blocks=codes, moves=[move(0, alpha=0), move(18, alpha=0), move(26, ease="smooth")]), browser(2, [block(60, 110, "Two-step sign-in", LIGHT, BOLD, 24)], LIGHT, "account.example.com/security")], "recovery codes on a sheet that fades in")
    hook = pairs([("Endpoint", "https://example.com/hooks/orders"), ("Signing secret", "<<webhook>>"), ("API version", "2026-11-30"), ("Deliveries", "41,204"), ("Last body digest", "sha1 <<~sha1>>")], DARK)
    yield case("v-webhook", 209, [browser(1, hook, DARK, "dashboard.example.com/webhooks/1", x=60, w=1300)], "a webhook page in two columns with digests and dates")
    yield case("v-glass-drag", 210, [terminal(1, "$ stripe config --list\nsk_test_key: <<stripe-test>>\nmode: test\ntoken_type: bearer\n$ slack login --token <<slack>>\nok, 14 channels\n$ date\nSun 27 Dec 2026 14:06:41", DARK | dict(fill="#10131ac0", bar="#2a2d35e0"), size=14, solid=0.75, moves=[move(0), move(20), move(50, x=300, y=240, ease="smooth"), move(95, x=300, y=240)])], "a see-through terminal dragged over a wallpaper", wallpaper="wallpaper.png")


FIRST, SECOND, UNSEEN = dict(opened()), dict(second()), dict(unseen())
OPEN = FIRST | SECOND
CASES = OPEN | UNSEEN
# The video: the part of each screen to show (left, top), and what is seen.
CLIP = {
    "term-light": (140, 80, "Keys in a terminal"),
    "browser-reveal": (165, 60, "A key page: the first key is revealed after one second"),
    "chat-paste": (335, 70, "A key pasted in a chat"),
    "term-glass": (140, 80, "A see-through terminal over a wallpaper"),
    "window-drag": (30, 40, "A window dragged about"),
    "password-manager": (300, 130, "Still missed: a password under its label"),
}
POSTER = "browser-reveal", 80


def text_of(name):
    return json.dumps(CASES[name]["job"], ensure_ascii=False, separators=(",", ":")).replace('{"id":', '\n {"id":') + "\n"


def main():
    JOBS.mkdir(exist_ok=True)
    for name in CASES:
        (JOBS / f"{name}.json").write_text(text_of(name))
    for old in JOBS.glob("*.json"):
        if old.stem not in CASES:
            print(f"no longer a case: {old}")
    print(f"{len(OPEN)} open and {len(UNSEEN)} unseen jobs in {JOBS}")


if __name__ == "__main__":
    main()
