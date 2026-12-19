# Fishing Reimagined — v1.0.0 source review

**Reel In. Cash Out.** — LikesMod

Fishing Reimagined is an independent single-player fishing mod that adds fish storage,
weight-based pricing and sales, cinematic fish keeping and controller support.
This source snapshot is intended for inspecting the code behind version 1.0.0.

## Release status

Executable distribution is under security review. The original installer was flagged by
multiple antivirus engines. The detections have not yet been confirmed as false positives.
This archive contains source for review, not an installer, update or playable release.
Do not disable antivirus protections or run the flagged installer.

## Source layout

| Directory | Contents |
| --- | --- |
| `payload/scripts/` | All ten shipped Luau gameplay and UI script files |
| `setup/` | Graphical setup, installation engine, GitHub updater and icon generator |
| `payload/tools/` | Current Windows KEEP helper source |
| `dev/legacy_helper_v1/` | Legacy KEEP helper source |
| `native/fr-keep-launcher/` | Optional native helper startup plugin and its VISE SDK headers |
| `dev/plugin_source_weight_tap/` | Native weight-tap plugin, vendored VISE code and test |
| `build/` | Original build and integrity tooling, kept for inspection |
| `dev/tests/` | Selected archived offline test sources |
| `dev/tools/` | Asset generation source |
| `docs/` | Changelog and fish pricing data |

The [original review snapshot](https://github.com/Likesmod/Fishing-Reimagined/tree/80d74686ef0f4d910d4dc0b820f1ada17e456de3) matched the ten Luau files in the original installer.
The pricing changes in this branch are separate from that release.

## Optional market pricing

Open the fishing inventory with **F11** or **RB/R1 + D-pad Left**. Press **P**, **Xbox X** or **PlayStation Square** to switch between the original prices and US market prices. The game remembers your choice. See [pricing and controls](docs/PRICING.md) for all 35 rates and how sales work.

See [SECURITY.md](SECURITY.md) for the previous static review and its limitations,
[BUILD_REVIEW.md](BUILD_REVIEW.md) for build provenance and omitted dependencies,
[NETWORK.md](NETWORK.md) for the expected network behavior, and [SOURCE_SHA256SUMS.txt](SOURCE_SHA256SUMS.txt) to verify the source snapshot.
The checksums identify bytes; they do not certify code safety.

## Rights and attribution

LikesMod's original material is licensed under the [LikesMod Source-Available Licence](LICENSE.txt).
The licence permits inspection and personal use of official releases, with separate
redistribution, resale and rebranding requiring permission except where otherwise
permitted by law, GitHub's terms or applicable third-party licences.
This is source-available, not open source. The included VISE material retains its
original MIT licence and notices.
The [original third-party notices](payload/THIRD_PARTY_NOTICES.txt) are preserved
from the archived release; their statement that project terms were not chosen
describes the earlier release, not this source publication.

This project is independent of Rockstar Games, Take-Two Interactive, VODKA and VISE.
Game files and compiled plugins or executables are not included.
