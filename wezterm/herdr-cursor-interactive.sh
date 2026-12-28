#!/bin/bash
# Herdr の cursor-agent 対話枠。~/claude で対話用の cursor-agent を起動する。
# ワーカー（cursor-agent worker start）は launchd でバックグラウンド常駐させる。
# cursor-agent を終了してもシェルを残すため、exec はしない。
cd "$HOME/claude" || exit 1
"$HOME/.local/bin/cursor-agent"
exec bash
