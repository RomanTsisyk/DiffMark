#!/bin/zsh
# Refresh the bundled web libraries in Resources/web/vendor from npm.
set -euo pipefail
cd "${0:A:h}/.."
(cd vendor-src && npm install --no-audit --no-fund)
N=vendor-src/node_modules
W=Resources/web/vendor
cp $N/diff2html/bundles/js/diff2html-ui.min.js $N/diff2html/bundles/css/diff2html.min.css $W/
cp $N/marked/lib/marked.umd.js $W/
cp $N/@highlightjs/cdn-assets/highlight.min.js $W/
cp $N/@highlightjs/cdn-assets/styles/github.min.css $W/hljs-light.css
cp $N/@highlightjs/cdn-assets/styles/github-dark.min.css $W/hljs-dark.css
cp $N/github-markdown-css/github-markdown.css $W/
cp $N/mermaid/dist/mermaid.min.js $W/
cp $N/mermaid/LICENSE $W/LICENSE-mermaid
cp $N/diff2html/LICENSE.md $W/LICENSE-diff2html 2>/dev/null || cp $N/diff2html/LICENSE* $W/LICENSE-diff2html
cp $N/marked/LICENSE.md $W/LICENSE-marked
cp $N/@highlightjs/cdn-assets/LICENSE $W/LICENSE-highlightjs
cp $N/github-markdown-css/license $W/LICENSE-github-markdown-css
echo "Vendor files updated."
