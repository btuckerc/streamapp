#!/usr/bin/env python3
"""Build an optional Linux Blood library from three trusted source trees."""

import argparse
import ctypes
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def module(path, namespace, required):
    # These packages use one source file and a literal FFI symbols array.
    # Reject changes to that layout instead of silently dropping exports.
    source = path.read_text(encoding="utf-8")
    header, _, body = source.partition("\n")
    code = re.sub(r"//[^\n]*", "", body)
    if header.strip() != f"namespace {namespace}" or re.search(r"\bnamespace\b", code):
        raise ValueError(f"{path}: expected a single namespace {namespace}")

    exports = re.findall(r'^\s*@export\s*\(\s*"([A-Za-z_]\w*)"\s*\)\s*$', code, re.M | re.ASCII)
    if len(exports) != code.count("@export") or len(set(exports)) != len(exports):
        raise ValueError(f"{path}: malformed or duplicate export")
    manifest = path.with_name("package.blood")
    package = re.sub(r"//[^\n]*", "", manifest.read_text(encoding="utf-8"))
    if re.findall(r'\bname\s*:\s*"([^"]+)"', package) != [namespace]:
        raise ValueError(f"{manifest}: expected package {namespace}")
    arrays = re.findall(r"\bffi\s*:\s*Ffi\s*\{\s*symbols\s*:\s*\[([^\]]*)\]", package)
    if len(arrays) != 1:
        raise ValueError(f"{manifest}: expected one FFI symbols list")
    declared = json.loads("[" + arrays[0].rstrip().removesuffix(",") + "]")
    if not all(isinstance(s, str) for s in declared) or sorted(exports) != sorted(declared):
        raise ValueError(f"{manifest}: symbols disagree with exports in {path}")
    missing = set(required) - set(exports)
    if missing:
        raise ValueError(f"{path}: missing required exports {sorted(missing)}")
    return body, exports


def build(args):
    roots = [root.resolve(strict=True) for root in (args.streamapp, args.winstream, args.twitch_dvr)]
    streamapp, winstream, twitch = roots
    output = args.output.parent.resolve(strict=True) / args.output.name
    if any(output.is_relative_to(root) for root in roots):
        raise ValueError("choose an output outside the three source trees")
    if output.is_symlink() or (output.exists() and not output.is_file()):
        raise ValueError(f"{output}: expected a regular output file")

    bodies = ["namespace media"]
    symbols = []
    for body, exports in (
        module(streamapp / "bench/tones/streamapp_tones.blood", "streamapp_tones",
               ["streamapp_masked_v1", "streamapp_windows_v1", "streamapp_power_v1", "streamapp_energy_v1"]),
        module(winstream / "bench/avsync/avsync.blood", "avsync",
               ["avsync_envelope_v1", "avsync_clear_v1", "avsync_project_csv_v1"]),
        module(twitch / "native/timing/main.blood", "timing", ["twdvr_scan_ts_v1", "twdvr_pts_v1"]),
    ):
        duplicates = set(symbols).intersection(exports)
        if duplicates:
            raise ValueError(f"duplicate exports across packages: {sorted(duplicates)}")
        bodies.append(body)
        symbols.extend(exports)

    env = dict(os.environ, BLOOD_TOOLCHAIN="local", BLOOD_CPU="generic")
    with tempfile.TemporaryDirectory(dir=output.parent) as scratch:
        work = Path(scratch)
        version = subprocess.check_output(["blood", "--version"], cwd=work, env=env, text=True)
        if version.split()[:2] != ["blood", "0.0.23"]:
            raise ValueError(f"expected Blood 0.0.23, got {version.strip()}")
        (work / "media.blood").write_text("\n".join(bodies), encoding="utf-8")
        (work / "package.blood").write_text(
            'Package { name: "media", version: "0.1.0", ffi: Ffi { symbols: '
            + json.dumps(symbols) + ' } }\n', encoding="utf-8")
        candidate = work / "media.so"
        subprocess.run(["blood", "--db", work / "db", "build", "media", "--release",
                        "--opt", "z", "--emit", "cdylib", "-o", candidate],
                       cwd=work, env=env, check=True)
        library = ctypes.CDLL(str(candidate))
        for name in [*symbols, "blood_thread_enter", "blood_thread_leave"]:
            library[name]
        size = candidate.stat().st_size
        candidate.replace(output)
    print(f"{output} ({size} bytes): {', '.join(symbols)}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("--streamapp", "--winstream", "--twitch-dvr", "--output"):
        parser.add_argument(option, type=Path, required=True)
    args = parser.parse_args()
    if sys.platform != "linux":
        parser.error("this builder requires Linux")
    try:
        build(args)
    except (ValueError, OSError, AttributeError, subprocess.CalledProcessError) as error:
        sys.exit(f"media build failed: {error}")
