#!/bin/bash
# Herdr shell standby. cd inside the script so the pane cwd becomes ~/claude.
cd "$HOME/claude" || exit 1
case "$1" in
  grok) echo "Grok Build はシェル待機。使うとき: grok" ;;
  claude) echo "個人Claude Code はシェル待機。使うとき: claude" ;;
  *) echo "シェル待機" ;;
esac
exec bash
