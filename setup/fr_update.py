#!/usr/bin/env python3
"""Fishing Reimagined - update checker and verified downloader (LikesMod).   Reel In. Cash Out.

Uses GitHub Releases of the official repository (default Likesmod/Fishing-Reimagined). Players need no GitHub account or token:
only the public, unauthenticated API and public release downloads are used. Nothing here installs anything: it checks, downloads
(to a temporary folder), verifies (SHA-256 against the checksum published with the release) and unpacks safely. The caller (the
launcher) asks the player first and then lets install.py do the install with its own checksum verification, backups and manifest.

Release convention (what the maintainer publishes on GitHub):
    tag                     v1.0.1                                   (the version; a leading "v" is allowed)
    release notes           the changelog text shown to the player
    asset (required)        Fishing_Reimagined_v1.0.1_update.zip      the verified package (payload folder content, with SHA256SUMS.txt and VERSION.txt)
    asset (one of these)    Fishing_Reimagined_v1.0.1_update.zip.sha256   "<hash>  <name>"   or GitHub's own sha256 digest of the asset
    asset (optional)        Fishing_Reimagined_v1.0.1.zip              the full download (README + Setup.exe), opened in the browser

The repository is configurable: environment FR_UPDATE_REPO, or fr_update.json ({"repo": "owner/name"}) next to the program or in
the FishingReimagined_install folder, or the default below. Only github.com / api.github.com / githubusercontent.com hosts are
accepted (plus the test server when FR_UPDATE_API is set to a localhost address, tests only).
"""
import hashlib, json, os, re, shutil, socket, ssl, sys, tempfile, urllib.error, urllib.parse, urllib.request, zipfile

DEFAULT_REPO = "Likesmod/Fishing-Reimagined"
API_BASE = "https://api.github.com"
USER_AGENT = "FishingReimagined-Updater/1.0 (+https://github.com/Likesmod/Fishing-Reimagined)"
ASSET_RE = re.compile(r"^Fishing_Reimagined_v?(\d+(?:\.\d+){1,3}(?:[-.][0-9A-Za-z.]+)?)_update\.zip$")
ALLOWED_HOST_SUFFIXES = ("github.com", "githubusercontent.com")
MAX_DOWNLOAD = 400 * 1024 * 1024        # bytes: a release asset larger than this is refused
MAX_UNPACKED = 900 * 1024 * 1024        # unpacked bytes (zip-bomb guard)
MAX_FILES = 2000
NOTES_LIMIT = 20000

class UpdateError(Exception): pass

# ---------------------------------------------------------------- configuration
def parse_repo(s):
    """'owner/name' or a github.com URL -> 'owner/name', or None."""
    s = (s or "").strip()
    m = re.match(r"^(?:https?://(?:www\.)?github\.com/)?([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$", s)
    return "%s/%s" % (m.group(1), m.group(2)) if m else None

def configured_repo(dirs=(), environ=None):
    """(repo, where): environment first, then fr_update.json in dirs, then the default."""
    env = os.environ if environ is None else environ
    r = parse_repo(env.get("FR_UPDATE_REPO", ""))
    if r: return r, "environment FR_UPDATE_REPO"
    for d in dirs:
        p = os.path.join(d, "fr_update.json")
        try:
            r = parse_repo(json.load(open(p, encoding="utf-8")).get("repo", ""))
            if r: return r, p
        except (OSError, ValueError, AttributeError):
            pass
    return DEFAULT_REPO, "default"

def api_base(environ=None):
    env = os.environ if environ is None else environ
    b = (env.get("FR_UPDATE_API") or "").strip().rstrip("/")
    if b:
        u = urllib.parse.urlparse(b)
        if u.hostname in ("127.0.0.1", "localhost", "::1") and u.scheme in ("http", "https"): return b          # tests only: never a remote plain-http server
    return API_BASE

def _host_ok(url, base):
    u = urllib.parse.urlparse(url); h = (u.hostname or "").lower()
    if base != API_BASE and h == urllib.parse.urlparse(base).hostname: return u.scheme in ("http", "https")
    return u.scheme == "https" and any(h == s or h.endswith("." + s) for s in ALLOWED_HOST_SUFFIXES)

class _Redirects(urllib.request.HTTPRedirectHandler):
    def __init__(self, base): self.base = base
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not _host_ok(newurl, self.base): raise UpdateError("refused a redirect to a host that is not GitHub: %s" % urllib.parse.urlparse(newurl).hostname)
        return super().redirect_request(req, fp, code, msg, headers, newurl)

def _opener(base):
    return urllib.request.build_opener(_Redirects(base))

# ---------------------------------------------------------------- versions
def parse_version(v):
    """'v1.2.3' / '1.2.3-beta.1' -> sortable tuple, or None. A pre-release sorts before its release."""
    m = re.match(r"^\s*[vV]?(\d+(?:\.\d+){0,3})(?:[-+.]?([0-9A-Za-z.-]+))?\s*$", str(v or ""))
    if not m: return None
    nums = [int(x) for x in m.group(1).split(".")]
    while len(nums) < 4: nums.append(0)
    pre = m.group(2)
    return (tuple(nums), 0 if pre else 1, pre or "")

def newer(latest, current):
    a, b = parse_version(latest), parse_version(current)
    return bool(a and b and a > b)

def clean_notes(text):
    """Release notes (Markdown) -> readable plain text, bounded."""
    t = str(text or "").replace("\r\n", "\n").replace("\r", "\n")
    t = re.sub(r"<!--.*?-->", "", t, flags=re.S)
    t = re.sub(r"<[^>]+>", "", t)
    t = re.sub(r"^\s{0,3}#{1,6}\s*", "", t, flags=re.M)
    t = re.sub(r"\*\*(.+?)\*\*", r"\1", t); t = re.sub(r"`([^`]+)`", r"\1", t)
    t = re.sub(r"\[([^\]]+)\]\((https?://[^)\s]+)\)", r"\1 (\2)", t)
    t = re.sub(r"^\s*[-*+]\s+", "  • ", t, flags=re.M)
    t = re.sub(r"\n{3,}", "\n\n", t).strip()
    return t[:NOTES_LIMIT] + ("\n..." if len(t) > NOTES_LIMIT else "")

# ---------------------------------------------------------------- the check
class Info:
    """status: uptodate | available | older | none (no release published yet) | offline | limited | error"""
    def __init__(self, status, current, message="", **kw):
        self.status, self.current, self.message = status, current, message
        self.latest = kw.get("latest"); self.name = kw.get("name"); self.notes = kw.get("notes", ""); self.page = kw.get("page")
        self.published = kw.get("published"); self.asset = kw.get("asset"); self.sha_asset = kw.get("sha_asset"); self.full = kw.get("full")
        self.repo = kw.get("repo"); self.base = kw.get("base", API_BASE)
    @property
    def can_install(self): return self.status == "available" and bool(self.asset)
    def __repr__(self): return "Info(%s, current=%s, latest=%s)" % (self.status, self.current, self.latest)

def _get_json(url, base, timeout):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"})
    with _opener(base).open(req, timeout=timeout) as r:
        raw = r.read(5 * 1024 * 1024 + 1)
    if len(raw) > 5 * 1024 * 1024: raise UpdateError("the release information is unreasonably large")
    return json.loads(raw.decode("utf-8"))

def check(current, repo=None, timeout=8, environ=None, dirs=()):
    """Looks up the latest published release. Never raises: the answer is an Info with a status."""
    repo = parse_repo(repo) if repo else configured_repo(dirs, environ)[0]
    base = api_base(environ)
    if not repo: return Info("error", current, "The update repository setting is not valid (expected owner/name).")
    url = "%s/repos/%s/releases/latest" % (base, repo)
    try:
        j = _get_json(url, base, timeout)
    except urllib.error.HTTPError as e:
        if e.code == 404: return Info("none", current, "No release has been published yet.", repo=repo, base=base)
        if e.code in (403, 429): return Info("limited", current, "GitHub is limiting requests from this network right now. Try again later.", repo=repo, base=base)
        return Info("error", current, "GitHub answered %s %s." % (e.code, e.reason), repo=repo, base=base)
    except (urllib.error.URLError, socket.timeout, TimeoutError, ConnectionError, ssl.SSLError, OSError) as e:
        return Info("offline", current, "Could not reach GitHub (%s). You may be offline." % (getattr(e, "reason", None) or e), repo=repo, base=base)
    except UpdateError as e:
        return Info("error", current, str(e), repo=repo, base=base)
    except (ValueError, UnicodeDecodeError):
        return Info("error", current, "GitHub sent an answer that could not be read.", repo=repo, base=base)
    if not isinstance(j, dict) or not j.get("tag_name"):
        return Info("none", current, "No release has been published yet.", repo=repo, base=base)
    if j.get("draft") or j.get("prerelease"):
        return Info("none", current, "No full release has been published yet.", repo=repo, base=base)
    tag = str(j["tag_name"]); ver = tag[1:] if tag[:1] in "vV" else tag
    if parse_version(ver) is None: return Info("error", current, "The latest release has a tag that is not a version (%s)." % tag[:40], repo=repo, base=base)
    kw = dict(latest=ver, name=str(j.get("name") or tag)[:120], notes=clean_notes(j.get("body")), page=j.get("html_url"), published=str(j.get("published_at") or "")[:10], repo=repo, base=base)
    assets = [a for a in (j.get("assets") or []) if isinstance(a, dict)]
    for a in assets:
        n = str(a.get("name", ""))
        if ASSET_RE.match(n) and a.get("browser_download_url"):
            kw["asset"] = {"name": n, "url": a["browser_download_url"], "size": int(a.get("size") or 0), "digest": str(a.get("digest") or "")}
            for b in assets:
                if b.get("name") == n + ".sha256" and b.get("browser_download_url"): kw["sha_asset"] = {"name": b["name"], "url": b["browser_download_url"]}
        elif re.match(r"^Fishing_Reimagined_v?\d[\w.\-]*\.zip$", n) and a.get("browser_download_url"): kw["full"] = a["browser_download_url"]
    if kw.get("page") and not _host_ok(str(kw["page"]), base): kw["page"] = None
    if newer(ver, current):
        why = "" if kw.get("asset") else " This release has no verified update package, so it cannot be installed from here; use the release page."
        return Info("available", current, "Version %s is available.%s" % (ver, why), **kw)
    if parse_version(ver) == parse_version(current): return Info("uptodate", current, "You have the latest version.", **kw)
    return Info("older", current, "You have a newer build than the latest release.", **kw)

# ---------------------------------------------------------------- verified download
def sha256_file(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""): h.update(b)
    return h.hexdigest()

def _expected_hash(info, timeout):
    """The published SHA-256 of the update zip, from the .sha256 asset (preferred) and/or GitHub's digest. When both exist they must agree."""
    got = []
    d = (info.asset.get("digest") or "").lower()
    if d.startswith("sha256:") and re.fullmatch(r"[0-9a-f]{64}", d[7:]): got.append(d[7:])
    if info.sha_asset:
        if not _host_ok(info.sha_asset["url"], info.base): raise UpdateError("the checksum file is not on GitHub")
        req = urllib.request.Request(info.sha_asset["url"], headers={"User-Agent": USER_AGENT})
        with _opener(info.base).open(req, timeout=timeout) as r: raw = r.read(4096).decode("utf-8", "replace")
        m = re.search(r"\b([0-9a-fA-F]{64})\b", raw)
        if not m: raise UpdateError("the published checksum file is not a SHA-256 checksum")
        got.append(m.group(1).lower())
    if not got: raise UpdateError("this release publishes no checksum for the update package, so it cannot be verified: nothing was downloaded")
    if len(set(got)) > 1: raise UpdateError("the two published checksums of this release disagree: nothing was installed")
    return got[0]

def download(info, dest_dir, progress=None, timeout=30):
    """Downloads the update zip into dest_dir and verifies its SHA-256. Returns the path. Raises UpdateError (the file is deleted when it does not verify)."""
    if not info.can_install: raise UpdateError("there is no update package to download")
    a = info.asset
    if not _host_ok(a["url"], info.base): raise UpdateError("the update package is not hosted on GitHub: refused")
    want = _expected_hash(info, timeout)                    # before the big download: no checksum, no download
    os.makedirs(dest_dir, exist_ok=True)
    path = os.path.join(dest_dir, os.path.basename(a["name"]))
    req = urllib.request.Request(a["url"], headers={"User-Agent": USER_AGENT, "Accept": "application/octet-stream"})
    h = hashlib.sha256(); n = 0
    try:
        with _opener(info.base).open(req, timeout=timeout) as r, open(path, "wb") as f:
            total = int(r.headers.get("Content-Length") or a.get("size") or 0)
            if total > MAX_DOWNLOAD: raise UpdateError("the update package is unreasonably large (%d MB): refused" % (total >> 20))
            while True:
                b = r.read(1 << 18)
                if not b: break
                n += len(b)
                if n > MAX_DOWNLOAD: raise UpdateError("the update package is unreasonably large: refused")
                h.update(b); f.write(b)
                if progress: progress(n, total)
    except UpdateError:
        _rm(path); raise
    except (urllib.error.URLError, socket.timeout, TimeoutError, ConnectionError, ssl.SSLError, OSError) as e:
        _rm(path); raise UpdateError("the download failed (%s). Nothing was changed." % (getattr(e, "reason", None) or e))
    if a.get("size") and n != a["size"]: _rm(path); raise UpdateError("the download is incomplete (%d of %d bytes). Nothing was changed." % (n, a["size"]))
    if h.hexdigest() != want:
        _rm(path); raise UpdateError("the downloaded file does NOT match its published SHA-256 checksum. It was deleted and nothing was installed.")
    return path

def _rm(p):
    try: os.remove(p)
    except OSError: pass

def unpack(zip_path, dest):
    """Zip-slip-safe, size-limited unpack into the (new, empty) dest. Returns the package folder (the one holding SHA256SUMS.txt and VERSION.txt)."""
    dest = os.path.abspath(dest); os.makedirs(dest, exist_ok=True)
    if os.listdir(dest): raise UpdateError("internal error: the unpack folder is not empty")
    try: z = zipfile.ZipFile(zip_path)
    except zipfile.BadZipFile: raise UpdateError("the update package is not a valid zip file")
    with z:
        infos = z.infolist()
        if len(infos) > MAX_FILES or sum(i.file_size for i in infos) > MAX_UNPACKED: raise UpdateError("the update package is unreasonably large: refused")
        for i in infos:
            name = i.filename.replace("\\", "/")
            if name.startswith("/") or re.match(r"^[A-Za-z]:", name) or ".." in name.split("/") or ((i.external_attr >> 16) & 0o170000) == 0o120000:
                raise UpdateError("the update package contains an unsafe path (%s): refused" % name[:60])
            out = os.path.abspath(os.path.join(dest, name))
            if os.path.commonpath([dest, out]) != dest: raise UpdateError("the update package contains an unsafe path: refused")
        z.extractall(dest)
    cands = [dest] + [os.path.join(dest, d) for d in os.listdir(dest) if os.path.isdir(os.path.join(dest, d))]
    for c in cands:
        if os.path.isfile(os.path.join(c, "SHA256SUMS.txt")) and os.path.isfile(os.path.join(c, "VERSION.txt")): return c
    raise UpdateError("the update package has no SHA256SUMS.txt / VERSION.txt: refused")

def prepare(info, work_dir, progress=None):
    """download + verify + unpack + check that the package says it is the version announced. Returns the package folder."""
    zp = download(info, os.path.join(work_dir, "download"), progress)
    pkg = unpack(zp, os.path.join(work_dir, "package"))
    v = open(os.path.join(pkg, "VERSION.txt"), encoding="utf-8").read().strip()
    if parse_version(v) != parse_version(info.latest): raise UpdateError("the package says it is version %s but the release is %s: refused" % (v, info.latest))
    return pkg

def make_work_dir(base=None):
    return tempfile.mkdtemp(prefix="FishingReimagined_update_", dir=base)

def cleanup(path):
    shutil.rmtree(path, ignore_errors=True)
