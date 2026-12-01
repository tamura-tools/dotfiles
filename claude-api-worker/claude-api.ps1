# -*- coding: utf-8 -*-
# Max月次APIクレジットで claude -p を実行するワーカー用ラッパー。
# - 設定フォルダは ~/.claude-api に固定し、サブスク用プロファイルには触れない
# - APIキーは Doppler から子プロセスにだけ渡す（シェルやマシンの環境変数に置かない）
# - 対話モードでは起動しない（常に -p で実行する）
#
# 使い方は同じフォルダの README.md を参照。

$ErrorActionPreference = 'Stop'

# Doppler の保存先（キーの値はここに書かない）
$DopplerProject = 'loop-reception'
$DopplerConfig  = 'prd'
$SecretName     = 'ANTHROPIC_API_KEY'

# 既定モデル。CLAUDE_API_WORKER_MODEL か引数の --model で上書きできる
$DefaultModel = if ($env:CLAUDE_API_WORKER_MODEL) { $env:CLAUDE_API_WORKER_MODEL } else { 'sonnet' }

$ConfigDir = Join-Path $HOME '.claude-api'
if (-not (Test-Path $ConfigDir)) { New-Item -ItemType Directory -Path $ConfigDir | Out-Null }

# このプロセスと子プロセスの中だけで環境を整える。
# サブスクのログイン情報・別経路の認証・呼び出し元セッションの情報を外し、
# APIキー以外の認証が使われないようにする。
$RemoveVars = @(
  'CLAUDE_CODE_OAUTH_TOKEN', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_API_KEY', 'ANTHROPIC_BASE_URL',
  'CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY',
  'ANTHROPIC_MODEL',
  'CLAUDECODE', 'CLAUDE_PID', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CODE_SESSION_ID',
  'CLAUDE_CODE_CHILD_SESSION', 'CLAUDE_CODE_CHILD_NOTES_DIR', 'CLAUDE_CODE_BRIDGE_SESSION_ID',
  'CLAUDE_CODE_MESSAGING_SOCKET', 'CLAUDE_CODE_MESSAGING_TOKEN', 'CLAUDE_CODE_SESSION_ATTENDED'
)
foreach ($v in $RemoveVars) { Remove-Item "Env:$v" -ErrorAction SilentlyContinue }
$env:CLAUDE_CONFIG_DIR = $ConfigDir

# 引数に --model が無ければ既定モデルを付ける
$ClaudeArgs = @($args)
$HasModel = $ClaudeArgs | Where-Object { $_ -eq '--model' -or $_ -like '--model=*' }
if (-not $HasModel) { $ClaudeArgs = @('--model', $DefaultModel) + $ClaudeArgs }

# 診断用: claude-api --auth-status で、この経路の認証状態だけを表示する
if ($ClaudeArgs -contains '--auth-status') {
  & doppler run -p $DopplerProject -c $DopplerConfig --only-secrets $SecretName -- claude auth status
  exit $LASTEXITCODE
}

& doppler run -p $DopplerProject -c $DopplerConfig --only-secrets $SecretName -- claude -p @ClaudeArgs
exit $LASTEXITCODE
