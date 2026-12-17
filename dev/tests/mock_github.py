# Shared by the update tests: a local HTTP server that imitates the GitHub Releases API (NOT GitHub) and a builder for update packages.
import os, sys, json, hashlib, http.server, threading, zipfile, io
def sha(b): return hashlib.sha256(b).hexdigest()
# ---------- a package zip as the maintainer would publish it
def make_pkg_zip(version, settings_text="return { card_width = 350 }\n", extra=None, bad_sums=False, wrap=None):
    files = {"VERSION.txt": version + "\n", "scripts/fishing_business_v020_inventory.luau": "-- main %s\n" % version, "scripts/lib/fishing_business_settings.luau": settings_text,
             "plugins/weight-tap.asi": "ASI-%s" % version, "tools/keep_release_helper.py": "# helper %s\n" % version, "THIRD_PARTY_NOTICES.txt": "notices\n"}
    files.update(extra or {})
    rows = ["# sha256  path"] + ["%s  %s" % (sha(v.encode() if isinstance(v, str) else v) if not (bad_sums and k.endswith(".asi")) else "0" * 64, k) for k, v in sorted(files.items()) if k != "VERSION.txt"]
    rows.append("%s  VERSION.txt" % sha((version + "\n").encode()))
    files["SHA256SUMS.txt"] = "\n".join(rows) + "\n"
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", zipfile.ZIP_DEFLATED) as z:
        for k, v in files.items(): z.writestr((wrap + "/" if wrap else "") + k, v)
    return bio.getvalue()

# ---------- the mock GitHub
class State: pass
S = State(); S.mode = "release"; S.calls = []
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, code, body=b"", ctype="application/json", extra=None):
        self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        S.calls.append((self.path, self.headers.get("User-Agent"), self.headers.get("Authorization")))
        base = "http://127.0.0.1:%d" % self.server.server_port
        if self.path == "/repos/Likesmod/Fishing-Reimagined/releases/latest":
            m = S.mode
            if m == "empty": return self._send(404, b'{"message":"Not Found"}')
            if m == "limited": return self._send(403, b'{"message":"API rate limit exceeded"}', extra={"X-RateLimit-Remaining": "0"})
            if m == "server": return self._send(500, b"oops")
            if m == "badjson": return self._send(200, b"<html>not json")
            if m == "draft": return self._send(200, json.dumps({"tag_name": "v9.9.9", "draft": True}).encode())
            if m == "badtag": return self._send(200, json.dumps({"tag_name": "nightly"}).encode())
            if m == "redirect": return self._send(302, b"", extra={"Location": "http://evil.example.com/x"})
            ver = S.ver
            assets = [{"name": "Fishing_Reimagined_v%s_update.zip" % ver, "browser_download_url": base + "/dl/update.zip", "size": len(S.zip), "digest": "sha256:" + S.zip_hash},
                      {"name": "Fishing_Reimagined_v%s_update.zip.sha256" % ver, "browser_download_url": base + "/dl/update.sha256", "size": 80},
                      {"name": "Fishing_Reimagined_v%s.zip" % ver, "browser_download_url": base + "/dl/full.zip", "size": 10}]
            if m == "nochecksum": assets = [dict(assets[0], digest="")]
            if m == "noasset": assets = [assets[2]]
            if m == "foreign": assets[0] = dict(assets[0], browser_download_url="https://evil.example.com/update.zip")
            return self._send(200, json.dumps({"tag_name": "v" + ver, "name": "Fishing Reimagined " + ver, "draft": False, "prerelease": False, "published_at": "2026-12-20T01:02:03Z",
                              "html_url": "https://github.com/Likesmod/Fishing-Reimagined/releases/tag/v" + ver, "body": "## What's new\r\n- **Better** cooler camera\r\n- `fix` the thing\r\n<!-- hidden -->\r\n[docs](https://github.com/Likesmod/Fishing-Reimagined)", "assets": assets}).encode())
        if self.path == "/dl/update.zip":
            return self._send(200, S.zip_served if getattr(S, "zip_served", None) is not None else S.zip, "application/zip")
        if self.path == "/dl/update.sha256": return self._send(200, ("%s  Fishing_Reimagined_v%s_update.zip\n" % (S.sha_published, S.ver)).encode(), "text/plain")
        self._send(404, b"{}")
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H); threading.Thread(target=srv.serve_forever, daemon=True).start()
ENV = {"FR_UPDATE_API": "http://127.0.0.1:%d" % srv.server_port}
def setup(ver="1.0.1", **kw):
    S.ver = ver; S.zip = make_pkg_zip(ver, **kw); S.zip_hash = sha(S.zip); S.sha_published = S.zip_hash; S.zip_served = None; S.mode = "release"; S.calls.clear()

