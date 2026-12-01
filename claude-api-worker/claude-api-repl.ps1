# -*- coding: utf-8 -*-
# F9 メニュー用: 入力した依頼ごとに claude-api（claude -p）を1回ずつ実行する入力ループ。
# 対話型の Claude Code は起動しない（毎回 -p の非対話実行なので、Max 月次APIクレジットの対象のまま）。
#
# 入力方法:
#   依頼文を入力し、空行で送信する（複数行可）
#   /model <名前>  モデルを切り替える（sonnet / opus / haiku など）
#   /cont          直前の会話の続きとして送るか切り替える（claude -p --continue）
#   /exit          終了する

[Console]::InputEncoding  = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding           = [Text.UTF8Encoding]::new($false)

$Wrapper  = Join-Path $PSScriptRoot 'claude-api.ps1'
$Model    = if ($env:CLAUDE_API_WORKER_MODEL) { $env:CLAUDE_API_WORKER_MODEL } else { 'sonnet' }
$Continue = $false
$Total    = 0.0

function Show-Header {
  Write-Host ''
  Write-Host "== claude -p（APIクレジット） model=$Model 続き=$(if ($Continue) {'オン'} else {'オフ'}) 作業フォルダ=$((Get-Location).Path)" -ForegroundColor Cyan
  Write-Host '   依頼文を入力して空行で送信。/model <名前>  /cont  /exit' -ForegroundColor DarkGray
}

Show-Header
while ($true) {
  Write-Host ''
  Write-Host '> ' -NoNewline -ForegroundColor Green
  $lines = @()
  while ($true) {
    $line = [Console]::ReadLine()
    if ($null -eq $line) { if ($lines.Count -eq 0) { exit 0 } else { break } }   # 入力の終端
    if ($lines.Count -eq 0 -and $line -match '^/') { $lines = @($line); break }   # コマンドは1行で即実行
    if ($line -eq '') { if ($lines.Count -gt 0) { break } else { continue } }
    $lines += $line
  }
  $text = ($lines -join "`n").Trim()
  if ($text -eq '') { continue }

  switch -Regex ($text) {
    '^/exit$'          { Write-Host ("合計費用（この画面）: $" + [math]::Round($Total, 4)) -ForegroundColor DarkGray; exit 0 }
    '^/cont$'          { $Continue = -not $Continue; Show-Header; continue }
    '^/model\s+(\S+)$' { $Model = $Matches[1]; Show-Header; continue }
    '^/'               { Write-Host '不明なコマンドです。/model <名前>  /cont  /exit' -ForegroundColor Yellow; continue }
  }
  if ($text -match '^/') { continue }

  $args2 = @('--model', $Model, '--output-format', 'json')
  if ($Continue) { $args2 += '--continue' }
  Write-Host '... 実行中' -ForegroundColor DarkGray
  $raw = $text | & pwsh -NoProfile -ExecutionPolicy Bypass -File $Wrapper @args2 2>&1 | Out-String
  try {
    $j = $raw | ConvertFrom-Json -ErrorAction Stop
    Write-Host ''
    if ($j.is_error) { Write-Host $j.result -ForegroundColor Red } else { Write-Host $j.result }
    $cost = [double]$j.total_cost_usd
    $Total += $cost
    Write-Host ("[費用 $" + [math]::Round($cost, 4) + " / この画面の合計 $" + [math]::Round($Total, 4) + "]") -ForegroundColor DarkGray
  } catch {
    # JSON にならない出力（認証エラー・クレジット不足など）はそのまま表示する
    Write-Host $raw -ForegroundColor Yellow
  }
}
