"""Checks that the .toc targets the newest WoW Forever versions (## Interface).

The interface number follows the client version: 1.60.1 -> 16001 (major * 10000 + minor * 100 + patch).
Two kinds of "newest":
  * live: what the game runs right now. From the installed client (Wow.exe next to the Interface folder, only when
    the addon lives inside a game install), else from wago.tools (public build list, product "wowf").
  * CurseForge: game versions CurseForge already offers (e.g. 1.60.2 before it goes live). Only with the
    environment variable CF_API_KEY (the release workflow has it; the list needs a token).
The .toc must contain an interface >= live and the newest CurseForge one. Several numbers are fine
("## Interface: 16001, 16002"): the packager then marks the file for every one of these versions on CurseForge,
and the game does not list the addon as outdated after the patch either.

Usage:
  python -I tools/check_interface.py [--fix] [--source auto|exe|wago] [--exe PATH]
--fix adds what is missing and drops numbers older than the live version.
Exit code 0: the .toc is up to date (or was fixed with --fix); 1: outdated; 2: newest version unknown.
"""

import argparse
import glob
import json
import os
import re
import sys
import urllib.request

PRODUCT = "wowf"
WAGO_URL = "https://wago.tools/api/builds/" + PRODUCT + "/latest"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def interface_of(version):
    """'1.60.1.71427' -> 16001"""
    parts = [int(p) for p in version.split(".")[:3]]
    while len(parts) < 3:
        parts.append(0)
    return parts[0] * 10000 + parts[1] * 100 + parts[2]


def exe_version(path):
    """FileVersion from the version resource of a Windows executable (no extra modules needed)."""
    with open(path, "rb") as handle:
        data = handle.read()
    key = "FileVersion".encode("utf-16-le") + b"\x00\x00"
    index = data.rfind(key)
    if index < 0:
        return None
    start = index + len(key)
    while start < len(data) and data[start] == 0:  # padding to the value
        start += 1
    end = data.find(b"\x00\x00", start)
    if end < 0:
        return None
    if (end - start) % 2:  # stay on UTF-16 character boundaries
        end += 1
    text = data[start:end].decode("utf-16-le", errors="ignore")
    match = re.search(r"\d+\.\d+\.\d+(\.\d+)?", text)
    return match.group(0) if match else None


def default_exe():
    # <game>/_forever_/Interface/AddOns/<Addon>/tools -> <game>/_forever_/Wow.exe
    return os.path.normpath(os.path.join(ROOT, "..", "..", "..", "Wow.exe"))


def wago_version():
    request = urllib.request.Request(WAGO_URL, headers={"User-Agent": "addon-release-check"})
    with urllib.request.urlopen(request, timeout=20) as response:
        return json.load(response).get("version")


CURSEFORGE_URL = "https://wow.curseforge.com/api/game/wow/versions"
CURSEFORGE_FOREVER = 88568  # gameVersionTypeID of WoW Forever (as in the BigWigs packager)


def version_key(name):
    return tuple(int(p) for p in re.findall(r"\d+", name)[:3])


def curseforge_version(token):
    """Newest WoW Forever game version on CurseForge (e.g. '1.60.2'), None without a token."""
    if not token:
        return None
    request = urllib.request.Request(CURSEFORGE_URL, headers={"x-api-token": token, "User-Agent": "addon-release-check"})
    with urllib.request.urlopen(request, timeout=20) as response:
        versions = json.load(response)
    names = [v.get("name", "") for v in versions if v.get("gameVersionTypeID") == CURSEFORGE_FOREVER]
    names = [n for n in names if re.fullmatch(r"\d+\.\d+\.\d+", n)]
    return max(names, key=version_key) if names else None


def newest_version(source, exe):
    if source in ("auto", "exe"):
        path = exe or default_exe()
        if os.path.isfile(path):
            version = exe_version(path)
            if version:
                return version, "installed client (" + path + ")"
        if source == "exe":
            return None, None
    try:
        return wago_version(), "wago.tools"
    except Exception as error:  # network problems: say so instead of crashing
        print("wago.tools not reachable: " + str(error), file=sys.stderr)
        return None, None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--fix", action="store_true", help="add missing interface numbers to the .toc")
    parser.add_argument("--source", choices=("auto", "exe", "wago"), default="auto")
    parser.add_argument("--exe", help="path to Wow.exe of the Forever client")
    args = parser.parse_args()

    tocs = glob.glob(os.path.join(ROOT, "*.toc"))
    if not tocs:
        print("no .toc found in " + ROOT, file=sys.stderr)
        return 2
    version, origin = newest_version(args.source, args.exe)
    if not version:
        print("newest WoW Forever version unknown", file=sys.stderr)
        return 2
    live = interface_of(version)
    required = {live}
    notes = [f"live {version} = {live} ({origin})"]
    try:
        upcoming = curseforge_version(os.environ.get("CF_API_KEY"))
    except Exception as error:  # the upload itself would fail later anyway; do not hide the live check
        print("CurseForge game versions not reachable: " + str(error), file=sys.stderr)
        upcoming = None
    if upcoming and interface_of(upcoming) > live:
        required.add(interface_of(upcoming))
        notes.append(f"CurseForge {upcoming} = {interface_of(upcoming)}")
    elif not os.environ.get("CF_API_KEY"):
        notes.append("CurseForge not checked (no CF_API_KEY)")
    info = ", ".join(notes)
    outdated = False
    for toc in tocs:
        with open(toc, encoding="utf-8-sig", newline="") as handle:
            text = handle.read()
        match = re.search(r"^## Interface:[ \t]*([0-9, ]+?)[ \t\r]*$", text, re.M)
        current = [int(n) for n in re.findall(r"\d+", match.group(1))] if match else []
        name = os.path.basename(toc)
        upcoming_ok = all(n in current for n in required if n > live)
        if current and max(current) >= live and upcoming_ok:
            print(f"{name}: Interface {match.group(1).strip()} is up to date ({info})")
            continue
        if args.fix:
            numbers = sorted({n for n in current if n >= live} | required)
            value = ", ".join(str(n) for n in numbers)
            # only the numbers change, the line ending stays as it is
            text = (text[:match.start(1)] + value + text[match.end(1):]) if match else f"## Interface: {value}\n" + text
            with open(toc, "w", encoding="utf-8", newline="") as handle:
                handle.write(text)
            print(f"{name}: Interface set to {value} ({info})")
            if os.environ.get("GITHUB_ACTIONS"):  # visible in the run summary: the package differs from the tag here
                print(f"::notice title=Interface updated::{name}: ## Interface: {value} ({info})")
        else:
            shown = match.group(1).strip() if match else "missing"
            print(f"{name}: Interface {shown} is outdated ({info}); run: python -I tools/check_interface.py --fix",
                  file=sys.stderr)
            outdated = True
    return 1 if outdated else 0


if __name__ == "__main__":
    sys.exit(main())
