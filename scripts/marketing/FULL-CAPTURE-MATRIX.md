# Full native iWatch capture matrix
The single-scene Apple cloud proof remains independent. A future full run must
produce the following native PNG sets before the shared renderer runs:

| Profile | Native image | Layout | Themes |
| --- | --- | --- | --- |
| iphone | 1206 × 2622 | portrait | dark and light |
| duo-outer | 1398 × 2034 | folded portrait | dark |
| duo-inner | 2853 × 2007 | fully open landscape | dark |
| ipad | 2752 × 2064 | landscape | dark |

All profiles use the same five scene keys in this order: Shows, Episode Progress,
Movies Watchlist, Search, and Movie Details. Capture Episode Progress with the
approved Severance demo; use the approved regular demo for the other four.
Keep the catalog snapshots and artwork off GitHub, stage them only in an
authorized disposable capture environment, and never fall back to live account
or network data when captures are run.

Run `validate_set` from `capture_matrix.py` against each **raw** extracted set,
using observed orientation and posture from the native run. The gate rejects
missing or extra scenes and wrong image geometry; do not derive posture from
the file size or treat this gate as proof of Apple run provenance. Verify the
exact build and destination, visual scene contents and private evidence before
calling the set complete. No public artifacts, release, or site publishing.

The Mac reference used the native simulator framebuffer for iPad landscape and
open Duo landscape. An Apple cloud runner must prove the same capabilities on its
actual SDK and destinations. Do not substitute a landscape rotation of a PNG
or resize an XCTest capture to achieve the expected dimensions.
