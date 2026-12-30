#!/usr/bin/env python3
# Prints a problem report from Cicero (a crash's .ips file or a freeze's .json file) with the names of Cicero's functions.
#   scripts/symbolicate.py <report> [<dSYM folder>...]
# With --places, reads the Cicero.problemPlace values of crash and freeze signals, one a line, from standard input,
# and prints each different one with how often it came and the names of its functions.
#   scripts/symbolicate.py --places [<dSYM folder>...] < places.txt
# It looks for the build's debug symbols in the folders given, else in $DSYM_ARCHIVE (as release.sh keeps them,
# default ~/Library/Application Support/Cicero Releases/dSYMs) and in build/dSYMs.
import json
import os
import re
import subprocess
import sys

LOAD = 0x1000


def output(command):
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        print(f"{command[0]} failed: {result.stderr.strip()}", file=sys.stderr)
    return result.stdout


def dwarf_files(folders):
    found = {}
    for folder in folders:
        for root, dirs, _ in os.walk(folder):
            for name in dirs:
                if not name.endswith(".dSYM"):
                    continue
                out = output(["dwarfdump", "--uuid", os.path.join(root, name)])
                for uuid, path in re.findall(r"UUID: ([0-9A-F-]+) \(arm64\) (.+)", out):
                    found[uuid.replace("-", "").lower()] = path.strip()
    return found


def names(dwarf, offsets):
    if not offsets:
        return {}
    out = output(["atos", "-o", dwarf, "-arch", "arm64", "-l", hex(LOAD)] + [hex(LOAD + o) for o in offsets]).splitlines()
    return dict(zip(offsets, out))


def lookup(frames, dwarfs):
    wanted = {}
    for uuid, offset in frames:
        if uuid in dwarfs:
            wanted.setdefault(uuid, set()).add(offset)
    return {(uuid, offset): name for uuid, offsets in wanted.items() for offset, name in names(dwarfs[uuid], sorted(offsets)).items()}


def crash(text, dwarfs):
    header_line, body_text = text.split("\n", 1)
    header, body = json.loads(header_line), json.loads(body_text)
    print(f"{header.get('app_name')} {header.get('app_version')} ({header.get('build_version')}), {header.get('os_version')}")
    print(f"Exception: {body.get('exception')}")
    print(f"Termination: {body.get('termination', {}).get('indicator')}")
    images = body.get("usedImages", [])
    image_of = lambda f: images[f["imageIndex"]] if 0 <= f.get("imageIndex", -1) < len(images) else None
    key = lambda f: (image_of(f).get("uuid", "").replace("-", "").lower(), f.get("imageOffset", 0))
    frames = [key(f) for t in body.get("threads", []) for f in t.get("frames", []) if image_of(f)]
    found = lookup(frames, dwarfs)
    threads = sorted(enumerate(body.get("threads", [])), key=lambda t: not t[1].get("triggered"))
    for number, thread in threads:
        title = " ".join(x for x in [thread.get("name"), thread.get("queue")] if x)
        print(f"\nThread {number}{' (crashed)' if thread.get('triggered') else ''}{': ' + title if title else ''}")
        for depth, frame in enumerate(thread.get("frames", [])):
            image = image_of(frame) or {}
            name = found.get(key(frame)) if image else None
            if name is None:
                name = frame.get("symbol", hex(frame.get("imageOffset", 0)))
            print(f"{depth:3} {image.get('name', '?'):30} {name}")


def freeze(report, dwarfs):
    meta = report.get("diagnosticMetaData", {})
    print(f"Cicero build {meta.get('appBuildVersion')}, {meta.get('osVersion')}, hang {meta.get('hangDuration')}")
    stacks = report.get("callStackTree", {}).get("callStacks", [])

    def walk(frames):
        for frame in frames:
            yield frame
            yield from walk(frame.get("subFrames", []))

    all_frames = [f for s in stacks for f in walk(s.get("callStackRootFrames", []))]
    found = lookup([(f.get("binaryUUID", "").replace("-", "").lower(), f.get("offsetIntoBinaryTextSegment", 0)) for f in all_frames], dwarfs)

    def show(frames, depth):
        for frame in frames:
            uuid = frame.get("binaryUUID", "").replace("-", "").lower()
            name = found.get((uuid, frame.get("offsetIntoBinaryTextSegment", 0)), hex(frame.get("offsetIntoBinaryTextSegment", 0)))
            print(f"{'  ' * depth}{frame.get('binaryName', '?')}  {name}  ({frame.get('sampleCount', 0)} samples)")
            show(frame.get("subFrames", []), depth + 1)

    for number, stack in enumerate(stacks):
        print(f"\nThread {number}{' (the one that froze)' if stack.get('threadAttributed') else ''}")
        show(stack.get("callStackRootFrames", []), 1)


def places(lines, dwarfs):
    counts = {}
    for line in lines:
        if line.strip():
            counts[line.strip()] = counts.get(line.strip(), 0) + 1
    parsed = {}
    for place in counts:
        parts = [part.partition(":") for part in place.split(";")]
        parsed[place] = [(uuid.lower(), int(o, 16)) for uuid, _, offsets in parts for o in offsets.split(",") if o]
    found = lookup([f for frames in parsed.values() for f in frames], dwarfs)
    for place, count in sorted(counts.items(), key=lambda c: -c[1]):
        missing = sorted({uuid for uuid, _ in parsed[place]} - set(dwarfs))
        print(f"\n{count} times{', no symbols for ' + ', '.join(missing) if missing else ''}")
        for depth, frame in enumerate(parsed[place]):
            print(f"{depth:3} {found.get(frame, hex(frame[1]))}")


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: scripts/symbolicate.py <report> [<dSYM folder>...]\n       scripts/symbolicate.py --places [<dSYM folder>...] < places.txt")
    folders = sys.argv[2:] or [
        os.environ.get("DSYM_ARCHIVE", os.path.expanduser("~/Library/Application Support/Cicero Releases/dSYMs")),
        os.path.join(os.path.dirname(__file__), "..", "build", "dSYMs"),
    ]
    dwarfs = dwarf_files([f for f in folders if os.path.isdir(f)])
    if sys.argv[1] == "--places":
        places(sys.stdin, dwarfs)
        return
    with open(sys.argv[1], encoding="utf-8") as file:
        text = file.read()
    if text.lstrip().startswith("{") and "\n" in text.strip() and text.split("\n", 1)[0].strip().endswith("}"):
        crash(text, dwarfs)
    else:
        freeze(json.loads(text), dwarfs)


main()
