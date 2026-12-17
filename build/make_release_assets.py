#!/usr/bin/env python3
"""Fishing Reimagined - makes the files to publish on GitHub Releases for the version in payload/VERSION.txt. It UPLOADS NOTHING.

  python build/make_release_assets.py --kit <kit folder> [--setup <FishingReimagined_Setup.exe>] [--out <folder>]

Writes into --out (default <kit>/dist):
  Fishing_Reimagined_v<ver>_update.zip          the payload folder's content (what the launcher downloads and verifies)
  Fishing_Reimagined_v<ver>_update.zip.sha256   "<sha256>  <file name>" (the launcher compares the download with this)
  Fishing_Reimagined_v<ver>.zip                 FishingReimagined_Setup.exe + README.txt + HOW_TO_PLAY.txt   (only when --setup is given)
  RELEASE_NOTES_v<ver>.md                       the release text, taken from docs/CHANGELOG.txt
The update zip is round-trip tested with the same code the launcher uses (fr_update.unpack) and every file is compared with payload/SHA256SUMS.txt.
"""
import argparse, hashlib, os, re, shutil, sys, tempfile, zipfile

def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""): h.update(b)
    return h.hexdigest()

def sums_of(payload):
    out = {}
    for line in open(os.path.join(payload, "SHA256SUMS.txt"), encoding="utf-8"):
        line = line.strip()
        if line and not line.startswith("#"):
            h, n = line.split(None, 1); out[n.strip().lstrip("*").replace("\\", "/")] = h.lower()
    return out

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--kit", required=True); ap.add_argument("--setup"); ap.add_argument("--out")
    a = ap.parse_args(argv)
    kit = os.path.abspath(a.kit); payload = os.path.join(kit, "payload"); out = os.path.abspath(a.out or os.path.join(kit, "dist"))
    sys.path.insert(0, os.path.join(kit, "setup"))
    import fr_update as U
    ver = open(os.path.join(payload, "VERSION.txt"), encoding="utf-8").read().strip()
    if U.parse_version(ver) is None: sys.exit("payload/VERSION.txt does not hold a version: %r" % ver)
    # 1. the payload is exactly what SHA256SUMS.txt says
    sums = sums_of(payload)
    files = []
    for d, _, fs in os.walk(payload):
        for f in fs: files.append(os.path.relpath(os.path.join(d, f), payload).replace(os.sep, "/"))
    files.sort()
    for rel in files:
        if rel == "SHA256SUMS.txt": continue
        if rel not in sums: sys.exit("not listed in payload/SHA256SUMS.txt: %s  (run: py -3 build\\make_sums.py payload)" % rel)
        if sha(os.path.join(payload, rel)) != sums[rel]: sys.exit("checksum differs from payload/SHA256SUMS.txt: %s  (run: py -3 build\\make_sums.py payload)" % rel)
    for rel in sums:
        if not os.path.isfile(os.path.join(payload, rel)): sys.exit("listed in SHA256SUMS.txt but missing: %s" % rel)
    os.makedirs(out, exist_ok=True)
    # 2. the update zip (stable order and timestamps: the same payload always gives the same zip)
    name = "Fishing_Reimagined_v%s_update.zip" % ver
    zp = os.path.join(out, name)
    with zipfile.ZipFile(zp, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for rel in files:
            zi = zipfile.ZipInfo(rel, date_time=(2026, 1, 1, 0, 0, 0)); zi.compress_type = zipfile.ZIP_DEFLATED; zi.external_attr = 0o644 << 16
            z.writestr(zi, open(os.path.join(payload, rel), "rb").read())
    h = sha(zp)
    open(zp + ".sha256", "w", encoding="utf-8", newline="\n").write("%s  %s\n" % (h, name))
    # 3. round trip with the launcher's own code
    t = tempfile.mkdtemp(prefix="fr_assets_")
    try:
        pkg = U.unpack(zp, os.path.join(t, "pkg"))
        for rel, want in sums.items():
            if sha(os.path.join(pkg, rel)) != want: sys.exit("round trip: %s differs after unpacking" % rel)
        if open(os.path.join(pkg, "VERSION.txt"), encoding="utf-8").read().strip() != ver: sys.exit("round trip: VERSION.txt differs")
    finally:
        shutil.rmtree(t, ignore_errors=True)
    made = [(name, h), (name + ".sha256", sha(zp + ".sha256"))]
    # 4. the public download
    if a.setup:
        exe = os.path.abspath(a.setup)
        if not os.path.isfile(exe): sys.exit("--setup file not found: " + exe)
        pub = os.path.join(out, "Fishing_Reimagined_v%s.zip" % ver)
        with zipfile.ZipFile(pub, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
            for src, arc in ((os.path.join(kit, "public_package", "README.txt"), "README.txt"), (os.path.join(kit, "public_package", "HOW_TO_PLAY.txt"), "HOW_TO_PLAY.txt"), (exe, "FishingReimagined_Setup.exe")):
                if not os.path.isfile(src): sys.exit("missing for the public download: " + src)
                zi = zipfile.ZipInfo(arc, date_time=(2026, 1, 1, 0, 0, 0)); zi.compress_type = zipfile.ZIP_DEFLATED; zi.external_attr = 0o644 << 16
                z.writestr(zi, open(src, "rb").read())
        with zipfile.ZipFile(pub) as z: names = sorted(z.namelist())
        if names != ["FishingReimagined_Setup.exe", "HOW_TO_PLAY.txt", "README.txt"]: sys.exit("the public download must hold exactly Setup.exe, README.txt and HOW_TO_PLAY.txt, found: %s" % names)
        made.append((os.path.basename(pub), sha(pub)))
    # 5. release notes from the changelog
    notes = "Fishing Reimagined %s - Reel In. Cash Out.\n" % ver
    cl = os.path.join(kit, "docs", "CHANGELOG.txt")
    if os.path.isfile(cl):
        txt = open(cl, encoding="utf-8").read()
        m = re.search(r"^v%s\b[^\n]*\n(.*?)(?=^v\d|\Z)" % re.escape(ver), txt, flags=re.S | re.M)
        if m: notes = "## What's new in %s\n\n%s\n" % (ver, "\n".join(("- " + l.strip()[2:].strip()) if l.strip().startswith("* ") else l.rstrip() for l in m.group(1).strip().splitlines()))
    notes += "\n## Download\n- **Players:** Fishing_Reimagined_v%s.zip (Setup + README + HOW_TO_PLAY). No Python, CMD or PowerShell needed.\n- The launcher's Updates button uses Fishing_Reimagined_v%s_update.zip and its .sha256 (do not rename them).\n" % (ver, ver)
    if a.setup: notes += "\nSHA-256 of FishingReimagined_Setup.exe: `%s`\n" % sha(exe)
    npath = os.path.join(out, "RELEASE_NOTES_v%s.md" % ver); open(npath, "w", encoding="utf-8", newline="\n").write(notes)
    made.append((os.path.basename(npath), sha(npath)))
    # 6. checksums of everything in the output folder, written after every file (including the exe-carrying zip) exists
    sp = os.path.join(out, "SHA256SUMS_dist.txt")
    open(sp, "w", encoding="utf-8", newline="\n").write("".join("%s  %s\n" % (sha(os.path.join(out, n)), n) for n, _ in sorted(made)))
    made.append((os.path.basename(sp), sha(sp)))
    for n, hh in made: print("%s  %s" % (hh, n))
    print("Made %d file(s) in %s. NOTHING WAS UPLOADED OR PUBLISHED." % (len(made), out))
    return 0

if __name__ == "__main__":
    sys.exit(main())
