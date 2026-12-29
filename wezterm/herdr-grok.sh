#!/bin/bash
# Herdr の Grok Build。~/claude で grok を起動する（F9 の「Grok Build」と同じ）。2026-12-29 追加。
# grok を終了してもシェルを残すため、exec はしない。
cd "$HOME/claude" || exit 1
"$HOME/.local/bin/grok"
exec bash
