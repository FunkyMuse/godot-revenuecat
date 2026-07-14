#!/usr/bin/env python3
"""Strip every non-iOS slice out of an .xcframework.

RevenueCat ships one xcframework covering every Apple platform — watchOS, tvOS, visionOS,
macOS and Mac Catalyst as well as iOS. For a Godot iOS plugin that is ~600 MB of binaries we
will never link, and it has to be vendored or fetched by every build.

We keep exactly two slices: the iOS device slice, and the iOS simulator slice (so the plugin
still runs in the Simulator). Everything else — including `maccatalyst`, which is confusingly
also an `ios-*` identifier — is removed from Info.plist AND deleted from disk, so the
xcframework stays internally consistent.

Usage: slim_xcframework.py <dir-containing-xcframeworks>
"""
import plistlib
import shutil
import sys
from pathlib import Path


def keep(lib: dict) -> bool:
    # Mac Catalyst is built for the "ios" platform but is a distinct variant — drop it.
    if lib.get("SupportedPlatform") != "ios":
        return False
    return lib.get("SupportedPlatformVariant") in (None, "simulator")


def slim(xcf: Path) -> None:
    plist_path = xcf / "Info.plist"
    if not plist_path.exists():
        return

    with plist_path.open("rb") as f:
        info = plistlib.load(f)

    libs = info.get("AvailableLibraries", [])
    kept = [l for l in libs if keep(l)]
    dropped = [l for l in libs if not keep(l)]
    if not kept:
        sys.exit(f"!! {xcf.name}: refusing to slim — no iOS slice found")

    freed = 0
    for lib in dropped:
        d = xcf / lib["LibraryIdentifier"]
        if d.exists():
            freed += sum(f.stat().st_size for f in d.rglob("*") if f.is_file())
            shutil.rmtree(d)

    info["AvailableLibraries"] = kept
    with plist_path.open("wb") as f:
        plistlib.dump(info, f)

    print(f"  {xcf.name}: kept {[l['LibraryIdentifier'] for l in kept]}, "
          f"dropped {len(dropped)} slice(s), freed {freed / 1e6:.0f} MB")


def main() -> None:
    root = Path(sys.argv[1])
    found = sorted(root.glob("*.xcframework"))
    if not found:
        sys.exit(f"!! no .xcframework under {root}")
    for xcf in found:
        slim(xcf)


if __name__ == "__main__":
    main()
