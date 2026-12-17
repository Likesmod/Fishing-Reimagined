# Archived build provenance and scope

For transparency, the original build scripts are included unchanged.
They are historical source references only. They are not instructions to run or
distribute a replacement while the original release is under security review.

The original release used Python 3.12 bundled with PyInstaller, with Tcl/Tk for
the graphical installer. The archived Windows build also uses a 64-bit C++
toolchain for its native helper-startup plugin. Weight-tap uses the VISE SDK
and the vendored MIT-licensed hook sources.

This snapshot alone does NOT reproduce the released installer:
- Compiled setup, helper and ASI files are excluded.
- Art atlases, sound assets, setup icon and reference pictures are excluded.
  The available generators are kept as source. Some require reference artwork
  or fonts that are not included.
- The original build expects the full developer kit and original public-package
  files. The old public-package documentation and full developer test overlay
  are not included. Selected test sources may require their original layout.
- Original private research, diagnostic probes, logs, source backups and old
  install instructions are not included.
- The original payload manifest covered assets/binaries not present here.
  The new source checksums are independent of that original manifest.
- The previously used packaging and dependency toolchain was not fully pinned.

A reproducible public build guide must be reviewed against the full source,
licensed assets, pinned trusted dependencies, and vendor findings. Do not treat
an incomplete build pipeline or a lower detection count as proof of safety.
