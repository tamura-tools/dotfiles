#!/bin/bash
# Herdr の cursor-agent クラウド待機。~/claude で Cursor Cloud Agent の個人用 My Machines ワーカーを起動する。
# cursor-agent worker（start なし）はヘルプを表示して終わるだけなので、start を付ける。
cd "$HOME/claude" || exit 1
exec "$HOME/.local/bin/cursor-agent" worker start
