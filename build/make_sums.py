#!/usr/bin/env python3
"""Writes SHA256SUMS.txt for a release folder: every file under scripts\\ plus the plugin, helper, installer source and notices (install.py verifies the files it copies)."""
import hashlib, os, sys
root = sys.argv[1]
check = "--check" in sys.argv[2:]      # --check: verify SHA256SUMS.txt against the files instead of writing it (exit 1 on any difference)
rows = []
for d, _, fs in os.walk(os.path.join(root, "scripts")):
    for f in fs:
        p = os.path.join(d, f); rows.append(os.path.relpath(p, root).replace(os.sep, "/"))
asi = os.path.join(root, "plugins", "weight-tap.asi")
if os.path.isfile(asi): rows.append("plugins/weight-tap.asi")
if os.path.isfile(os.path.join(root, "plugins", "fr-keep-launcher.asi")): rows.append("plugins/fr-keep-launcher.asi")      # optional startup plugin (built on Windows)
for hx in ("tools/keep_release_helper.exe", "tools/FishingReimagined_KeepHelper.exe"):
    if os.path.isfile(os.path.join(root, hx)): rows.append(hx)
for extra in ("tools/keep_release_helper.py", "install.py", "FishingReimagined_Setup.py", "fr_update.py", "VERSION.txt", "FishingReimagined_Setup.exe", "FishingReimagined_Installer.exe", "THIRD_PARTY_NOTICES.txt", "licenses/VISE_LICENSE_MIT.txt"):
    if os.path.isfile(os.path.join(root, extra)): rows.append(extra)
lines = ["# sha256  path (checked by install.py before anything is copied)"]
for r in sorted(rows):
    lines.append("%s  %s" % (hashlib.sha256(open(os.path.join(root, r), "rb").read()).hexdigest(), r))
text = "\n".join(lines) + "\n"
target = os.path.join(root, "SHA256SUMS.txt")
if check:
    have = open(target, encoding="utf-8", newline="").read().replace("\r\n", "\n") if os.path.isfile(target) else ""
    if have != text:
        print("SHA256SUMS.txt does not match the files in", root, "- run: py -3 build\\make_sums.py", root); sys.exit(1)
    print("SHA256SUMS.txt matches", len(rows), "files"); sys.exit(0)
with open(target, "w", encoding="utf-8", newline="\n") as o: o.write(text)
print(len(rows), "files")
