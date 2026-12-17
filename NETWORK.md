# Expected network behavior — v1.0.0

This document describes the archived source, not all behavior of the compiled
installer. The installer is still under antivirus review.

## Installer / updater

The updater source is `setup/fr_update.py`. With its default settings:
- Release metadata is requested over HTTPS from `api.github.com`, using the
  public releases endpoint for `Likesmod/Fishing-Reimagined`.
- Release assets and checksum files are downloaded using the GitHub release
  URLs. The updater checks HTTPS hostnames against `github.com` and
  `githubusercontent.com` (including subdomains), and checks redirects.
- The source has a configurable repository and a loopback-only test API
  setting for offline tests; these are not the default network destination.
- Requests use the FishingReimagined updater User-Agent and, where applicable,
  API Accept and version headers or an octet-stream Accept header. The source
  does not attach a GitHub account token or upload saved fish data in these
  requests. Normal network requests expose connection metadata such as IP
  addresses to the service and network intermediaries.
- The launcher can open a GitHub release page in the system browser. Browser
  and operating-system network traffic is outside the updater's own HTTP
  request code.
- The source contains a setting to disable the automatic check on window
  startup. This does not establish safety or change the security-review status.

## Other reported domains

A GitHub issue reports that VirusTotal's behavior data includes
`assets.msn.com` and `cl-glcb907925.gcdn.co`. These are not explicit
default updater destinations or accepted GitHub host suffixes in the source.
Their appearance in the sandbox report alone does not establish which
process contacted them. The source inspection has not attributed the reported
connections to a process. No definitive conclusion is made about the compiled
installer or its runtime dependencies.

Please see [SECURITY.md](SECURITY.md) for review findings and limitations.
