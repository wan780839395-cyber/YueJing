# Third-Party Open-Source Notices

YueJing (阅境) is an independent open-source iOS project. It is **not** affiliated with, endorsed by, or sponsored by SillyTavern or any third-party preset, character card, or plugin authors. Any format compatibility support is implemented clean-room for user-imported local resources.

All third-party libraries bundled or linked by YueJing retain their original upstream copyright and license notices:

## Native Swift & C/C++ Dependencies

| Component | Version / Pin | License | Full Text |
| --- | --- | --- | --- |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | `7.0.0` | MIT | [`App/Resources/GRDB-LICENSE.txt`](App/Resources/GRDB-LICENSE.txt) |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | `0.9.19` | MIT | [`App/Resources/ZIPFoundation-LICENSE.txt`](App/Resources/ZIPFoundation-LICENSE.txt) |
| [Google WOFF2](https://github.com/google/woff2) (bounded decoder subset) | `7b67e12355fe7da148db5c19d4261f0a498a9537` | MIT | [`App/Resources/WOFF2-LICENSE.txt`](App/Resources/WOFF2-LICENSE.txt) |
| [Google Brotli](https://github.com/google/brotli) (common + decoder) | `1.2.1` | MIT | [`App/Resources/Brotli-LICENSE.txt`](App/Resources/Brotli-LICENSE.txt) |

## Bundled Offline Web Runtime Libraries (`App/Resources/YueJingTavern*`)

The offline WebView bundles (`YueJingTavernCore.js`, `YueJingTavernLib.js`, `YueJingTavernHL.js`, `YueJingTavernUI.js`, `YueJingTavernTokens.js`, `YueJingTavernFrames.json`) are reproducibly assembled by `scripts/build_story_libraries.py` from 46 pinned npm packages recorded in `scripts/story_tavern_libraries.lock.json`. Complete copyright headers and license texts are shipped inside the app at [`App/Resources/YueJingTavern-LICENSE.txt`](App/Resources/YueJingTavern-LICENSE.txt).

Key license elections and carve-outs:

- **Dual-licensed packages elected under permissive terms**:
  - `dompurify 3.4.2` — distributed under **Apache-2.0** (elected over MPL-2.0).
  - `jszip 3.10.1` — distributed under the **MIT** license option (elected over GPLv3).
  - `jquery-ui-touch-punch 0.2.3` — distributed under the **MIT** license option (elected over GPLv2).
- **Apache-2.0 modifications** (`localforage 1.10.0`, `chevrotain 11.2.0`):
  - Minor packaging adaptations for offline bundled WebView execution are performed transparently by `scripts/build_story_libraries.py`.
- **Font Awesome Free 6.5.2** (`@fortawesome/fontawesome-free`):
  - CSS: **MIT License**
  - Icons / SVG / JS: **CC BY 4.0**
  - Bundled WOFF2 Font Files: **SIL Open Font License 1.1** (Reserved Font Name: `"Font Awesome"`). These font files are NOT relicensed under the repository MIT license and remain strictly under SIL OFL 1.1.
