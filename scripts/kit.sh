#!/bin/sh
# Refreshes the page's copy of the ui.zyx.tw kit (web/kit.js and web/kit.css). The page keeps its own copy so the
# Home Screen app opens without a network and never asks ui.zyx.tw for anything; the font comes from theme.css.
set -eu
cd "$(dirname "$0")/../web"
curl -fsS https://ui.zyx.tw/kit/v1.js -o kit.js
curl -fsS https://ui.zyx.tw/kit/v1.css | sed 's|@import "https://ui.zyx.tw/fonts/maple-mono-nf-cn.css";||' > kit.css
grep -q "ui.zyx.tw" kit.css && { echo "kit.css still loads from ui.zyx.tw" >&2; exit 1; }
echo "kit.js $(wc -c < kit.js) bytes, kit.css $(wc -c < kit.css) bytes"
