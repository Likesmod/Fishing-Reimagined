# Security review status — 17 December 2026

The original public installer is under investigation. This is not a malware clearance,
and this source snapshot does not replace the vendor review.

## Exact original artifacts

| Artifact | SHA-256 |
| --- | --- |
| Original public ZIP | `a169c02e638ad453da21ac0933e04a1a8a5dd646450acd8452fbe435b916c2db` |
| FishingReimagined_Setup.exe | `c21a8430fb755978fee5966c18adad133c418f007cd1fb8cf48210861d2035e9` |
| Original R1-fix developer kit | `a6a7f72f6f54c2096e93fbccb2a440daadcff825bf36abfbfb0729d122e7e7d2` |

[Original installer report, VirusTotal](https://www.virustotal.com/gui/file/c21a8430fb755978fee5966c18adad133c418f007cd1fb8cf48210861d2035e9)

## Evidence and limitations

The previous static review compared all 25 embedded payload hashes against the
installer's embedded manifest. All matched, including 23 pre-existing files
against the archived developer kit. The two additions were the current KEEP helper
executable and the native startup plugin.

Five project Python code components (the GUI installer, install engine, updater,
current helper and legacy helper) matched Python 3.12 compilations of the archived
source in the compared code-object fields; debug/line/path metadata was excluded.
No Windows executable or embedded code was executed. This review additionally
confirmed the ten shipped Luau scripts are byte-identical to the same files in
the original installer.

Matching source and checksums do not establish safety. Native plugins, the
PyInstaller bootloader, Windows runtime libraries, and third-party components
have not been independently verified from trusted builds. Runtime behavior and
the cause of antivirus detections remain unresolved. None of the tests or
original executables was run for this source snapshot.

The source archive intentionally excludes compiled binaries. It must not be
described as a clean or verified playable release. Updates to the original
release, if any, should follow vendor feedback, independent security review and
safe release validation. Do not bypass antivirus or hosting checks.
