# -*- coding: utf-8 -*-
# F9 メニュー用: 入力した依頼ごとに claude-api（claude -p）を実行する入力ループ。
# 対話型の Claude Code は起動しない（毎回 -p の非対話実行なので、Max 月次APIクレジットの対象のまま）。
#
# 操作:
#   Enter            送信
#   Shift/Alt+Enter  改行（複数行の依頼）。複数行の貼り付けは Ctrl+V
#   ↑ / ↓            過去の入力を呼び出す（履歴は ~/.claude-api/repl-history.txt。この画面専用）
#   Ctrl+C           入力中なら終了する（F9 で別のアプリへ切り替えるときもこれで抜ける）
#   /new             新しい会話を始める（既定では前のやり取りを引き継ぐ）
#   /model           モデルを選び直す。/model <名前> で直接指定もできる
#   /exit            終了する
#
# 会話の引き継ぎは、この画面で受け取ったセッションIDを --resume で渡す。
# 同じフォルダで別のペインが動いていても、その会話とは混ざらない。

[Console]::InputEncoding  = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding           = [Text.UTF8Encoding]::new($false)

$Wrapper     = Join-Path $PSScriptRoot 'claude-api.ps1'
$Model       = if ($env:CLAUDE_API_WORKER_MODEL) { $env:CLAUDE_API_WORKER_MODEL } else { 'sonnet' }
$SessionId   = $null
$Total       = 0.0
$Interactive = -not [Console]::IsInputRedirected
$Esc         = [char]27

# ---------- 入力（PSReadLine） ----------
if ($Interactive) {
  Import-Module PSReadLine
  $histDir = Join-Path $HOME '.claude-api'
  if (-not (Test-Path $histDir)) { New-Item -ItemType Directory -Path $histDir | Out-Null }
  Set-PSReadLineOption -HistorySavePath (Join-Path $histDir 'repl-history.txt') `
    -HistorySaveStyle SaveIncrementally -HistoryNoDuplicates -ContinuationPrompt '  ' `
    -AddToHistoryHandler { param($line) $false }   # 履歴への追加は送信時に自分で行う（下の Read-Input）

  # Enter: 入力をそのまま送る。PSReadLine の AcceptLine は入力を PowerShell として解析し、
  # 閉じていない ' や ( があると送信せずに改行するため、内容を退避して空にしてから確定する。
  Set-PSReadLineKeyHandler -Chord Enter -ScriptBlock {
    $line = $null; $cursor = $null
    [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)
    $global:ClaudeReplInput = $line
    [Microsoft.PowerShell.PSConsoleReadLine]::Delete(0, $line.Length)
    [Microsoft.PowerShell.PSConsoleReadLine]::AcceptLine()
  }
  foreach ($k in 'Shift+Enter', 'Alt+Enter', 'Ctrl+Enter') {
    Set-PSReadLineKeyHandler -Chord $k -Function AddLine
  }
  # Ctrl+C: 入力中ならループを抜ける
  Set-PSReadLineKeyHandler -Chord Ctrl+c -ScriptBlock {
    $global:ClaudeReplExit = $true
    $line = $null; $cursor = $null
    [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)
    [Microsoft.PowerShell.PSConsoleReadLine]::Delete(0, $line.Length)
    [Microsoft.PowerShell.PSConsoleReadLine]::AcceptLine()
  }
}

# 1回分の入力を返す。終了したいときは $null を返す
function Read-Input {
  if (-not $Interactive) {
    Write-Host '> ' -NoNewline -ForegroundColor Green
    return [Console]::ReadLine()
  }
  $global:ClaudeReplInput = $null
  $global:ClaudeReplExit  = $false
  Write-Host '> ' -NoNewline -ForegroundColor Green
  $null = [Microsoft.PowerShell.PSConsoleReadLine]::ReadLine($Host.Runspace, $ExecutionContext, $null)
  if ($global:ClaudeReplExit) { return $null }
  $text = $global:ClaudeReplInput
  if ([string]::IsNullOrWhiteSpace($text)) { return '' }
  # 確定のために入力欄を空にしたので、送った内容を書き直す（1行上の「> 」の位置から）
  Write-Host "$Esc[1A`r" -NoNewline
  Write-Host '> ' -NoNewline -ForegroundColor Green
  Write-Host ($text -replace "`r?`n", "`n  ")
  [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory($text)
  return $text
}

# ---------- 表示 ----------
function Show-Header {
  $conv = if ($script:SessionId) { '引き継ぎ中' } else { '新しい会話' }
  Write-Host ''
  Write-Host "== claude -p（APIクレジット） model=$($script:Model)  会話=$conv  作業フォルダ=$((Get-Location).Path)" -ForegroundColor Cyan
  Write-Host '   Enter=送信  Shift/Alt+Enter=改行  ↑=履歴  /new=新しい会話  /model  /exit（Ctrl+Cでも終了）' -ForegroundColor DarkGray
}

$ModelChoices = @(
  @{ Key = '1'; Name = 'sonnet'; Note = '既定。普段の作業向き' },
  @{ Key = '2'; Name = 'opus';   Note = '難しい設計・レビュー向き。費用は高め' },
  @{ Key = '3'; Name = 'haiku';  Note = '短い整形・分類向き。費用は安い' },
  @{ Key = '4'; Name = 'claude-fable-5-2'; Label = 'fable'; Note = 'Fable 5.2。高度な推論・長い作業向き。費用はSonnetの4倍' }
)
function Select-Model {
  Write-Host ''
  Write-Host "モデルを選んでください（Enterだけなら $($script:Model) のまま）" -ForegroundColor Cyan
  foreach ($c in $ModelChoices) {
    $mark = if ($c.Name -eq $script:Model) { '*' } else { ' ' }
    $label = if ($c.Label) { $c.Label } else { $c.Name }
    Write-Host ("  {0}{1}) {2,-7} {3}" -f $mark, $c.Key, $label, $c.Note)
  }
  Write-Host '番号または名前: ' -NoNewline -ForegroundColor Green
  $in = [Console]::ReadLine()
  if ($null -eq $in) { return }
  $in = $in.Trim()
  if ($in -eq '') { return }
  $hit = $ModelChoices | Where-Object { $_.Key -eq $in -or $_.Name -eq $in -or $_.Label -eq $in }
  $script:Model = if ($hit) { $hit.Name } else { $in }
}

# ツールの使用を1行で表す（例: Read: C:\claude\AGENTS.md）
function Format-ToolUse($t) {
  $i = $t.input
  $detail = switch ($t.name) {
    'Read'      { $i.file_path }
    'Write'     { $i.file_path }
    'Edit'      { $i.file_path }
    'Glob'      { $i.pattern }
    'Grep'      { "$($i.pattern)" + $(if ($i.path) { "  ($($i.path))" }) }
    'Bash'       { $i.command }
    'PowerShell' { $i.command }
    'WebFetch'   { $i.url }
    'WebSearch'  { $i.query }
    'Task'       { $i.description }
    'Agent'      { $i.description }
    'Skill'      { $i.skill }
    default {
      # 主な項目を1つ選んで出す。該当が無いときだけ JSON にする
      $keys = 'command', 'file_path', 'path', 'pattern', 'url', 'query', 'skill', 'description', 'prompt'
      $k = $keys | Where-Object { $i.PSObject.Properties.Name -contains $_ -and $i.$_ } | Select-Object -First 1
      if ($k) { $i.$k } else { ($i | ConvertTo-Json -Compress -Depth 3) }
    }
  }
  $detail = "$detail" -replace "`r?`n", ' '
  if ($detail.Length -gt 120) { $detail = $detail.Substring(0, 117) + '...' }
  "  ⎿ $($t.name): $detail"
}

# ---------- 1回分の実行（途中経過を順に表示） ----------
function Invoke-Claude([string]$text) {
  $cliArgs = @('--model', $script:Model, '--output-format', 'stream-json', '--verbose', '--include-partial-messages')
  if ($script:SessionId) { $cliArgs += @('--resume', $script:SessionId) }

  $state = @{ AtLineStart = $true; GotResult = $false; Other = [Collections.Generic.List[string]]::new() }
  Write-Host ''
  $text | & pwsh -NoProfile -ExecutionPolicy Bypass -File $Wrapper @cliArgs 2>&1 | ForEach-Object {
    $line = "$_"
    try { $j = $line | ConvertFrom-Json -ErrorAction Stop } catch { $state.Other.Add($line); return }
    switch ($j.type) {
      'stream_event' {
        $d = $j.event.delta
        if ($j.event.type -eq 'content_block_delta' -and $d.type -eq 'text_delta') {
          Write-Host $d.text -NoNewline
          $state.AtLineStart = $d.text.EndsWith("`n")
        }
      }
      'assistant' {
        foreach ($c in $j.message.content) {
          if ($c.type -eq 'tool_use') {
            if (-not $state.AtLineStart) { Write-Host '' }
            Write-Host (Format-ToolUse $c) -ForegroundColor DarkCyan
            $state.AtLineStart = $true
          }
        }
      }
      'result' {
        $state.GotResult = $true
        if (-not $state.AtLineStart) { Write-Host '' }
        if ($j.session_id) { $script:SessionId = $j.session_id }
        if ($j.is_error) { Write-Host "エラー: $($j.result)" -ForegroundColor Red }
        $cost = [double]$j.total_cost_usd
        $script:Total += $cost
        Write-Host ("[費用 $" + [math]::Round($cost, 4) + " / この画面の合計 $" + [math]::Round($script:Total, 4) + " / " + $script:Model + "]") -ForegroundColor DarkGray
      }
    }
  }
  # JSON にならない出力（認証エラー・クレジット不足など）はそのまま表示する
  if (-not $state.GotResult -and $state.Other.Count -gt 0) {
    Write-Host ($state.Other -join "`n") -ForegroundColor Yellow
  }
}

# ---------- メイン ----------
Select-Model
Show-Header
while ($true) {
  Write-Host ''
  $text = Read-Input
  if ($null -eq $text) { break }
  $text = $text.Trim()
  if ($text -eq '') { continue }

  if ($text -eq '/exit') { break }
  if ($text -eq '/new')  { $SessionId = $null; Show-Header; continue }
  if ($text -eq '/model') { Select-Model; Show-Header; continue }
  if ($text -match '^/model\s+(\S+)$') {
    $name = $Matches[1]
    $hit = $ModelChoices | Where-Object { $_.Key -eq $name -or $_.Name -eq $name -or $_.Label -eq $name }
    $Model = if ($hit) { $hit.Name } else { $name }
    Show-Header; continue
  }
  if ($text -match '^/') { Write-Host '不明なコマンドです。/new  /model  /exit' -ForegroundColor Yellow; continue }

  Invoke-Claude $text
}
Write-Host ''
Write-Host ("終了します。この画面の合計費用: $" + [math]::Round($Total, 4)) -ForegroundColor DarkGray
