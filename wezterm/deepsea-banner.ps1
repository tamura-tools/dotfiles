# 2026-12-29 作成: WezTerm 起動時、Herdr が表示されるまでの間だけ深海テーマの挨拶を出す。
# wezterm.lua の gui-startup（Windows）から、Herdr 本体を起動する前に呼ばれる。ペインの中身や bootstrap には触れない。
try {
  $e = [char]27
  $hi = "$e[38;2;61;214;195m"
  $tx = "$e[38;2;205;231;229m"
  $dm = "$e[38;2;90;140;138m"
  $rs = "$e[0m"
  $art = @(
    ' ____  _____ _____ ____    ____  _____    _    ',
    '|  _ \| ____| ____|  _ \  / ___|| ____|  / \   ',
    '| | | |  _| |  _| | |_) | \___ \|  _|   / _ \  ',
    '| |_| | |___| |___|  __/   ___) | |___ / ___ \ ',
    '|____/|_____|_____|_|     |____/|_____/_/   \_\'
  )
  Write-Host ''
  foreach ($line in $art) { Write-Host ("  " + $line) -ForegroundColor Cyan }
  Write-Host ''
  Write-Host "  $hi// D E E P   S E A   / /   S Y S T E M   O N L I N E$rs"
  Write-Host "  $dm----------------------------------------------$rs"
  Write-Host "  $tx ABYSS NODE E1   $dm|$tx   DEPTH 2000m   $dm|$tx   $(Get-Date -Format 'yyyy-MM-dd HH:mm')$rs"
  Write-Host ''
} catch {
  # 表示に失敗しても起動は続ける
}
