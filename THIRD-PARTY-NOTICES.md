# Third-party notices

Arc Pocket references the following projects at fixed commits:

| Project | Revision | License |
| --- | --- | --- |
| AwAUI | `80aad9806a4aec945eaeee89f03ab298f16c7bd2` | MIT |
| AwA.Arc | `897543be6296a74373c6e4c71089bf878d220c90` | MIT |

Original license texts are preserved in `licenses/AwAUI-LICENSE.txt` and `licenses/AwA.Arc-LICENSE.txt`.

`patches/metal-virtual-archive.patch` adds an opt-in switch around Metal binary-archive caching. Simulator checks set this switch to avoid an iOS 26 virtual-device archive serialization abort while keeping Metal GPU rendering enabled. Device builds keep the original cache behavior by default. The patch and its digest are included in the build evidence.

AwA.Arc includes third-party design references, Lucide icons and OFL fonts. Its original notices are preserved in `licenses/AwA.Arc-THIRD-PARTY-NOTICES.md`. The upstream Arc font notices are included in the application where the font package is embedded.

The demo is not affiliated with Apple or the upstream projects. Its glass-like surfaces are drawn by AwAUI rather than UIKit Liquid Glass.
