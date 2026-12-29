param(
    [switch]$ConfigureOnly,
    # 2026-09-24 退避：ローカルLLM再構築待ち（Local LLM ワークスペースと一緒に停止）
    # [switch]$SkipLocal,
    # 2026-11-17: 対象のワークスペース（EXECUTION / Extra）を廃止したため未使用。
    # 古い呼び出しが引数エラーにならないよう、受け付けるだけにしている。
    [switch]$SkipReview,
    [switch]$SkipExtra
)

$ErrorActionPreference = 'Stop'

# herdr.exe のJSON出力はUTF-8。Windows PowerShell 5.1 はネイティブコマンドの出力を
# 既定でcp932として解釈するため、端末タイトルに日本語が入るとJSONが壊れ
# ConvertFrom-Json が「無効なオブジェクト」で失敗する(2026-08-20)。
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 全CLIをカラー表示で起動する（Mac版 herdr-bootstrap.sh と同じ扱い）。
# AIエージェントのシェルなど NO_COLOR=1 / FORCE_COLOR=0 の環境から bootstrap を実行すると、
# その値が herdr server と各ペインに引き継がれ、Claude Code の Clawd や Antigravity の
# グラデーションが無色になる（2026-12-28 実測）。サーバー起動前にここで上書きする。
Remove-Item Env:NO_COLOR -ErrorAction SilentlyContinue
$env:COLORTERM = 'truecolor'
$env:FORCE_COLOR = '3'

$herdrExe = Join-Path $env:LOCALAPPDATA 'Programs\Herdr\bin\herdr.exe'
$codexAccountScript = Join-Path $env:USERPROFILE 'dotfiles\wezterm\codex-account.ps1'
$workRoot = 'C:\claude'

# ===== 構成（2026-12-02 再編）=====
# ワークスペースは「デフォルト」1つ、4面。（2026-12-28: 2枚目の「Remote」を廃止）
# 2026-12-29 変更: 右下 Antigravity を --remote-agent（会話をクラウドのリモートエージェントで実行し、C:\claude が見えない）から
#   --remote-control（この PC 上で動かしつつ Web/スマホから遠隔操作できる）に変更。
# 2026-12-29 配置変更（田村さん指定）: 左下を Antigravity、右下を Grok Build にした。cursor-agent のペインは外した
#   （ワーカーは引き続きタスクスケジューラのバックグラウンド常駐で動かす）。
# 2026-12-29 修正: ペインが3枚の状態から4枚目を足すとき、左下をさらに下に割って「左3段＋右1枚」になっていた。
#   3枚のときは1枚だけの列を割り、すでに「左3段＋右1枚」なら3段の一番下のペインを閉じて、右の列を下に割って 2x2 に戻す。
#   （herdr pane move は同じタブ内への移動を受け付けないため、閉じて割り直す）
# 2026-12-28 配置変更（田村さん指定）: ①会社Claude Code ②会社Codex ③Grok Build ④Antigravity
# 2026-12-28 変更: 左下の Grok Build を cursor-agent（Cursor Cloud Agent の個人用 My Machines ワーカー）にした。
# 2026-12-28 変更: 左下の cursor-agent は対話用にした。ワーカー（cursor-agent worker start）は Herdr の外で、
#   タスクスケジューラのバックグラウンド常駐として動かす。
#   ┌──────────────────────────────┬──────────────────────────────┐
#   │ Commander（会社Claude）         │ Codex Work - Main（会社Codex）  │
#   ├──────────────────────────────┼──────────────────────────────┤
#   │ Antigravity（--remote-control） │ Grok Build                      │
#   └──────────────────────────────┴──────────────────────────────┘
#   - 左下 Antigravity: 2026-12-29 に cursor-agent（対話）の位置へ移した。C:\claude で agy --remote-control を起動する。
#     cursor-agent のペインは外した。クラウドからの受け口になるワーカーは、引き続きタスクスケジューラでバックグラウンド常駐させる。
#   - 右下 Grok Build: 2026-12-29 に Antigravity の位置へ置いた。F9 の「Grok Build」と同じく C:\claude で grok を起動する。
#   - 旧 右下 Antigravity: 2026-12-28 から F9 の「Antigravity CLI (会社 / Auto)」と同じコマンドで自動起動していた。
#     （現行の C:\claude\AGENTS.md は、スクリプトからの公式 agy の呼び出しを可としている）
#     同日、旧 Personal - Flex（既定は個人Claude Code）を置き換えた。
#     何か動いていればブートストラップは触らない。
#   - 2026-12-02 まで左下にあった「Claude Work - Extra」（会社Claude 2本目）は外した。
#     Pigeon / Gorilla は特定のペインに依存しないので、どのペインからでも呼べる。
# 2026-12-02 追加: 2枚目のワークスペース「Remote」（左右2面）。Remote Control の待受専用。
#   ┌───────────────────────┬──────────────────────────┐
#   │ RC - Claude Work（会社）│ RC - Claude Personal（個人）│
#   └───────────────────────┴──────────────────────────┘
#   各ペインで claude --remote-control（対話セッション＋Remote Control）を起動する。
#   会話はペインに表示され、手元とスマホ / claude.ai/code の両方から続けられる（1ペイン = 1会話）。
#   アカウント（CLAUDE_CONFIG_DIR）が違うのでペインは2つ必要。
# 2026-11-17 に外したもの（必要になったら dotfiles の git 履歴から戻す）:
#   - Extra（Grok / Antigravity CLI / Codex Work - Extra）と 🛠 Work … 使うときだけ F9 ランチャーから起動する
#   - Sol（個人Codex）… 常駐をやめた。F9 の「Codex CLI (個人)」から起動する
#   - 📮 受付 / 🦍 EXECUTION / 🐦 EXECUTION と Loop Inbox Receiver … 🦍ループを外した。
#     Pigeon はループに乗せず、pigeon コマンドを都度実行する
# ※ loop-inbox/loop_reset_execution.py と tests/test_slot_contract.py は、このファイルの旧記述
#   （$loopSupervisor 等・slot 1 / 2 の契約）を前提にしている。🦍ループを再開する場合は旧版を戻すこと。
# ※ Mac 版 herdr-bootstrap.sh も 2026-11-21 に同じ「デフォルト1つ・4面」へ再編した
#   （4面の中身は自宅用で異なる: おうち / Sol / T-SSS / Codex Work - Main）。
# herdr には並べ替えコマンドが無く、番号は作成順で決まる。
$workspacePlan = @(
    'デフォルト'
)
$legacyWorkspaceLabels = @{
    'デフォルト' = 'CONTROL / ENTRY'
}
# 廃止・退避したワークスペース。既存セッションに残っていても、位置による採用・リネームの対象にしない
# （残っていた旧ワークスペースが「デフォルト」として転用されるのを防ぐ）。
# 旧ワークスペース自体はこのスクリプトでは閉じない。消すときは herdr server を止めて保存状態を消す。
$retiredWorkspaceLabels = @(
    'Local LLM',        # 2026-09-24 退避：ローカルLLM再構築待ち
    'Extra',            # 以下 2026-11-17 廃止（旧名も含める）
    'Extra Agents',
    '📮 受付',
    '🦍 受付',
    '🦍 EXECUTION',
    'Review Agents',
    '🐦 EXECUTION',
    '🐦 EXECUTION 2',
    '🛠 Work',
    'Remote'           # 2026-12-28 廃止：リモート用パネル
)

function Get-HerdrJson {
    param([string[]]$Arguments)

    $raw = & $herdrExe @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Herdr command failed: $($Arguments -join ' ')"
    }
    return ($raw | ConvertFrom-Json)
}

function Test-HerdrServer {
    $result = & $herdrExe status server 2>$null | Out-String
    return ($LASTEXITCODE -eq 0 -and $result -match 'status:\s+running')
}

function Start-HerdrServer {
    if (Test-HerdrServer) {
        return
    }

    Start-Process -FilePath $herdrExe -ArgumentList @('server') -WindowStyle Hidden
    foreach ($attempt in 1..40) {
        Start-Sleep -Milliseconds 250
        if (Test-HerdrServer) {
            return
        }
    }
    throw 'Herdr server did not become ready within 10 seconds.'
}

# ---------- ワークスペース ----------

function Get-WorkspaceList {
    $response = Get-HerdrJson @('workspace', 'list')
    return @($response.result.workspaces) | Sort-Object number
}

# 計画順にワークスペースを解決する。
#   1. 同じラベルが既にあればそれを使う
#   2. その位置に「計画外のラベル」のワークスペースがあれば採用してリネームする
#      （新規セッションの既定ワークスペースを w1 CORE として拾うため）
#   3. どちらでもなければ新規作成する（既存セッションでは末尾に付く）
function Resolve-Workspaces {
    $existing = @(Get-WorkspaceList)
    $resolved = [ordered]@{}

    for ($i = 0; $i -lt $workspacePlan.Count; $i++) {
        $label = $workspacePlan[$i]

        $match = $existing | Where-Object label -eq $label | Select-Object -First 1
        if ($match) {
            $resolved[$label] = $match.workspace_id
            continue
        }

        # 旧役割名は位置ではなくラベルで移行する。既存環境ではReview Agentsが
        # w4にある場合があり、位置採用するとExtra Agentsを誤転用するため。
        $legacyLabel = $legacyWorkspaceLabels[$label]
        $legacy = $existing | Where-Object label -eq $legacyLabel | Select-Object -First 1
        if ($legacy) {
            Write-Host "Renaming workspace: $legacyLabel -> $label" -ForegroundColor Cyan
            & $herdrExe workspace rename $legacy.workspace_id $label | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to rename workspace: $($legacy.workspace_id)"
            }
            $legacy.label = $label
            $resolved[$label] = $legacy.workspace_id
            continue
        }

        # 位置での採用は先頭（デフォルト）だけ。2枚目以降で既存の別用途ワークスペースを
        # 転用しないよう、Remote 等は見つからなければ新規作成する（2026-12-02）。
        $candidate = if ($i -eq 0) { $existing | Select-Object -Skip $i -First 1 } else { $null }
        if ($candidate -and ($workspacePlan -notcontains $candidate.label) -and ($retiredWorkspaceLabels -notcontains $candidate.label)) {
            Write-Host "Renaming workspace: $($candidate.label) -> $label" -ForegroundColor Cyan
            & $herdrExe workspace rename $candidate.workspace_id $label | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to rename workspace: $($candidate.workspace_id)"
            }
            $candidate.label = $label
            $resolved[$label] = $candidate.workspace_id
            continue
        }

        Write-Host "Creating workspace: $label" -ForegroundColor Cyan
        $created = Get-HerdrJson @('workspace', 'create', '--label', $label, '--cwd', $workRoot, '--no-focus')
        $workspaceId = $created.result.workspace.workspace_id
        $resolved[$label] = $workspaceId
        $existing = @($existing) + ([pscustomobject]@{
            workspace_id = $workspaceId
            label        = $label
            number       = 9999
        })
    }

    return $resolved
}

# ---------- ペイン ----------

# ペインを画面上の位置で 上 → 下、左 → 右 の順（左上 → 右上 → 左下 → 右下）に並べて返す。
# 2026-12-02: 以前は pane_id の番号順で並べていたが、ペインを閉じて開き直すと番号と位置が
# ずれる（番号も p9 の次が pA になり [int] 変換で落ちた）。herdr pane layout の座標を使う。
function Get-SortedPaneIds {
    param([string]$WorkspaceId)

    $response = Get-HerdrJson @('pane', 'list', '--workspace', $WorkspaceId)
    $first = @($response.result.panes)[0].pane_id
    $layout = Get-HerdrJson @('pane', 'layout', '--pane', $first)
    return @(@($layout.result.layout.panes) |
        Sort-Object { [int]$_.rect.y }, { [int]$_.rect.x } |
        ForEach-Object pane_id)
}

function Split-HerdrPane {
    param(
        [string]$PaneId,
        [ValidateSet('right', 'down')][string]$Direction
    )

    $response = Get-HerdrJson @('pane', 'split', '--pane', $PaneId, '--direction', $Direction, '--no-focus')
    return $response.result.pane.pane_id
}

# ペインの座標（herdr pane layout）を返す。
function Get-PaneRects {
    param([string]$WorkspaceId)

    $response = Get-HerdrJson @('pane', 'list', '--workspace', $WorkspaceId)
    $first = @($response.result.panes)[0].pane_id
    $layout = Get-HerdrJson @('pane', 'layout', '--pane', $first)
    return @($layout.result.layout.panes)
}

# 4枚が 2x2（左右2列、各列に上下2枚）になっているか。
function Test-PaneGrid2x2 {
    param([string]$WorkspaceId)

    $panes = @(Get-PaneRects $WorkspaceId)
    if ($panes.Count -ne 4) { return $false }
    $xs = @($panes | ForEach-Object { [int]$_.rect.x } | Sort-Object -Unique)
    $ys = @($panes | ForEach-Object { [int]$_.rect.y } | Sort-Object -Unique)
    if ($xs.Count -ne 2 -or $ys.Count -ne 2) { return $false }
    foreach ($x in $xs) {
        if (@($panes | Where-Object { [int]$_.rect.x -eq $x }).Count -ne 2) { return $false }
    }
    return $true
}

# 左右の列に分ける。戻り値は @{ Left = 上から順; Right = 上から順 }。1列しかなければ Right は空。
function Get-PaneColumns {
    param([string]$WorkspaceId)

    $panes = @(Get-PaneRects $WorkspaceId)
    $xs = @($panes | ForEach-Object { [int]$_.rect.x } | Sort-Object -Unique)
    $left = @($panes | Where-Object { [int]$_.rect.x -eq $xs[0] } | Sort-Object { [int]$_.rect.y })
    $right = @()
    if ($xs.Count -ge 2) {
        $right = @($panes | Where-Object { [int]$_.rect.x -ne $xs[0] } | Sort-Object { [int]$_.rect.y })
    }
    return @{ Left = $left; Right = $right }
}

function Close-HerdrPane {
    param([string]$PaneId)

    & $herdrExe pane close $PaneId | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to close pane: $PaneId"
    }
}

# 目標枚数までペインを用意する。既に 2x2 なら何もしない（冪等）。
function Initialize-PaneGrid {
    param(
        [string]$WorkspaceId,
        [int]$Want = 4
    )

    $ids = @(Get-SortedPaneIds $WorkspaceId)
    # 2面は左右に並べる（Remote 用。2026-12-02）
    if ($ids.Count -eq 1 -and $Want -eq 2) {
        Split-HerdrPane $ids[0] 'right' | Out-Null
    }
    if ($ids.Count -eq 1 -and $Want -eq 4) {
        $topLeft = $ids[0]
        $topRight = Split-HerdrPane $topLeft 'right'
        Split-HerdrPane $topLeft 'down' | Out-Null
        Split-HerdrPane $topRight 'down' | Out-Null
    }
    # 2026-12-29: 4枚そろっていても 2x2 でないことがある（左3段＋右1枚など）。
    #   片側の列が3段、反対側が1枚なら、3段の一番下のペインを閉じて1枚の列を下に割り、2x2 に戻す。
    #   閉じるのは3段の一番下だけ。左3段のときは、そこは元の右下（Antigravity）で、起動し直せる。
    if ($Want -eq 4 -and @(Get-SortedPaneIds $WorkspaceId).Count -eq 4 -and -not (Test-PaneGrid2x2 $WorkspaceId)) {
        $cols = Get-PaneColumns $WorkspaceId
        if ($cols.Left.Count -eq 3 -and $cols.Right.Count -eq 1) {
            Write-Host 'Repairing pane layout: left 3 stacked + right 1 -> 2x2' -ForegroundColor Yellow
            Close-HerdrPane $cols.Left[-1].pane_id
            Split-HerdrPane $cols.Right[0].pane_id 'down' | Out-Null
        }
        elseif ($cols.Right.Count -eq 3 -and $cols.Left.Count -eq 1) {
            Write-Host 'Repairing pane layout: left 1 + right 3 stacked -> 2x2' -ForegroundColor Yellow
            Close-HerdrPane $cols.Right[-1].pane_id
            Split-HerdrPane $cols.Left[0].pane_id 'down' | Out-Null
        }
        else {
            Write-Warning 'Pane layout is not 2x2 and could not be repaired automatically.'
        }
    }
    # 不足分を埋める。2026-12-29: 3枚で左右2列なら、1枚だけの列を下に割る（以前は位置順で最後のペインを
    #   下に割っていたため、左2枚＋右1枚のときに左下が割れて左3段＋右1枚になった）。
    while ((Get-SortedPaneIds $WorkspaceId).Count -lt $Want) {
        $target = $null
        $direction = 'down'
        if ($Want -eq 4) {
            $cols = Get-PaneColumns $WorkspaceId
            if ($cols.Right.Count -eq 0) {
                # 1列に縦積みなら、いちばん上を右に割って2列にする
                $target = $cols.Left[0].pane_id
                $direction = 'right'
            }
            elseif ($cols.Right.Count -eq 1 -and $cols.Left.Count -ge 2) {
                $target = $cols.Right[0].pane_id
            }
            elseif ($cols.Left.Count -eq 1 -and $cols.Right.Count -ge 2) {
                $target = $cols.Left[0].pane_id
            }
            elseif ($cols.Left.Count -eq 1 -and $cols.Right.Count -eq 1) {
                $target = $cols.Left[0].pane_id
            }
        }
        if (-not $target) {
            $target = @(Get-SortedPaneIds $WorkspaceId)[-1]
        }
        Split-HerdrPane $target $direction | Out-Null
    }
}

# ラベルを画面上の位置順（左上 → 右上 → 左下 → 右下）で割り当てる。以降のエージェント起動は並び順ではなく
# ラベルで引く（herdr pane list の返却順は作成順ではない。2026-08-30 の学び）。
function Set-PaneLabels {
    param(
        [string]$WorkspaceId,
        [string[]]$Labels
    )

    $ids = @(Get-SortedPaneIds $WorkspaceId)
    for ($i = 0; $i -lt $Labels.Count -and $i -lt $ids.Count; $i++) {
        & $herdrExe pane rename $ids[$i] $Labels[$i] | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to rename pane: $($ids[$i]) -> $($Labels[$i])"
        }
    }
}

function Get-PaneByLabel {
    param(
        [string]$WorkspaceId,
        [string]$Label
    )

    $response = Get-HerdrJson @('pane', 'list', '--workspace', $WorkspaceId)
    return @($response.result.panes) |
        Where-Object label -eq $Label |
        Select-Object -First 1
}

# ---------- エージェント ----------

function Get-LiveAgentPaneIds {
    $response = Get-HerdrJson @('agent', 'list')
    return @($response.result.agents | ForEach-Object pane_id)
}

# 1ペインの不一致・起動失敗では止めず、そのペインだけ飛ばして残りを起動する（2026-10-20）。
# 占有中のペインへコマンドを送らない安全側は変えない。飛ばしたものは最後にまとめて表示し exit 1 にする
# （WezTerm は herdr server の起動だけを待つため、exit 1 でも画面は開く。理由は bootstrap.log に残る）。
$script:skippedPanes = New-Object System.Collections.Generic.List[string]
function Skip-Pane {
    param([string]$Message)
    Write-Warning "Skipped: $Message"
    $script:skippedPanes.Add($Message)
}

function Start-AgentIfMissing {
    param(
        [object]$Pane,
        [string]$Command,
        [string]$DisplayName,
        [string[]]$LiveAgentPaneIds,
        # 会話用ペイン（w1 デフォルト / w2 Extra）。人が手で起動し直すことがあるため、
        # 何か動いていれば照合せず「使用中」として触らない（警告・exit 1 にしない。2026-10-20）
        [switch]$Interactive
    )

    if (-not $Pane) {
        Skip-Pane "Required pane is missing: $DisplayName"
        return
    }
    try {
        $identity = Get-PaneIdentity $Pane.pane_id $Command
    } catch {
        Skip-Pane "$DisplayName ($($Pane.pane_id)): $($_.Exception.Message)"
        return
    }
    if ($identity.state -eq 'matching') {
        Write-Host "Already running (process / role / env verified): $DisplayName" -ForegroundColor DarkGray
        return
    }
    if ($identity.state -ne 'empty' -and $Interactive) {
        Write-Host "In use (not verified, left as is): $DisplayName" -ForegroundColor DarkGray
        return
    }
    if ($identity.state -ne 'empty') {
        Skip-Pane "Pane $($Pane.pane_id) is occupied by an unverified session ($DisplayName): $($identity.reason). Stop/restart the correct role, then re-run bootstrap."
        return
    }

    Write-Host "Starting: $DisplayName" -ForegroundColor Cyan
    # 既に動いているサーバーが NO_COLOR=1 / FORCE_COLOR=0 を持っていても、ペインのシェル側で色を有効にする。
    $paneCommand = 'Remove-Item Env:NO_COLOR -ErrorAction SilentlyContinue; $env:COLORTERM = ''truecolor''; $env:FORCE_COLOR = ''3''; ' + $Command
    & $herdrExe pane run $Pane.pane_id $paneCommand
    if ($LASTEXITCODE -ne 0) {
        Skip-Pane "Failed to start: $DisplayName"
    }
}

function Get-PaneIdentity {
    param([string]$PaneId, [string]$Command = ' ')
    $checker = Join-Path $workRoot 'loop-inbox\loop_process_identity.py'
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Command))
    # 環境が読めない場合も occupied。タイトルだけで稼働済みとはしない。
    $raw = & py -3.13 $checker --pane $PaneId --command-b64 $encoded
    if ($LASTEXITCODE -ne 0) { throw "Process identity check failed: $PaneId" }
    return ($raw | ConvertFrom-Json)
}

# ---------- メイン ----------

Start-HerdrServer

$workspaces = Resolve-Workspaces
$control = $workspaces['デフォルト']

# デフォルト: 4面（左上 → 右上 → 左下 → 右下 の順にラベルを付ける）。
# ラベルは、一方が他方の前方一致にならない名前にする（ペイン名で宛先を探す処理の取り違え防止）。
Initialize-PaneGrid $control 4
Set-PaneLabels $control @(
    'Commander - Claude Work / Opus 5',
    'Codex Work - Main',
    'Antigravity',
    'Grok Build'
)

$liveAgentPaneIds = Get-LiveAgentPaneIds
$userRoot = $env:USERPROFILE

$claudeWork = "Set-Location C:\claude; Write-Host 会社Claude Code はシェル待機。使うとき: claude"
# 左下 Antigravity。この PC 上で動かしつつ Web/スマホから遠隔操作できる（--remote-control）。PATH が古くても動くよう実体パスで呼ぶ。
$agyPane = "Set-Location C:\claude; & $userRoot\AppData\Local\agy\bin\agy.exe --remote-control"
# 右下 Grok Build。F9 の「Grok Build」と同じく C:\claude で grok を起動する。終了してもペインのシェルは残る。
# PATH が古くても動くよう実体パスで呼ぶ。
# 2026-12-29: 左下の cursor-agent（対話）はペインから外した。ワーカーはタスクスケジューラのバックグラウンド常駐のまま。
$grokPane = "Set-Location C:\claude; & $userRoot\.grok\bin\grok.exe"
# Codex 会社（~/.codex-work）。自動承認フラグ（--approve-for-me）は付けない（常駐枠のため）。
$codexWorkMain = "Set-Item Env:AGMSG_AGENT codex; Set-Location C:\claude; & $codexAccountScript -Account work --cloud"

# 会話用ペイン。何か動いていれば照合せず「使用中」として触らない（-Interactive）。
Start-AgentIfMissing (Get-PaneByLabel $control 'Commander - Claude Work / Opus 5') $claudeWork 'Commander' $liveAgentPaneIds -Interactive
Start-AgentIfMissing (Get-PaneByLabel $control 'Codex Work - Main') $codexWorkMain 'Codex Work - Main' $liveAgentPaneIds -Interactive
Start-AgentIfMissing (Get-PaneByLabel $control 'Antigravity') $agyPane 'Antigravity' $liveAgentPaneIds -Interactive
Start-AgentIfMissing (Get-PaneByLabel $control 'Grok Build') $grokPane 'Grok Build' $liveAgentPaneIds -Interactive

# 2026-12-28: 2枚目のワークスペース「Remote」（RC - Claude Work / RC - Claude Personal）は廃止した。
& $herdrExe workspace focus $control | Out-Null

if ($script:skippedPanes.Count -gt 0) {
    Write-Warning "Bootstrap finished with $($script:skippedPanes.Count) skipped pane(s):"
    $script:skippedPanes | ForEach-Object { Write-Warning "  - $_" }
    exit 1
}

if (-not $ConfigureOnly) {
    & $herdrExe
}