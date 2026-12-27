"""Build the Finder installer from an existing, signed Yggdrasil.app."""
import hashlib
import plistlib
import subprocess
import tempfile
from pathlib import Path

import dmgbuild


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "MohistControl" / "Yggdrasil.app"


def package() -> None:
    subprocess.run(["codesign", "--verify", "--deep", "--strict", APP], check=True)
    contents = APP / "Contents"
    version = plistlib.loads((contents / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    output = ROOT / "dist" / f"Yggdrasil-{version}.dmg"
    output.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        scratch = Path(work)
        art = ROOT / "tools" / "MakeInstallerBackground.swift"
        subprocess.run(["swiftc", "-module-cache-path", scratch / "modules", art,
                        "-o", scratch / "paint"], check=True)
        subprocess.run([scratch / "paint", scratch, contents / "Resources/Silver-0.png"], check=True)
        draft = scratch / output.name
        dmgbuild.build_dmg(str(draft), "Yggdrasil", settings={
            "format": "UDZO",
            "files": [str(APP)],
            "symlinks": {"Applications": "/Applications"},
            "background": str(scratch / "dmg-background.png"),
            "icon_locations": {APP.name: (170, 292), "Applications": (550, 292)},
            "window_rect": ((150, 140), (720, 432)),
            "icon_size": 94,
            "text_size": 13,
        })
        subprocess.run(["hdiutil", "verify", "-quiet", draft], check=True)
        draft.replace(output)
    print(hashlib.sha256(output.read_bytes()).hexdigest(), output.name)


if __name__ == "__main__":
    package()
