#!/usr/bin/env python3
"""Build an optional Linux Blood library from trusted media and analyzer sources."""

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
    if len(arrays) != 1 or len(re.findall(r"\b(?:ffi|symbols)\s*:", package)) != 2:
        raise ValueError(f"{manifest}: expected one FFI symbols list")
    declared = json.loads("[" + arrays[0].rstrip().removesuffix(",") + "]")
    if not all(isinstance(s, str) for s in declared) or sorted(exports) != sorted(declared):
        raise ValueError(f"{manifest}: symbols disagree with exports in {path}")
    missing = set(required) - set(exports)
    if missing:
        raise ValueError(f"{path}: missing required exports {sorted(missing)}")
    return body, exports


PHOTO_ABI = {
    "photo_caliper_sample_v1": "const float *, size_t, uint64_t, const double *, size_t, double *, size_t",
}
SYNTH_ABI = {
    "synth_abi": "void",
    "lowpass": "const float *, size_t, const double *, size_t, float *, size_t",
    "add_echo": "const float *, size_t, float *, size_t, uint64_t, float, float",
}


def check_header(header, expected):
    # Both supported Blood versions emit one prototype per line. Ignore parameter names.
    prototypes = dict(re.findall(r"^extern uint64_t (\w+)\((.*)\);$", header, re.M))
    for name, parameters in expected.items():
        actual = re.sub(r"(?<=[ *])\w+(?=,|$)", "", prototypes.get(name, ""))
        if ", ".join(arg.strip() for arg in actual.split(",")) != parameters:
            raise ValueError(f"{name}: unexpected C signature")


def check_synth(library):
    enter = library.blood_thread_enter
    leave = library.blood_thread_leave
    abi = library.synth_abi
    enter.argtypes = leave.argtypes = abi.argtypes = []
    enter.restype = ctypes.c_int32
    leave.restype = None
    abi.restype = ctypes.c_uint64
    if enter() != 0:
        raise ValueError("Blood thread entry failed")
    try:
        version = abi()
        if version != 1:
            raise ValueError(f"expected Synth Analyzer ABI 1, got {version}")
    finally:
        leave()


def build(args):
    packages = [
        (args.streamapp, "bench/tones/streamapp_tones.blood", "streamapp_tones",
         ["streamapp_masked_v1", "streamapp_windows_v1", "streamapp_power_v1", "streamapp_energy_v1"]),
        (args.winstream, "bench/avsync/avsync.blood", "avsync",
         ["avsync_envelope_v1", "avsync_clear_v1", "avsync_project_csv_v1"]),
        (args.twitch_dvr, "native/timing/main.blood", "timing", ["twdvr_scan_ts_v1", "twdvr_pts_v1"]),
    ]
    expected = {}
    if args.photo_caliper:
        packages.append((args.photo_caliper, "native/sample.blood", "sample", PHOTO_ABI))
        expected.update(PHOTO_ABI)
    if args.synth_analyzer:
        packages.append((args.synth_analyzer, "native/synth.blood", "synth", SYNTH_ABI))
        expected.update(SYNTH_ABI)

    roots = [root.resolve(strict=True) for root, *_ in packages]
    output = args.output.parent.resolve(strict=True) / args.output.name
    if any(output.is_relative_to(root) for root in roots):
        raise ValueError("choose an output outside all source trees")
    if output.is_symlink() or (output.exists() and not output.is_file()):
        raise ValueError(f"{output}: expected a regular output file")

    bodies = ["namespace media"]
    symbols = []
    for root, path, namespace, required in packages:
        body, exports = module(root / path, namespace, required)
        duplicates = set(symbols).intersection(exports)
        duplicates.update(name for name in exports if name.startswith("blood_"))
        if duplicates:
            raise ValueError(f"duplicate exports across packages or Blood runtime: {sorted(duplicates)}")
        bodies.append(body)
        symbols.extend(exports)

    env = dict(os.environ, BLOOD_TOOLCHAIN="local", BLOOD_CPU="generic")
    with tempfile.TemporaryDirectory(dir=output.parent) as scratch:
        work = Path(scratch)
        version = subprocess.check_output(["blood", "--version"], cwd=work, env=env, text=True)
        if version.split()[:2] not in (["blood", "0.0.23"], ["blood", "0.0.24"]):
            raise ValueError(f"expected Blood 0.0.23 or 0.0.24, got {version.strip()}")
        (work / "media.blood").write_text("\n".join(bodies), encoding="utf-8")
        (work / "package.blood").write_text(
            'Package { name: "media", version: "0.1.0", ffi: Ffi { symbols: '
            + json.dumps(symbols) + ' } }\n', encoding="utf-8")
        candidate = work / "media.so"
        header = work / "media.h"
        subprocess.run(["blood", "--db", work / "db", "build", "media", "--release",
                        "--opt", "z", "--emit", "cdylib", "--emit-header", header, "-o", candidate],
                       cwd=work, env=env, check=True)
        if expected:
            check_header(header.read_text(encoding="utf-8"), expected)
        library = ctypes.CDLL(str(candidate))
        for name in [*symbols, "blood_thread_enter", "blood_thread_leave"]:
            library[name]
        if args.synth_analyzer:
            check_synth(library)
        size = candidate.stat().st_size
        candidate.replace(output)
    print(f"{output} ({size} bytes): {', '.join(symbols)}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("--streamapp", "--winstream", "--twitch-dvr", "--output"):
        parser.add_argument(option, type=Path, required=True)
    parser.add_argument("--photo-caliper", type=Path, help="include Photo Caliper from this source root")
    parser.add_argument("--synth-analyzer", type=Path, help="include Synth Analyzer from this source root")
    args = parser.parse_args()
    if sys.platform != "linux":
        parser.error("this builder requires Linux")
    try:
        build(args)
    except (ValueError, OSError, AttributeError, subprocess.CalledProcessError) as error:
        sys.exit(f"media build failed: {error}")
