#!/bin/bash
# Herdr の Antigravity。~/claude で agy --remote-control を起動する（この Mac 上で動かしつつ Web/スマホから遠隔操作できる）。
# 2026-12-29: --remote-agent は会話をクラウドのリモートエージェントで動かすためローカルのフォルダが見えず、--remote-control に変更。
cd "$HOME/claude" || exit 1
exec "$HOME/.local/bin/agy" --remote-control
