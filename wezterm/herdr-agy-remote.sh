#!/bin/bash
# Herdr の Antigravity クラウド待機。~/claude で agy --remote-agent を起動する。
cd "$HOME/claude" || exit 1
exec "$HOME/.local/bin/agy" --remote-agent
