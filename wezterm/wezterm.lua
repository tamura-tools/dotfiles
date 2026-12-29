-- ===================================================================
-- 編集ルール (重要)
-- ===================================================================
-- 1. Palette の色指定は 6桁 RGB HEX (#RRGGBB) のみ対応。
--    8桁 RGBA HEX (#00FFFF33 等) は WezTerm がパースエラーになる。
-- 2. このファイルを壊すと WezTerm 自体が起動不能になる。
--    編集前に必ずファイル内容確認 + 構文チェックを行うこと。
-- ===================================================================

local wezterm = require 'wezterm'
local act = wezterm.action
local mux = wezterm.mux
local config = {}

-- OS判定
local is_windows = wezterm.target_triple:find('windows') ~= nil

-- Herdr はAIプロセスの実体を保持し、複数のWezTermウィンドウから同じ
-- defaultセッションへ接続する。PATHが古いWezTermでも動くよう実体を明示する。
local herdr_exe, herdr_bootstrap
if is_windows then
  herdr_exe = wezterm.home_dir .. '\\AppData\\Local\\Programs\\Herdr\\bin\\herdr.exe'
  herdr_bootstrap = wezterm.home_dir .. '\\dotfiles\\wezterm\\herdr-bootstrap.ps1'
else
  -- macOS: Dock/Finder から起動した WezTerm の PATH は /usr/bin:/bin:/usr/sbin:/sbin だけで、
  -- Homebrew の bin が入らない。gui-startup から呼ぶ子プロセスが `herdr` を解決できず
  -- ブートストラップが無言で落ちるため、実体パスを探して使う（2026-08-30）。
  herdr_exe = 'herdr'
  for _, candidate in ipairs {
    '/opt/homebrew/bin/herdr',                 -- Apple Silicon の Homebrew
    '/usr/local/bin/herdr',                    -- Intel の Homebrew
    wezterm.home_dir .. '/.local/bin/herdr',
  } do
    local f = io.open(candidate, 'r')
    if f then
      f:close()
      herdr_exe = candidate
      break
    end
  end
  herdr_bootstrap = wezterm.home_dir .. '/dotfiles/wezterm/herdr-bootstrap.sh'
end

-- macOS で WezTerm が直接起動する子プロセスに渡す PATH。
-- 非対話ログインシェルは ~/.zshrc を読まないため codex(.npm-global) や grok(.grok) が落ちる。
-- 対話 zsh と同じ並びをここで明示する。
local mac_path_prefix =
  'export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/.grok/bin:'
  .. '/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:$PATH"; '

-- ローカルLLM(LM Studio)の起動コマンド生成。lms は %USERPROFILE%\.lmstudio\bin にあり、
-- PATHが古いセッションでも動くよう明示追加する。model は `lms ls --json` の modelKey。
-- 現行モデルのチャットと、退避リストの旧モデルで共用する。
local function lms_chat(model)
  return '$env:PATH = "$HOME\\.lmstudio\\bin;$env:PATH"; lms chat ' .. model
end

-- 退避リストの旧モデル用。現行モデルの読み込み条件は LM Studio のモデル別設定で管理する。
-- lms chat はファイル読み書きツールを持たないので、ファイルを触らせたいときはこちらを使う。
-- プロバイダ定義は ~/.config/opencode/opencode.json の provider.lmstudio 側にある。
-- ★ ここにモデルを追加したら opencode.json の provider.lmstudio.models にも同じ modelKey を
--    必ず登録する。未登録のまま --model で渡すと、警告なく既定モデル（"model" キーの
--    Nemotron）にフォールバックし、ランチャーがロードした側と食い違って無反応になる（2026-08-05 遭遇）。
-- コンテキスト長はJITロードだと 8192 に落ちて opencode のシステムプロンプトが溢れるため、
-- 毎回 unload → 明示ロードでコンテキストを確保する（9B級のロードで10秒前後）。
local function lms_agent(model, ctx)
  return '$env:PATH = "$HOME\\.lmstudio\\bin;$env:PATH"; lms server start; lms unload --all; '
    .. 'lms load ' .. model .. ' --context-length ' .. (ctx or 32768) .. ' --yes; '
    .. 'cd C:\\claude; opencode --model lmstudio/' .. model
end

-- ===== F9 ランチャー: アプリ定義 =====
-- 選んだアプリは現在選択中のエリアで起動する。
-- Herdr 表示中は Ctrl+C がフォーカス中のエージェントへ渡るため、
-- F9 で切り替えを選んだエリアの作業が中断される。
-- cmd = '' は現在のプロセスを終了してシェルに戻る。
-- 並び順は Windows / Mac で揃える。Claude / Codex のアカウント指定は OS ごとに異なる（統一しない方針）。
local launcher_apps
if is_windows then
  launcher_apps = {
    -- Claude系はアカウント(CLAUDE_CONFIG_DIR)と作業ディレクトリを必ずセットで指定する。
    -- 個人=.claude-personal↔C:\claude / 会社=.claude↔C:\claude。
    { id = 'claude',     label = 'Claude Code',       cmd = 'cd C:\\claude; $env:CLAUDE_CONFIG_DIR = "$HOME\\.claude-personal"; claude' },
    { id = 'claude-work', label = 'Claude Code (会社)', cmd = 'cd C:\\claude; $env:CLAUDE_CONFIG_DIR = "$HOME\\.claude"; claude' },
    -- Max 月次APIクレジットで claude -p を1回ずつ実行する入力ループ（対話型Claude Codeではない。クレジット対象外になるため）。
    -- キーは Doppler loop-reception/prd、設定は ~/.claude-api。詳細は dotfiles/claude-api-worker/README.md。2026-12-01 追加・Windows のみ
    { id = 'claude-api', label = 'claude -p (APIクレジット)', cmd = 'cd C:\\claude; pwsh -NoProfile -ExecutionPolicy Bypass -File "$HOME\\dotfiles\\claude-api-worker\\claude-api-repl.ps1"' },
    -- Codexはデスクトップ既定(~/.codex)と分離し、起動前にメールアドレスまで検証する。
    -- 会社=~/.codex-work / 個人=~/.codex-personal。誤アカウントではCodexを起動しない。
    { id = 'codex',      label = 'Codex CLI (会社 / Auto)', cmd = 'cd C:\\claude; & "$HOME\\dotfiles\\wezterm\\codex-account.ps1" -Account work --approve-for-me' },
    { id = 'codex-personal', label = 'Codex CLI (個人)', cmd = 'cd C:\\claude; & "$HOME\\dotfiles\\wezterm\\codex-account.ps1" -Account personal' },
    { id = 'gemini',     label = 'Gemini CLI',        cmd = 'cd C:\\claude; gemini' },
    -- Antigravity CLI は agy コマンド（%LOCALAPPDATA%\agy\bin）。PATHが古いセッションでも動くよう明示追加
    -- 2026-08-17: 会社アカウント一本化。agy のログイン情報は Windows 資格情報マネージャー（keyring）の
    --   1枠に保存され、USERPROFILE/HOME を差し替えても同じアカウントで認証される（実機確認）。
    --   Codex のような個人/会社の同時併用はできないため、エントリは会社用の1本だけにする。
    { id = 'antigravity', label = 'Antigravity CLI (会社 / Auto)', cmd = '$env:PATH = "$env:LOCALAPPDATA\\agy\\bin;$env:PATH"; cd C:\\claude; agy --mode accept-edits --dangerously-skip-permissions' },
    { id = 'grok',       label = 'Grok Build',         cmd = 'cd C:\\claude; grok' },
    -- Cursor Agent（%LOCALAPPDATA%\cursor-agent）。PATHが古いセッションでも動くよう明示追加。2026-12-03 追加・Windows のみ
    { id = 'cursor-agent', label = 'Cursor Agent', cmd = '$env:PATH = "$env:LOCALAPPDATA\\cursor-agent;$env:PATH"; cd C:\\claude; cursor-agent' },
    -- OpenRouter（会社キー）。キーは Doppler openrouter/prd から注入し、opencode の auth.json には保存しない。
    -- モデルは起動後に /models で選ぶ（無料枠の DeepSeek / Kimi 等）。2026-10-29 追加・Windows のみ
    { id = 'opencode-openrouter', label = 'OpenCode (OpenRouter)', cmd = 'cd C:\\claude; doppler run -p openrouter -c prd -- opencode' },
    { id = 'opencode-local', label = 'OpenCode (Gemma 4 12B・ローカル)', cmd = '$env:PATH = "$HOME\\.lmstudio\\bin;$env:PATH"; lms server start --bind 127.0.0.1 --port 1234; if ($LASTEXITCODE -eq 0) { cd C:\\claude; opencode --model lmstudio/gemma-4-12b-it-qat }' },
    { id = 'lms-chat-local', label = 'LM Studio (Gemma 4 12B・チャット)', cmd = lms_chat('gemma-4-12b-it-qat') .. ' --dont-fetch-catalog --reasoning off' },
    { id = 'lazygit',    label = 'lazygit',           cmd = 'cd $HOME\\dotfiles; lazygit' },
    { id = 'yazi',       label = 'yazi',              cmd = 'yazi' },
    { id = 'dashboard',  label = 'Todoist',            cmd = '& $HOME\\dotfiles\\wezterm\\todoist.ps1' },
    { id = 'calendar',   label = '📅 カレンダー',        cmd = '& $HOME\\dotfiles\\wezterm\\calendar.ps1' },
    -- 自作 Hermes（C:\claude\hermes）。2026-12-18 追加。同日、田村さんの指示で F9 ではほかの項目と同じく選択中のエリアで起動する形に変更。別ウィンドウで開くのは F10 だけ
    { id = 'hermes-hl', label = 'Hermes',             cmd = 'cd C:\\claude\\hermes; powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ./hl.ps1' },
    -- OVHcloud VPS（ssh vps）。VPS 側の ~/.local/bin/vps-agent が tmux セッションの作成・再接続と
    -- PATH / CLAUDE_CONFIG_DIR / CODEX_HOME の設定を行う。Windows / Mac で同じコマンドにする。
    -- new_tab = true: 選択中のエリアを置き換えず、新しいタブで開く（ローカルのAIを止めない・VPS上のシェルへ
    -- ローカル用コマンドを打ち込まない）。2026-12-28 変更
    { id = 'vps-claude', label = 'VPS Claude Code', cmd = 'ssh -t vps /home/ubuntu/.local/bin/vps-agent claude personal', new_tab = true },
    { id = 'vps-claude-work', label = 'VPS Claude Code (会社)', cmd = 'ssh -t vps /home/ubuntu/.local/bin/vps-agent claude work', new_tab = true },
    { id = 'vps-codex', label = 'VPS Codex CLI (個人)', cmd = 'ssh -t vps /home/ubuntu/.local/bin/vps-agent codex personal', new_tab = true },
    { id = 'vps-codex-work', label = 'VPS Codex CLI (会社)', cmd = 'ssh -t vps /home/ubuntu/.local/bin/vps-agent codex work', new_tab = true },
    { id = 'shell',      label = 'PowerShell',        cmd = '' },
  }
else
  launcher_apps = {
    -- 個人=既定の ~/.claude / 会社=~/.claude-work（Windows とは対応が逆。統一しない方針）
    { id = 'claude',     label = 'Claude Code',       cmd = 'unset NO_COLOR CLAUDE_CONFIG_DIR; FORCE_COLOR=3 COLORTERM=truecolor claude' },
    { id = 'claude-work', label = 'Claude Code (会社)', cmd = 'unset NO_COLOR; FORCE_COLOR=3 CLAUDE_CONFIG_DIR=~/.claude-work claude --model opus' },
    -- Codex は herdr-bootstrap.sh と同じ codex-account.sh で会社/個人を切り替える。
    -- 会社=~/.codex-work / 個人=既定の ~/.codex（2026-09-24 実機確認）
    { id = 'codex',      label = 'Codex CLI (会社)',   cmd = 'cd ~/claude && ~/dotfiles/wezterm/codex-account.sh work' },
    { id = 'codex-personal', label = 'Codex CLI (個人)', cmd = 'cd ~/claude && ~/dotfiles/wezterm/codex-account.sh personal' },
    { id = 'gemini',     label = 'Gemini CLI',        cmd = 'cd ~/claude && gemini' },
    -- agy は ~/.local/bin/agy（2026-09-24 実機確認: v1.2.2、ログイン済み）
    { id = 'antigravity', label = 'Antigravity CLI (Auto)', cmd = 'cd ~/claude && agy --mode accept-edits --dangerously-skip-permissions' },
    { id = 'grok',       label = 'Grok Build',         cmd = 'cd ~/claude && grok' },
    { id = 'lazygit',    label = 'lazygit',           cmd = 'cd ~/dotfiles && lazygit' },
    { id = 'yazi',       label = 'yazi',              cmd = 'yazi' },
    { id = 'dashboard',  label = 'Todoist',            cmd = 'bash ~/dotfiles/wezterm/todoist.sh' },
    { id = 'calendar',   label = '📅 カレンダー',        cmd = 'bash ~/dotfiles/wezterm/calendar.sh' },
    -- 自作 Hermes（~/claude/hermes）。2026-12-18 追加。同日、田村さんの指示で F9 ではほかの項目と同じく選択中のエリアで起動する形に変更。別ウィンドウで開くのは F10 と Cmd+Shift+0 だけ
    { id = 'hermes-hl', label = 'Hermes',             cmd = 'cd ~/claude/hermes && ./hl.sh' },
    -- OVHcloud VPS（ssh vps）。VPS 側の ~/.local/bin/vps-agent が tmux セッションの作成・再接続と
    -- PATH / CLAUDE_CONFIG_DIR / CODEX_HOME の設定を行う。Windows / Mac で同じコマンドにする。
    -- new_tab = true: 選択中のエリアを置き換えず、新しいタブで開く（ローカルのAIを止めない・VPS上のシェルへ
    -- ローカル用コマンドを打ち込まない）。2026-12-28 変更
    { id = 'vps-claude', label = 'VPS Claude Code', cmd = 'ssh -t vps /home/ubuntu/.local/bin/vps-agent claude personal', new_tab = true },
    { id = 'vps-claude-work', label = 'VPS Claude Code (会社)', cmd = 'ssh -t vps /home/ubuntu/.local/bin/vps-agent claude work', new_tab = true },
    { id = 'vps-codex', label = 'VPS Codex CLI (個人)', cmd = 'ssh -t vps /home/ubuntu/.local/bin/vps-agent codex personal', new_tab = true },
    { id = 'vps-codex-work', label = 'VPS Codex CLI (会社)', cmd = 'ssh -t vps /home/ubuntu/.local/bin/vps-agent codex work', new_tab = true },
    { id = 'shell',      label = 'Shell',             cmd = '' },
  }
end

-- ===== F9 から外した項目（退避リスト） =====
-- このテーブルはどこからも参照していない（メニューには表示されない）。
-- 戻すときは、該当行を上の launcher_apps へ移すだけでよい。
-- 各行の archived は退避日、reason は退避理由。
local archived_launcher_apps = {
  -- ▼ Windows
  -- 旧世代モデルを明示指定して起動する枠（既定の opus は最新世代に追随するため別枠にしていた）。
  { os = 'windows', archived = '2026-09-24', reason = 'Opus 4.6 指定はもう使わない',
    id = 'claude-opus46', label = 'Claude Code (Opus 4.6)', cmd = 'cd C:\\claude; $env:CLAUDE_CONFIG_DIR = "$HOME\\.claude-personal"; claude --model claude-opus-4-6' },
  { os = 'windows', archived = '2026-09-24', reason = '未使用',
    id = 'claude-clean', label = 'Claude Code (Clean)', cmd = 'cd C:\\claude; $env:CLAUDE_CONFIG_DIR = "$HOME\\.claude-clean"; claude --model opus --tools default --disable-slash-commands --strict-mcp-config --setting-sources user' },
  { os = 'windows', archived = '2026-09-24', reason = '未使用',
    id = 'claude-work-clean', label = 'Claude Code (会社 Clean)', cmd = 'cd C:\\claude; $env:CLAUDE_CONFIG_DIR = "$HOME\\.claude-work-clean"; claude --model opus --tools default --disable-slash-commands --strict-mcp-config --setting-sources user' },
  -- AI委譲キューはペイン注入ではなく、必要時だけ会社Claudeを非対話起動する。WezTerm常駐には依存しない。
  { os = 'windows', archived = '2026-09-24', reason = '未使用',
    id = 'delegate-queue', label = '📨 AI委譲キュー', cmd = 'cd C:\\claude; ai-delegate watch' },
  -- agmsg 本体はエージェント間連絡で使われている（bootstrap が AGMSG_AGENT を設定）。退避したのは閲覧用の表示画面だけ。
  { os = 'windows', archived = '2026-09-24', reason = '閲覧画面は未使用（agmsg 本体は稼働中）',
    id = 'agmsg-watch', label = '📨 agmsg 未ack一覧', cmd = 'cd C:\\claude; agmsg watch' },
  { os = 'windows', archived = '2026-09-24', reason = 'ほぼ未使用',
    id = 'fugu', label = '🐟 Sakana Fugu', cmd = '$env:CODEX_HOME = "$HOME\\.codex-personal"; cd C:\\claude; doppler run --project sakana-ai --config prd -- codex-fugu' },
  { os = 'windows', archived = '2026-09-24', reason = 'ほぼ未使用',
    id = 'fugu-ultra', label = '🐡 Sakana Fugu Ultra', cmd = '$env:CODEX_HOME = "$HOME\\.codex-personal"; cd C:\\claude; doppler run --project sakana-ai --config prd -- codex-fugu-ultra' },
  -- ローカルLLM (LM Studio) の素のチャット。初回は選択モデルのメモリ読込に時間がかかる（9B級で1分前後、35B-A3Bは更に重い）。
  -- ※ こちらはファイルを読めない（lms chat にツール実行の仕組みがない）。ファイル操作は opencode 側を使う。
  -- modelKey は `lms ls --json` 準拠（2026-08-07 時点: Nemotron / Gemma / Qwen3.6-35B-A3B / LFM）。
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち',
    id = 'lms-nemotron', label = '🤖 LLM: Nemotron 9B (壁打ち・日本語)', cmd = lms_chat('nvidia-nemotron-nano-9b-v2-japanese') },
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち',
    id = 'lms-gemma', label = '🤖 LLM: Gemma 4 E4B (画像可)', cmd = lms_chat('google/gemma-4-e4b') },
  -- Qwen3.6 35B-A3B (Q4_K_M / ~22GB / MoE active~3B)。ローカルコーダー枠。
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち',
    id = 'lms-qwen', label = '🤖 LLM: Qwen3.6 35B-A3B (コーダー)', cmd = lms_chat('qwen/qwen3.6-35b-a3b') },
  -- LFM2.5 2.6B (LiquidAI, Q5_K_M / 1.94GB / 最大128kコンテキスト)。軽作業・高速。
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち',
    id = 'lms-lfm', label = '🤖 LLM: LFM2.5 2.6B (軽作業・高速)', cmd = lms_chat('lfm2.5-2.6b') },
  -- ローカルLLMエージェント（opencode 経由。ファイル読み書き・編集まで可能）。cwd=C:\claude。
  -- opencode.json の provider.lmstudio.models と modelKey を揃えること。
  -- LFM2.5 は tool use 学習済みで、LM Studio の OpenAI 互換APIに read_file 定義を渡すと
  -- 正しく tool_calls を返すことを確認済み（2026-08-05 検証。ロードも約6秒と速い）。
  -- Qwen3.6-35B-A3B は ~22GB のため agent 起動時の load が重い。context は他と同じ 32k 既定。
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち',
    id = 'oc-nemotron', label = '🛠 LLM Agent: Nemotron 9B (壁打ち・ファイル可)', cmd = lms_agent('nvidia-nemotron-nano-9b-v2-japanese') },
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち',
    id = 'oc-gemma', label = '🛠 LLM Agent: Gemma 4 E4B (画像・ファイル可)', cmd = lms_agent('google/gemma-4-e4b') },
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち',
    id = 'oc-qwen', label = '🛠 LLM Agent: Qwen3.6 35B-A3B (コーダー・ファイル可)', cmd = lms_agent('qwen/qwen3.6-35b-a3b') },
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち',
    id = 'oc-lfm', label = '🛠 LLM Agent: LFM2.5 2.6B (軽作業・高速)', cmd = lms_agent('lfm2.5-2.6b') },
  -- Hermes Agent + Wiki プリフェッチ（llm-wiki＋AI作業ログの参照）。推論はLM StudioのLFM2.5のみで課金ゼロ。
  -- hermes.exe は venv 内にありPATH未登録のためフルパスで呼ぶ。設定は %LOCALAPPDATA%\hermes\config.yaml。
  -- 2026-08-12: ローカルLLMのツール往復は遅すぎ（9Bで1問4〜10分）かつ小型モデルはツール選択を誤るため、プリフェッチ方式に変更。
  --   起動時に prefetch_wiki.py が Wiki索引＋直近7日のAI作業ログを wiki-session/AGENTS.md に書き出し、
  --   Hermes が cwd の AGENTS.md として自動注入する。モデルはツールなし（-t none の警告は無害）＋思考オフで応答。
  --   ツール不要になったため高速なLFM2.5を採用（実測96秒/問。Nemotron 9Bは同条件で4〜7分）。
  --   Hermes は最低 64K コンテキストを要求するため --context-length 65536 を維持すること。
  { os = 'windows', archived = '2026-09-24', reason = 'ローカルLLM再構築待ち（LM Studio 依存）',
    id = 'hermes', label = '🪽 Hermes Agent (Wiki・作業ログ参照)', cmd = '$env:PATH = "$HOME\\.lmstudio\\bin;$env:PATH"; lms server start; lms unload --all; '
      .. 'lms load lfm2.5-2.6b --context-length 65536 --ttl 1800 --yes; '
      .. '& "$env:LOCALAPPDATA\\Programs\\Python\\Python313\\python.exe" C:\\claude\\hermes\\prefetch_wiki.py; cd C:\\claude\\hermes\\wiki-session; '
      .. '& "$env:LOCALAPPDATA\\hermes\\hermes-agent\\venv\\Scripts\\hermes.exe" chat --provider lmstudio --model lfm2.5-2.6b --toolsets none --reasoning none' },
  -- ▼ Mac
  { os = 'mac', archived = '2026-09-24', reason = '未使用',
    id = 'claude-clean', label = 'Claude Code (Clean)', cmd = 'CLAUDE_CONFIG_DIR=~/.claude-clean claude --model opus --tools default --disable-slash-commands --strict-mcp-config --setting-sources user' },
  { os = 'mac', archived = '2026-09-24', reason = '未使用',
    id = 'claude-work-clean', label = 'Claude Code (会社 Clean)', cmd = 'CLAUDE_CONFIG_DIR=~/.claude-work-clean claude --model opus --tools default --disable-slash-commands --strict-mcp-config --setting-sources user' },
  -- 旧 Mac の Codex は素の `codex`（アカウント分離なし）だった。2026-09-24 に codex-account.sh 経由へ変更。
  { os = 'mac', archived = '2026-09-24', reason = '会社/個人の2項目に置き換え',
    id = 'codex-plain', label = 'Codex CLI', cmd = 'cd ~/claude && codex' },
}

-- InputSelector用のchoicesを構築
local launcher_choices = {}
for _, app in ipairs(launcher_apps) do
  table.insert(launcher_choices, { id = app.id, label = app.label })
end

-- IDからコマンドを引くテーブル
local launcher_cmds = {}
local launcher_new_tab = {}
for _, app in ipairs(launcher_apps) do
  launcher_cmds[app.id] = app.cmd
  launcher_new_tab[app.id] = app.new_tab == true
end

-- 新しいタブでコマンドを起動するアクションを作る（直接キー Ctrl+Shift+G / S から使う。F9 は選択中のエリアで起動）。
-- Windows: powershell -Command（プロファイルは読む＝従来の対話シェルと同じ環境）。終了でタブも閉じる。
-- Mac: zsh -lic（ログイン＋対話で ~/.zshrc を読む＝従来の対話シェルと同じ PATH）。終了でタブも閉じる。
local launcher_cwd = is_windows and 'C:\\claude' or (wezterm.home_dir .. '/claude')
local function spawn_in_new_tab(cmd)
  if not cmd or cmd == '' then
    return act.SpawnCommandInNewTab { cwd = launcher_cwd }
  end
  local args
  if is_windows then
    args = { 'powershell.exe', '-NoLogo', '-Command', cmd }
  else
    args = { '/bin/zsh', '-lic', cmd }
  end
  return act.SpawnCommandInNewTab { args = args, cwd = launcher_cwd }
end

-- ===== レイアウト（2026-11-17 更新: 常駐は4面1枚。WezTerm は Herdr を表示する箱＋作業用タブ） =====
-- 起動直後は分割せず、唯一のペインで Herdr 本体(TUI)を全画面起動する（1枚目のタブ）。
-- レイアウトは Herdr 自身が持つ。F9 で選んだアプリは現在選択中のエリアへ送る。
--   起動時に herdr-bootstrap（-ConfigureOnly / --configure-only）をバックグラウンドで走らせ、
--   サーバー起動→ワークスペース/ペイン構成→エージェント起動まで行う。
--   その完了をペイン側で待ってから herdr TUI クライアントを起動する。
--
--   Windows（herdr-bootstrap.ps1。2026-12-02 再編、2026-12-28 に「Remote」を廃止）: ワークスペースは「デフォルト」（4面）だけ。
--   デフォルト
--   ┌──────────────────────────────┬──────────────────────────────┐
--   │ Commander（会社Claude）         │ Codex Work - Main（会社Codex）  │
--   ├──────────────────────────────┼──────────────────────────────┤
--   │ Antigravity（--remote-control） │ Grok Build                      │
--   └──────────────────────────────┴──────────────────────────────┘
--     2026-12-28 配置変更: 左下は Grok Build、右下は Antigravity を自動起動（旧 Personal - Flex を置き換え）。
--     同日、左下の Grok Build を cursor-agent に変更。その後、左下は対話用の cursor-agent にし、ワーカーはバックグラウンド常駐に移した。
--     2026-12-29 配置変更: 左下は Antigravity、右下は Grok Build。cursor-agent のペインは外し、ワーカーはバックグラウンド常駐のまま。
--   Remote: 左 = RC - Claude Work（会社）/ 右 = RC - Claude Personal（個人）で claude --remote-control を起動する
--     （会話はペインに表示され、手元とスマホ / claude.ai/code の両方から続けられる）。
--     2026-12-02 に外したもの: Claude Work - Extra（会社Claude 2本目）。Pigeon / Gorilla はどのペインからでも呼べる。
--     2026-11-17 に外したもの: Extra / 📮 受付 / 🦍 EXECUTION / 🐦 EXECUTION / 🛠 Work と Loop Inbox Receiver
--     （🦍ループを外し、Pigeon はループに乗せず pigeon コマンドを都度実行する形にした）。
--
--   Mac（herdr-bootstrap.sh。2026-11-21 再編）: Windows と同じく「デフォルト」1つ、4面だけ。
--   ┌──────────────────────────────┬──────────────────────────┐
--   │ Antigravity（--remote-control） │ Grok Build               │
--   ├──────────────────────────────┼──────────────────────────┤
--   │ おうち（個人Claude）           │ Sol（個人Codex）          │
--   └──────────────────────────────┴──────────────────────────┘
--     Mac は自宅用なので4面の中身は Windows と揃えていない。
--     2026-12-28 配置変更: 上段 = Grok Build / Antigravity、下段 = 個人Claude（おうち）/ 個人Codex（Sol）。
--     同日、上段左の Grok Build を cursor-agent に変更。その後、上段左は対話用の cursor-agent にし、ワーカーはバックグラウンド常駐に移した。
--     2026-12-29 配置変更: 上段左は Antigravity、上段右は Grok Build。cursor-agent のペインは外し、ワーカーはバックグラウンド常駐のまま。
--     2026-11-21 に外したもの: Extra / 📮 受付 / 🦍 EXECUTION / 🐦 EXECUTION / 🛠 Work。
--     （2026-12-28 より前は、Grok / Antigravity CLI は使うときだけ F9 から起動していた）
--
--   ※ ワークスペース番号は herdr の作成順で決まる（並べ替えコマンドが無い）。
--      既存セッションへ後から追加すると末尾に付く。
--   ※ herdr はサーバーを止めても session.json からワークスペース構成を復元する。
--      旧構成のワークスペースを消すには、サーバーを止めて保存状態を退避してから起動し直す。
wezterm.on('gui-startup', function(cmd)
  -- Herdrブートストラップ(ConfigureOnly)をバックグラウンドで実行。
  -- 無言で落ちると原因を追えないため、出力は必ずログへ落とす。
  if not cmd then
    if is_windows then
      local log = wezterm.home_dir .. '\\AppData\\Local\\herdr\\bootstrap.log'
      wezterm.background_child_process {
        'powershell.exe', '-ExecutionPolicy', 'Bypass',
        '-Command',
        '& "' .. herdr_bootstrap .. '" -ConfigureOnly *> "' .. log .. '"',
      }
    else
      local log = wezterm.home_dir .. '/.config/herdr/bootstrap.log'
      wezterm.background_child_process {
        '/bin/bash', '-c',
        mac_path_prefix .. 'exec "' .. herdr_bootstrap .. '" --configure-only >"' .. log .. '" 2>&1',
      }
    end
  end

  local tab, pane, window = mux.spawn_window(cmd or {})
  window:gui_window():maximize()

  -- 分割しない。ブートストラップでサーバーが上がるのを待ってから Herdr 本体(TUI)を起動。
  if is_windows then
    -- 前回終了時の client socket が残っていても、今回生成された API socket より新しくなるまで待つ。
    -- 2026-12-29 追加: Herdr の起動を待つ間だけ、深海テーマの挨拶を表示する（deepsea-banner.ps1）。
    pane:send_text('. "$env:USERPROFILE\\dotfiles\\wezterm\\deepsea-banner.ps1"; $api = "$env:APPDATA/herdr/herdr.sock"; $client = "$env:APPDATA/herdr/herdr-client.sock"; foreach ($i in 1..120) { $s = (& "' .. herdr_exe .. '" status server 2>$null | Out-String); if ($LASTEXITCODE -eq 0 -and $s -match "status: +running" -and (Test-Path $api) -and (Test-Path $client) -and (Get-Item $client).LastWriteTimeUtc -ge (Get-Item $api).LastWriteTimeUtc) { break }; Start-Sleep -Milliseconds 500 }; & "' .. herdr_exe .. '"\r\n')
  else
    pane:send_text('for _ in $(seq 1 120); do "' .. herdr_exe .. '" status server 2>/dev/null | grep -qE "status:[[:space:]]+running" && break; sleep 0.5; done; exec "' .. herdr_exe .. '"\r')
  end
end)

-- カスタムカラースキーム
config.color_schemes = {
  ['Claude Coast'] = {
    -- Claude風の紙色とチャコール。ANSI色も明るい背景で読める濃さにする。
    foreground = '#3D3D3A',
    background = '#FAF9F5',
    cursor_bg = '#B65E43',
    cursor_fg = '#FAF9F5',
    cursor_border = '#B65E43',
    selection_bg = '#D8D6C9',
    selection_fg = '#262824',
    ansi = {
      '#292B27', '#A13D36', '#44613D', '#60420F',
      '#365F80', '#784D76', '#306762', '#53564E',
    },
    brights = {
      '#62665C', '#A64736', '#4B673E', '#684818',
      '#3D6586', '#80557E', '#356E68', '#30332E',
    },
    -- 256色指定の黄色も紙色に埋もれない黄土色へ寄せる。
    -- アプリが直接RGBを指定する文字色にはこの表は適用されない。
    indexed = {
      [178] = '#684818', [179] = '#684818', [180] = '#684818',
      [184] = '#604A16', [185] = '#604A16', [186] = '#604A16', [187] = '#604A16',
      [190] = '#55521A', [191] = '#55521A', [192] = '#55521A', [193] = '#55521A',
      [220] = '#684818', [221] = '#684818', [222] = '#684818', [223] = '#684818',
      [226] = '#604A16', [227] = '#604A16', [228] = '#604A16', [229] = '#604A16',
    },
    tab_bar = {
      background = '#EAE7DD',
      active_tab = { bg_color = '#FAF9F5', fg_color = '#3D3D3A', intensity = 'Bold' },
      inactive_tab = { bg_color = '#EAE7DD', fg_color = '#5C5A52' },
      inactive_tab_hover = { bg_color = '#E1DDD2', fg_color = '#3D3D3A' },
      new_tab = { bg_color = '#EAE7DD', fg_color = '#5C5A52' },
      new_tab_hover = { bg_color = '#E1DDD2', fg_color = '#3D3D3A' },
    },
  },
  ['Golden Hour'] = {
    -- 砂色の海と雲に合わせた暖色の文字。ANSI色は暗い写真の上で区別する。
    foreground = '#F2E8D5',
    background = '#222520',
    cursor_bg = '#E8CA8E',
    cursor_fg = '#222520',
    cursor_border = '#E8CA8E',
    selection_bg = '#56645A',
    selection_fg = '#FFF4DE',
    ansi = {
      '#343B35', '#E99B8B', '#B9CF9B', '#E8CA8E',
      '#A7C9D8', '#CBB5D5', '#9DCFC4', '#E3D8C4',
    },
    brights = {
      '#ADB1A2', '#F6B3A4', '#D1E3B7', '#F5DEAD',
      '#C1DEEB', '#E0CBE8', '#BCE7DC', '#FFF4DE',
    },
  },
  ['SF Terminal'] = {
    foreground = '#B0E0E6',       -- 淡いシアン（メインテキスト）
    background = '#0A0A12',       -- ほぼ黒（透過で見えなくなる）
    cursor_bg = '#00FFFF',        -- シアン発光カーソル
    cursor_fg = '#0A0A12',
    selection_bg = '#00FFFF',   -- シアンセレクション
    selection_fg = '#FFFFFF',
    ansi = {
      '#1A1A2E',  -- black: 深い紺
      '#FF3366',  -- red: ネオンピンク
      '#00FF88',  -- green: ネオングリーン
      '#FFAA00',  -- yellow: アンバー警告色
      '#00BBFF',  -- blue: スカイブルー
      '#CC44FF',  -- magenta: ネオンパープル
      '#00FFCC',  -- cyan: アクアグリーン
      '#8899AA',  -- white: スチールグレー
    },
    brights = {
      '#334455',  -- bright black: ダークスチール
      '#FF6699',  -- bright red: ホットピンク
      '#33FFAA',  -- bright green: ミントグロー
      '#FFCC33',  -- bright yellow: ゴールド
      '#33DDFF',  -- bright blue: エレクトリックブルー
      '#DD77FF',  -- bright magenta: ラベンダーグロー
      '#33FFDD',  -- bright cyan: ブライトアクア
      '#DDEEFF',  -- bright white: アイスホワイト
    },
  },
  ['Neuromancer'] = {
    foreground = '#00FF9C',       -- 毒々しいターミナルグリーン
    background = '#080814',       -- 漆黒の紺（壁紙と合う）
    cursor_bg = '#FF0055',        -- ネオンピンクカーソル（目立つ）
    cursor_fg = '#080814',
    selection_bg = '#BF00FF',     -- パープルセレクション
    selection_fg = '#FFFFFF',
    ansi = {
      '#12122A',  -- black: 深淵
      '#FF0055',  -- red: ネオンクリムゾン
      '#39FF14',  -- green: 放射性グリーン
      '#FF6600',  -- yellow: 警告オレンジ
      '#0088FF',  -- blue: エレクトリックブルー
      '#BF00FF',  -- magenta: サイバーパープル
      '#00FFD0',  -- cyan: ターコイズグロー
      '#708090',  -- white: スレートグレー
    },
    brights = {
      '#2A2A4A',  -- bright black: ミッドナイト
      '#FF3377',  -- bright red: ホットマゼンタ
      '#7CFF4B',  -- bright green: アシッドグリーン
      '#FFAA00',  -- bright yellow: アンバーグロー
      '#33BBFF',  -- bright blue: スカイネオン
      '#DD44FF',  -- bright magenta: UVパープル
      '#00FFEE',  -- bright cyan: プラズマシアン
      '#C0D0E0',  -- bright white: クロームシルバー
    },
  },
  ['Holo HUD'] = {
    foreground = '#BEEFFF',       -- ホログラム投影光（淡いアイスシアン）
    background = '#020814',       -- 深宇宙ネイビー（スケスケで背景透過推奨）
    cursor_bg = '#00E5FF',        -- ピュアシアンのHUDカーソル
    cursor_fg = '#020814',
    selection_bg = '#0D7FB8',     -- エレクトリックブルー選択
    selection_fg = '#EAF8FF',
    ansi = {
      '#0A1628',  -- black: HUDフレーム深部
      '#FF2D5F',  -- red: アラートレッド（警告ピクト）
      '#00E5A0',  -- green: ステータスOKグロー
      '#FFB84D',  -- yellow: 注意アンバー（HUD警告色）
      '#00AEEF',  -- blue: エレクトリックシアンブルー
      '#7B68EE',  -- magenta: ホログラムバイオレット
      '#00E5FF',  -- cyan: 主力のピュアシアン
      '#C5E8F5',  -- white: スクリーン反射光
    },
    brights = {
      '#1E3A5F',  -- bright black: 艦橋スチールブルー
      '#FF4D7A',  -- bright red: ホットピンク警報
      '#5CFFCC',  -- bright green: ミントグロー
      '#FFDB5C',  -- bright yellow: ゴールド
      '#33D1FF',  -- bright blue: スカイネオンシアン
      '#A594F9',  -- bright magenta: ラベンダーオーラ
      '#66F5FF',  -- bright cyan: プラズマシアン
      '#EAF8FF',  -- bright white: ホログラムホワイト
    },
  },
  ['Claude Light'] = {
    -- claude.ai の実UIに合わせたパレット
    foreground = '#3D3D3A',       -- Claude 本文テキスト（暖かいダーク）
    background = '#FAF9F5',       -- Claude アイボリー（メイン背景）
    cursor_bg = '#D97757',        -- Claude サンセットコーラル（ブランドオレンジ）
    cursor_fg = '#FAF9F5',
    selection_bg = '#E8E5DC',     -- パネル色相当
    selection_fg = '#1F1E1D',
    ansi = {
      '#1F1E1D',  -- black: Claude ニアブラック
      '#C73E3E',  -- red: 落ち着いた朱
      '#6B8E4E',  -- green: セージ
      '#B5873A',  -- yellow: 温かみのあるオーカー
      '#5B7A9E',  -- blue: muted スレートブルー
      '#9B5E8B',  -- magenta: 控えめプラム
      '#3B8580',  -- cyan: muted ティール
      '#5C5A52',  -- white: 読めるウォームグレー（背景と被らない）
    },
    brights = {
      '#87847C',  -- bright black: ミッドグレー
      '#D97757',  -- bright red: Claude サンセットコーラル
      '#7FA85E',  -- bright green
      '#C9974A',  -- bright yellow
      '#6090B8',  -- bright blue
      '#B070A0',  -- bright magenta
      '#5BA29B',  -- bright cyan
      '#1F1E1D',  -- bright white: 最もコントラスト強い色（アイボリー上で可読）
    },
  },
  -- 2026-12-29 追加: 深海テーマ（デスクトップの深海壁紙・Slack の配色に合わせる）。Windows の既定に使う。
  ['Deep Sea'] = {
    foreground = '#CDE7E5',
    background = '#06171A',
    cursor_bg = '#3DD6C3',
    cursor_fg = '#06171A',
    cursor_border = '#3DD6C3',
    selection_bg = '#0E4A4F',
    selection_fg = '#E8FFFC',
    split = '#1C6B6E',
    ansi = {
      '#0A2226',  -- black
      '#E5534B',  -- red: 通知色
      '#4FC9A4',  -- green
      '#D6C27A',  -- yellow
      '#4FA3C7',  -- blue
      '#A08CC8',  -- magenta
      '#3DD6C3',  -- cyan: 明るいティール
      '#CDE7E5',  -- white
    },
    brights = {
      '#3E6A6C',  -- bright black
      '#FF7A72',  -- bright red
      '#7FE3C4',  -- bright green
      '#EBD99A',  -- bright yellow
      '#7CC3E3',  -- bright blue
      '#C0AEE4',  -- bright magenta
      '#7FF0E0',  -- bright cyan
      '#F0FFFD',  -- bright white
    },
    tab_bar = {
      background = '#06171A',
      active_tab = { bg_color = '#0E4A4F', fg_color = '#3DD6C3', intensity = 'Bold' },
      inactive_tab = { bg_color = '#0A2226', fg_color = '#7FA8A5' },
      inactive_tab_hover = { bg_color = '#0E4A4F', fg_color = '#CDE7E5' },
      new_tab = { bg_color = '#0A2226', fg_color = '#7FA8A5' },
      new_tab_hover = { bg_color = '#0E4A4F', fg_color = '#CDE7E5' },
    },
  },
  -- ティール専用ライトテーマ（2026-12-17）: 淡いミント紙色 + 青緑。ANSI色は明るい背景で読める濃さにする。
  ['Teal Light'] = {
    foreground = '#233331',
    background = '#F4F8F7',
    cursor_bg = '#0F766E',
    cursor_fg = '#F4F8F7',
    cursor_border = '#0F766E',
    selection_bg = '#C9EAE5',
    selection_fg = '#14302D',
    ansi = {
      '#233331',  -- black
      '#B23A3A',  -- red
      '#2F6F4E',  -- green
      '#8A6410',  -- yellow: 黄土色（明るい背景でも消えない）
      '#2B5F8A',  -- blue
      '#7E4A7C',  -- magenta
      '#0C756B',  -- cyan: ティール寄り
      '#5B6E6B',  -- white: 読めるグレー
    },
    brights = {
      '#5F7370',  -- bright black
      '#A8322F',  -- bright red
      '#2A6845',  -- bright green
      '#7A5808',  -- bright yellow
      '#24557F',  -- bright blue
      '#743F73',  -- bright magenta
      '#0A6A61',  -- bright cyan
      '#14201F',  -- bright white: 最も濃い色
    },
    -- 256色指定の黄色も紙色に埋もれない黄土色へ寄せる。
    indexed = {
      [178] = '#7A5808', [179] = '#7A5808', [180] = '#7A5808',
      [184] = '#7A5808', [185] = '#7A5808', [186] = '#7A5808', [187] = '#7A5808',
      [190] = '#6B6410', [191] = '#6B6410', [192] = '#6B6410', [193] = '#6B6410',
      [220] = '#7A5808', [221] = '#7A5808', [222] = '#7A5808', [223] = '#7A5808',
      [226] = '#7A5808', [227] = '#7A5808', [228] = '#7A5808', [229] = '#7A5808',
    },
    tab_bar = {
      background = '#E3EFEC',
      active_tab = { bg_color = '#F4F8F7', fg_color = '#0F766E', intensity = 'Bold' },
      inactive_tab = { bg_color = '#E3EFEC', fg_color = '#4F6663' },
      inactive_tab_hover = { bg_color = '#D5E8E4', fg_color = '#0F766E' },
      new_tab = { bg_color = '#E3EFEC', fg_color = '#4F6663' },
      new_tab_hover = { bg_color = '#D5E8E4', fg_color = '#0F766E' },
    },
  },
}

-- 2026-12-29 変更: Windows の既定を 'Golden Hour' から深海テーマ 'Deep Sea' にした。Mac は 'Tokyo Night' のまま。
config.color_scheme = is_windows and 'Deep Sea' or 'Tokyo Night'
-- ===== 作業場ダーク =====
-- WezTerm はペイン境界の太さを変更できないため、高コントラストの境界色と
-- 非アクティブペインの減光を組み合わせて、仕切りを太く見せる。
-- 2026-12-29 変更: Windows のペイン境界色を深海テーマに合わせて暗いティールにした（以前は '#B6BC9D'）。
config.colors = {
  split = is_windows and '#1C6B6E' or '#7AA2F7',
  -- Windowsのカーソル色は選択中のスキームに従う（暗色プロファイルでも読める）。
  cursor_bg = not is_windows and '#00F5FF' or nil,
  cursor_fg = not is_windows and '#07111A' or nil,
  cursor_border = not is_windows and '#B8FBFF' or nil,
  compose_cursor = is_windows and '#E8CA8E' or '#FFB84D',
}
config.inactive_pane_hsb = {
  saturation = is_windows and 0.85 or 1.0,
  brightness = is_windows and 0.85 or 1.0,
}
-- アクティブペインだけに現れるカーソルを、入力位置の発光インジケーターとして使う。
config.default_cursor_style = 'BlinkingBlock'
config.cursor_blink_rate = 600
config.cursor_blink_ease_in = 'Constant'
config.cursor_blink_ease_out = 'Constant'
config.animation_fps = 10
config.max_fps = 30  -- 2026-12-08 軽量化: 描画上限を60→30に（見た目は変えない）
config.automatically_reload_config = true
-- ~/.wezterm.lua はこのファイルへのシンボリックリンク。WezTerm はリンク側しか監視しないため、
-- dotfiles 側を編集しても再読み込みされなかった（2026-12-15、配色が古いまま残った件）。実体も監視対象に加える。
wezterm.add_to_config_reload_watch_list(wezterm.home_dir .. '/dotfiles/wezterm/wezterm.lua')
-- 2026-06-22: Grok Build の TUI（旧 WezTerm 分割構成の④ペイン）が背景色でセルを塗りつぶし、壁紙が透けなかったため導入。
-- 現在は Herdr TUI 全体の見た目にも効いている（値の見直しは壁紙の整理時に判断する）。
-- WezTerm はペイン個別の透過を持たないので、色付きセル背景の不透明度を全体で下げて透かす。
-- 副作用: 全ペインの選択範囲/シンタックス・差分ハイライト等の色付き背景も薄くなる（既定背景の通常テキストは無変化）。
config.text_background_opacity = is_windows and 0.85 or 1.0
-- Mac は背後のアプリが混ざらないようにする。
config.window_background_opacity = 1.0
config.font = wezterm.font('UDEV Gothic NF')
config.font_size = 10.5
config.initial_cols = 200
config.initial_rows = 50

-- 壁紙ファイル/ディレクトリ定義 (OS別)
-- Mac は wallpapers/mac/ サブフォルダを使う（Win 側との分離・永続化対象）
local wallpaper_file
local wallpaper_dir
if is_windows then
  wallpaper_file = wezterm.home_dir .. '/dotfiles/wezterm/wallpapers/carlos-torres-zxeYXNAj5KM-unsplash.jpg'
  wallpaper_dir = wezterm.home_dir .. '\\dotfiles\\wezterm\\wallpapers\\'
else
  -- Mac は従来の青い壁紙を既定にする。
  wallpaper_file = wezterm.home_dir .. '/dotfiles/wezterm/wallpaper.jpg'
  wallpaper_dir = wezterm.home_dir .. '/dotfiles/wezterm/wallpapers/mac/'
end

-- 壁紙状態の永続化 (Macのみ運用)
-- 状態ファイル: ~/.config/wezterm/wallpaper_state
-- 内容: 1行に壁紙パス、または '_none' = 壁紙なし、未存在/空 = デフォルトにフォールバック
local wallpaper_state_path = wezterm.config_dir .. '/wallpaper_state'

local function read_wallpaper_state()
  local f = io.open(wallpaper_state_path, 'r')
  if not f then return nil end
  local line = f:read('*l')
  f:close()
  if not line or line == '' then return nil end
  if line ~= '_none' then
    -- 保存された壁紙ファイルが削除済みならデフォルトにフォールバック
    local img = io.open(line, 'r')
    if not img then return nil end
    img:close()
  end
  return line
end

local function write_wallpaper_state(path)
  local f = io.open(wallpaper_state_path, 'w')
  if not f then return end
  f:write(path or '')
  f:close()
end

-- 写真の上に紙色を重ね、暗い部分でもチャコール文字が読める背景にする。
-- デスクトップ透過は使わず、既定とプロファイルで同じレイヤーを共有する。
local function coast_background(path)
  return {
    {
      source = { File = path },
      hsb = { brightness = 1.0, saturation = 0.75 },
      opacity = 1.0,
      horizontal_align = 'Center', vertical_align = 'Middle',
      repeat_x = 'NoRepeat', repeat_y = 'NoRepeat',
    },
    {
      source = { Color = '#FAF9F5' },
      width = '100%', height = '100%', opacity = 0.70,
    },
  }
end

-- OS別設定
if is_windows then
  config.default_prog = { 'powershell.exe' }
  config.default_cwd = 'C:/claude'
  -- 2026-12-29 変更: Windows の背景をデスクトップと同じ深海壁紙にし、暗いティールの膜を重ねて文字を読みやすくした。
  -- 壁紙ファイルが無いときは従来の壁紙に戻す。
  local deepsea_wp = wezterm.home_dir .. '/Pictures/Wallpapers/deepsea/deepsea_2560x1440.png'
  local dsf = io.open(deepsea_wp, 'r')
  if dsf then
    dsf:close()
    config.background = {
      {
        source = { File = deepsea_wp },
        hsb = { brightness = 0.55 }, opacity = 1.0,
        horizontal_align = 'Center', vertical_align = 'Middle',
        repeat_x = 'NoRepeat', repeat_y = 'NoRepeat',
      },
      {
        source = { Color = '#06171A' },
        width = '100%', height = '100%', opacity = 0.62,
      },
    }
  else
    config.background = { {
      source = { File = wallpaper_file },
      hsb = { brightness = 0.22 }, opacity = 1.0,
      horizontal_align = 'Center', vertical_align = 'Middle',
      repeat_x = 'NoRepeat', repeat_y = 'NoRepeat',
    } }
  end
else
  config.default_cwd = wezterm.home_dir .. '/claude'
  -- 状態ファイルから前回の壁紙を復元（無ければ wallpaper_file がデフォルト）
  local saved_wp = read_wallpaper_state()
  if saved_wp == '_none' then
    config.background = {}
  else
    config.background = {
      {
        source = { File = saved_wp or wallpaper_file },
        -- 従来の Mac 壁紙の明るさ。画像レイヤーも不透明にして背後を遮断する。
        hsb = { brightness = 0.1 },
        opacity = 1.0,
        horizontal_align = 'Center',
        vertical_align = 'Middle',
        repeat_x = 'NoRepeat',
        repeat_y = 'NoRepeat',
      },
    }
  end
end

-- モデル指定解除
local env_vars = {
  ANTHROPIC_MODEL = '',
  COLORTERM = 'truecolor',
  FORCE_COLOR = '3',
  NO_COLOR = '',
}
if is_windows then
  -- Codex は standalone 実体 (~\.codex\packages\standalone\current\bin) から起動しないと
  -- 補助EXE (codex-resources\codex-windows-sandbox-setup.exe) を絶対パスで解決できない。
  -- ユーザーPATH先頭にも同エントリを追加済み (2026-07-13) だが、WezTerm が起動時の
  -- 古いPATHを保持したまま新ペインを開くケースに備えて設定側でも先頭に付ける。
  local codex_bin = (os.getenv('USERPROFILE') or '') .. '\\.codex\\packages\\standalone\\current\\bin'
  local cur_path = os.getenv('PATH') or ''
  if not cur_path:find(codex_bin, 1, true) then
    env_vars.PATH = codex_bin .. ';' .. cur_path
  end
end
config.set_environment_variables = env_vars

-- ===== プロファイル =====
-- テーマ + 壁紙 + 明るさをセットで切り替え
-- 用途: 個人/会社アカウントの視覚的な区別
local profiles = {
  {
    id = 'claude-coast',
    label = '⛵ Claude Coast — アイボリー + 夕凪の海',
    color_scheme = 'Claude Coast',
    wallpaper = 'carlos-torres-zxeYXNAj5KM-unsplash.jpg',
    paper_overlay = true,
    window_background_opacity = 1.0,
  },
  {
    id = 'golden-hour',
    label = '⛵ Golden Hour — 夕凪の海 + アイボリー',
    color_scheme = 'Golden Hour',
    wallpaper = 'carlos-torres-zxeYXNAj5KM-unsplash.jpg',
    brightness = 0.22,
    window_background_opacity = 1.0,
  },
  {
    id = 'workshop',
    label = '🧱 作業場 — Tokyo Night + Brutalist 4K',
    color_scheme = 'Tokyo Night',
    wallpaper = 'workshop-brutalist-4k.png',
    brightness = 0.45,
    window_background_opacity = nil,
  },
  {
    id = 'personal',
    label = '🏠 個人用 — Tokyo Night + 従来の壁紙',
    color_scheme = 'Tokyo Night',
    wallpaper = 'legacy',       -- 変更前の壁紙を残す
    brightness = 0.1,
    window_background_opacity = nil,  -- デフォルト
  },
  {
    id = 'work',
    label = '🏢 会社用 — Claude Light (壁紙なし)',
    color_scheme = 'Claude Light',
    wallpaper = false,          -- 壁紙なし
    brightness = nil,
    window_background_opacity = 1.0,  -- 完全不透明
  },
  {
    id = 'work-dark',
    label = '🏢 会社用(Dark) — Catppuccin + 海',
    color_scheme = 'Catppuccin Mocha',
    wallpaper = 'sea001.jpg',   -- wallpapers/ 内のファイル名
    brightness = 0.07,
    window_background_opacity = nil,
  },
  {
    id = 'sf-terminal',
    label = '🛸 SF Terminal — スケスケHUD',
    color_scheme = 'SF Terminal',
    wallpaper = false,
    brightness = nil,
    window_background_opacity = 0.55,  -- デスクトップが透けて見える
  },
  {
    id = 'neuromancer',
    label = '💀 Neuromancer — サイバーパンク',
    color_scheme = 'Neuromancer',
    wallpaper = 'cyberpunk_matrix.png',
    brightness = 0.12,
    window_background_opacity = nil,
  },
  {
    id = 'holo-hud',
    label = '🛰 Holo HUD — ホログラム司令艦橋',
    color_scheme = 'Holo HUD',
    wallpaper = false,
    brightness = nil,
    window_background_opacity = 0.55,  -- スケスケ（HUDが宙に浮く感じ）
  },
  {
    id = 'grokbot',
    label = '🤖 Grok Bot — 専用壁紙 (4K)',
    color_scheme = 'Tokyo Night',
    wallpaper = 'grok-bot-4k.png',
    brightness = 1.0,           -- 壁紙自体が暗いので減光しない
    window_background_opacity = nil,
  },
  -- 2026-12-17: ティール用のライトテーマ。旧 grokbot プロファイルは一覧に残す。
  {
    id = 'teal',
    label = '🩵 ティール — ライト',
    color_scheme = 'Teal Light',
    wallpaper = 'teal-light-4k.png',
    brightness = 1.0,           -- 明るい壁紙なのでそのまま
    image_opacity = 1.0,
    fit = 'Cover',              -- ウィンドウ比率に合わせて全体を表示（はみ出し分は切り落とし）
    window_background_opacity = 1.0,
  },
}

-- プロファイルの壁紙パスを解決
local function resolve_wallpaper(profile)
  if profile.wallpaper == true then
    return wallpaper_file
  elseif profile.wallpaper == 'legacy' then
    if is_windows then
      return wezterm.home_dir .. '/dotfiles/wezterm/wallpaper_win.jpg'
    end
    return wezterm.home_dir .. '/dotfiles/wezterm/wallpaper.jpg'
  elseif profile.wallpaper and profile.wallpaper ~= false then
    if is_windows then
      return wezterm.home_dir .. '\\dotfiles\\wezterm\\wallpapers\\' .. profile.wallpaper
    end
    -- Mac は wallpapers/mac/ を優先し、無ければ Windows と共有の wallpapers/ を見る。
    -- （workshop-brutalist-4k.png のように mac/ に複製していないファイルがあるため）
    local mac_path = wezterm.home_dir .. '/dotfiles/wezterm/wallpapers/mac/' .. profile.wallpaper
    local f = io.open(mac_path, 'r')
    if f then
      f:close()
      return mac_path
    end
    return wezterm.home_dir .. '/dotfiles/wezterm/wallpapers/' .. profile.wallpaper
  end
  return nil  -- 壁紙なし
end

-- プロファイルをconfig overridesに適用
local function apply_profile(win, profile)
  local o = win:get_config_overrides() or {}
  o.color_scheme = profile.color_scheme

  local wp = resolve_wallpaper(profile)
  if wp and profile.paper_overlay then
    o.background = coast_background(wp)
  elseif wp then
    o.background = { {
      source = { File = wp },
      hsb = { brightness = profile.brightness or 0.1 },
      opacity = profile.image_opacity or 0.9,
      width = profile.fit,
      height = profile.fit,
      horizontal_align = 'Center',
      vertical_align = 'Middle',
      repeat_x = 'NoRepeat',
      repeat_y = 'NoRepeat',
    } }
  else
    o.background = {}
  end

  o.window_background_opacity = profile.window_background_opacity
  win:set_config_overrides(o)
end

-- ===== 一時的な外観変更（セッション限り、再起動で元に戻る） =====
-- ライトテーマ別設定 { brightness, opacity }
-- brightness: 壁紙を白く飛ばす (1.0超え可)
-- opacity: テーマ背景の不透明度 (高い=テーマ色優先、壁紙はうっすら)
local light_default = { brightness = 2.0, opacity = 0.92 }
local light_themes = {
  ['Claude Coast']             = { paper_overlay = true },
  ['Claude Light']             = light_default,
  ['Tokyo Night Day']         = light_default,
  ['Catppuccin Latte']        = light_default,
  ['Gruvbox Light (Gogh)']    = light_default,
  ['One Half Light (Gogh)']   = light_default,
  ['Solarized Light (Gogh)']  = light_default,
  ['rose-pine-dawn']          = light_default,
  ['Everforest Light (Gogh)'] = light_default,
  ['Ayu Light (Gogh)']        = light_default,
  ['dayfox']                  = light_default,
  ['dawnfox']                 = light_default,
}

local color_schemes = {
  -- Dark
  'Deep Sea',  -- 2026-12-29 追加
  'Golden Hour',
  'Tokyo Night',
  'Tokyo Night Storm',
  'Catppuccin Mocha',
  'Catppuccin Macchiato',
  'Dracula (Gogh)',
  'Gruvbox Dark (Gogh)',
  'Nord',
  'One Half Dark (Gogh)',
  'Solarized Dark (Gogh)',
  'Kanagawa (Gogh)',
  'rose-pine',
  'Everforest Dark (Gogh)',
  'Ayu Dark (Gogh)',
  'nightfox',
  -- SF / Cyberpunk
  'SF Terminal',
  'Neuromancer',
  'Holo HUD',
  -- Light
  'Claude Coast',
  'Claude Light',
  'Tokyo Night Day',
  'Catppuccin Latte',
  'Gruvbox Light (Gogh)',
  'One Half Light (Gogh)',
  'Solarized Light (Gogh)',
  'rose-pine-dawn',
  'Everforest Light (Gogh)',
  'Ayu Light (Gogh)',
  'dayfox',
  'dawnfox',
}

local theme_choices = {}
for _, scheme in ipairs(color_schemes) do
  local mark = ''
  if scheme == config.color_scheme then mark = ' (current)' end
  table.insert(theme_choices, { id = scheme, label = scheme .. mark })
end
table.insert(theme_choices, { id = '_reset', label = 'Reset to default' })

local brightness_choices = {
  { id = '0.03', label = 'Very Dark (0.03)' },
  { id = '0.07', label = 'Dark (0.07)' },
  { id = '0.1',  label = 'Default (0.1)' },
  { id = '0.15', label = 'Medium Dark (0.15)' },
  { id = '0.2',  label = 'Medium (0.2)' },
  { id = '0.3',  label = 'Bright (0.3)' },
  { id = '0',    label = 'No wallpaper' },
  { id = '_reset', label = 'Reset to default' },
}

-- ランチャー（F9 / Cmd+Shift+9）共通アクション
-- 選択中のエリアのプロセスを終了し、同じ場所で選んだアプリを起動する。
local launcher_action = act.InputSelector {
  title = '  Launch App (選択中のエリア)',
  choices = launcher_choices,
  action = wezterm.action_callback(function(window, pane, id, label)
    if not id then return end
    -- new_tab = true の項目（VPS）は新しいタブで開き、選択中のエリアには触れない（2026-12-28）
    if launcher_new_tab[id] then
      window:perform_action(spawn_in_new_tab(launcher_cmds[id]), pane)
      return
    end
    pane:send_text('\x03\x03\r')
    local cmd = launcher_cmds[id]
    if cmd and cmd ~= '' then
      pane:send_text(cmd .. '\r')
    end
  end),
}

-- Hermes（C:\claude\hermes の自作エージェント）: 新しいウィンドウ（タブではない）で開き、依頼を1件ずつ受ける形で起動する。
-- 2026-12-17 田村さん決定: Windows は F10、Mac は F10 と Cmd+Shift+0。F9 のメニューはそのまま。
-- 2026-12-18 田村さん依頼: F9 メニューにも Hermes を追加。F9 から選んだときはほかの項目と同じく選択中のエリアで起動し、別ウィンドウで開くのはこのキーだけ。
-- 終わったあともウィンドウを残す（Windows は -NoExit、Mac はシェルを開く）。起動できなかったときのエラーを読めるようにするため。
-- キーは hl.ps1 / hl.sh が Doppler から受け取る（このファイルには書かない）。
local hermes_dir = is_windows and 'C:\\claude\\hermes' or (wezterm.home_dir .. '/claude/hermes')
local hermes_action = act.SpawnCommandInNewWindow {
  args = is_windows
    and { 'powershell.exe', '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', hermes_dir .. '\\hl.ps1' }
    or { '/bin/bash', '-lc', mac_path_prefix .. '"' .. hermes_dir .. '/hl.sh"; exec "$SHELL" -l' },
  cwd = hermes_dir,
}

-- キーバインド
config.keys = {
  -- Alt+Enter をターミナルに渡す（Claude Codeの改行用）
  { key = 'Enter', mods = 'ALT', action = act.SendKey { key = 'Enter', mods = 'ALT' } },
  { key = 'd', mods = 'CTRL|SHIFT', action = act.SplitHorizontal { domain = 'CurrentPaneDomain' } },
  { key = 'e', mods = 'CTRL|SHIFT', action = act.SplitVertical { domain = 'CurrentPaneDomain' } },
  { key = 'h', mods = 'CTRL', action = act.ActivatePaneDirection 'Left' },
  { key = 'l', mods = 'CTRL', action = act.ActivatePaneDirection 'Right' },
  { key = 'k', mods = 'CTRL', action = act.ActivatePaneDirection 'Up' },
  { key = 'j', mods = 'CTRL', action = act.ActivatePaneDirection 'Down' },
  { key = 'w', mods = 'CTRL|SHIFT', action = act.CloseCurrentPane { confirm = true } },
  -- Pane zoom: 現在ペインを一時最大化⇔もう一度で復帰 (Ctrl+Shift+Z)
  { key = 'z', mods = 'CTRL|SHIFT', action = act.TogglePaneZoomState },
  -- Herdr AI Hub: 同じdefaultセッションを専用WezTermウィンドウで開く。
  -- サーバー側のペイン実体は共有されるため、1枚目のタブの Herdr と別窓の双方から確認できる。
  -- （作業用タブの隣に Herdr を並べて見たいときに使う）
  { key = 'h', mods = 'CTRL|SHIFT', action = act.SpawnCommandInNewWindow {
    args = is_windows and { herdr_exe }
      or { '/bin/bash', '-c', mac_path_prefix .. 'exec "' .. herdr_exe .. '"' },
    cwd = is_windows and 'C:\\claude' or (wezterm.home_dir .. '/claude'),
  } },
  -- Pane repair: ローカルLLM(lms chat等)終了後にConPTYの表示がズレて
  -- 上下ペインが繋がって見える現象向けの復旧ショートカット。
  -- ズームON→OFFを瞬時に往復させ、ペイン境界の再計算・再描画を強制する (Ctrl+Shift+R)
  { key = 'r', mods = 'CTRL|SHIFT', action = act.Multiple { act.TogglePaneZoomState, act.TogglePaneZoomState } },
  -- Pane select: 番号オーバーレイでペインへジャンプ (F8)
  -- ※表示される番号は WezTerm 側の分割順（Herdr 内のペインは対象外）。
  { key = 'F8', mods = 'NONE', action = act.PaneSelect { alphabet = '1234567890', mode = 'Activate' } },
  -- Quick launch: lazygit / Todoist を 新しいタブで起動（F9 は選択中のエリアで起動） (Ctrl+Shift+G / Ctrl+Shift+S)
  -- 旧方式（2026-09-24 まで）は現在ペインへ文字列を送っており、Herdr 表示中は
  -- フォーカス中のエージェントへの入力になってしまうため変更した。
  { key = 'g', mods = 'CTRL|SHIFT', action = spawn_in_new_tab(launcher_cmds['lazygit']) },
  { key = 's', mods = 'CTRL|SHIFT', action = spawn_in_new_tab(launcher_cmds['dashboard']) },
  -- Theme picker: カラースキーム一時切り替え
  -- Win: Ctrl+Shift+F1 / Mac: Cmd+Shift+T (macOS が F1〜F4 を奪うため)
  { key = is_windows and 'F1' or 't', mods = is_windows and 'CTRL|SHIFT' or 'CMD|SHIFT',
    action = act.InputSelector {
      title = 'Color Scheme (session only)',
      choices = theme_choices,
      action = wezterm.action_callback(function(win, _, id)
        if not id then return end
        local o = win:get_config_overrides() or {}
        if id == '_reset' then
          o.color_scheme = nil
          o.background = nil
        else
          o.color_scheme = id
          local lt = light_themes[id]
          if lt then
            -- ライトテーマ: テーマ別の壁紙brightness＋背景opacity
            local f = wallpaper_file
            if o.background and o.background[1] and o.background[1].source then
              f = o.background[1].source.File or f
            end
            if lt.paper_overlay then
              o.background = coast_background(f)
              o.window_background_opacity = 1.0
            else
              o.background = { { source = { File = f }, hsb = { brightness = lt.brightness }, opacity = 0.9, horizontal_align = 'Center', vertical_align = 'Middle', repeat_x = 'NoRepeat', repeat_y = 'NoRepeat' } }
              o.window_background_opacity = lt.opacity
            end
          else
            -- Windowsの既定は紙色なので、暗色テーマには暗い写真を明示する。
            o.background = is_windows and { {
              source = { File = wallpaper_file }, hsb = { brightness = 0.1 },
              opacity = 1.0, horizontal_align = 'Center', vertical_align = 'Middle',
              repeat_x = 'NoRepeat', repeat_y = 'NoRepeat',
            } } or nil
            o.window_background_opacity = nil
          end
        end
        win:set_config_overrides(o)
      end),
    },
  },
  -- Background picker: 壁紙の明るさ一時変更
  -- Win: Ctrl+Shift+F2 / Mac: Cmd+Shift+B
  { key = is_windows and 'F2' or 'b', mods = is_windows and 'CTRL|SHIFT' or 'CMD|SHIFT',
    action = act.InputSelector {
      title = 'Wallpaper Brightness (session only)',
      choices = brightness_choices,
      action = wezterm.action_callback(function(win, _, id)
        if not id then return end
        local o = win:get_config_overrides() or {}
        if id == '_reset' then
          o.background = nil
        elseif id == '0' then
          o.background = {}
        else
          local f = wallpaper_file
          if o.background and o.background[1] and o.background[1].source then
            f = o.background[1].source.File or f
          end
          o.background = { { source = { File = f }, hsb = { brightness = tonumber(id) }, opacity = 0.9, horizontal_align = 'Center', vertical_align = 'Middle', repeat_x = 'NoRepeat', repeat_y = 'NoRepeat' } }
        end
        win:set_config_overrides(o)
      end),
    },
  },
  -- Wallpaper picker: 壁紙画像の切り替え
  -- メニューを開くたびにフォルダをスキャンする
  -- Win: Ctrl+Shift+F3 (セッション限り) / Mac: Cmd+Shift+I (状態ファイルに保存して次回起動時も復元)
  { key = is_windows and 'F3' or 'i', mods = is_windows and 'CTRL|SHIFT' or 'CMD|SHIFT',
    action = wezterm.action_callback(function(win, pane)
      local choices = {
        { id = '_none', label = 'No wallpaper' },
        { id = '_reset', label = 'Reset to default' },
      }
      pcall(function()
        for _, ext in ipairs({ '*.jpg', '*.jpeg', '*.png', '*.gif', '*.webp' }) do
          for _, path in ipairs(wezterm.glob(wallpaper_dir .. ext)) do
            local name = path:match('[/\\]([^/\\]+)$') or path
            table.insert(choices, 1, { id = path, label = name })
          end
        end
      end)
      win:perform_action(
        act.InputSelector {
          title = is_windows and 'Wallpaper Image (session only)' or 'Wallpaper Image (persisted)',
          choices = choices,
          action = wezterm.action_callback(function(win2, _, id)
            if not id then return end
            if is_windows then
              -- Win: 従来通り override で一時変更
              local o = win2:get_config_overrides() or {}
              if id == '_reset' then
                o.background = nil
              elseif id == '_none' then
                o.background = {}
              else
                local b = 0.1
                if o.background and o.background[1] and o.background[1].hsb then
                  b = o.background[1].hsb.brightness
                end
                o.background = { { source = { File = id }, hsb = { brightness = b }, opacity = 0.9, horizontal_align = 'Center', vertical_align = 'Middle', repeat_x = 'NoRepeat', repeat_y = 'NoRepeat' } }
              end
              win2:set_config_overrides(o)
            else
              -- Mac: 状態ファイルに保存 → 壁紙系overrideを解除 → reload で即反映
              if id == '_reset' then
                write_wallpaper_state('')
              else
                write_wallpaper_state(id)
              end
              local o = win2:get_config_overrides() or {}
              o.background = nil
              win2:set_config_overrides(o)
              wezterm.reload_configuration()
            end
          end),
        },
        pane
      )
    end),
  },
  -- Profile switcher: テーマ+壁紙セット切り替え
  -- Win: Ctrl+Shift+F4 / Mac: Cmd+Shift+P
  { key = is_windows and 'F4' or 'p', mods = is_windows and 'CTRL|SHIFT' or 'CMD|SHIFT',
    action = act.InputSelector {
      title = '  Profile (テーマ+壁紙セット)',
      choices = (function()
        local c = {}
        for _, p in ipairs(profiles) do
          table.insert(c, { id = p.id, label = p.label })
        end
        table.insert(c, { id = '_reset', label = '↩ Reset to default' })
        return c
      end)(),
      action = wezterm.action_callback(function(win, _, id)
        if not id then return end
        if id == '_reset' then
          local o = win:get_config_overrides() or {}
          o.color_scheme = nil
          o.background = nil
          o.window_background_opacity = nil
          win:set_config_overrides(o)
          return
        end
        for _, p in ipairs(profiles) do
          if p.id == id then
            apply_profile(win, p)
            return
          end
        end
      end),
    },
  },
  -- Herdr workspace switch: Ctrl+Shift+1〜6 で Herdr のワークスペース w1〜w6 を切替（Win/Mac 共通）
  -- 番号は herdr の作成順に対応する。
  -- 常駐は w1（デフォルト）だけ（Windows は 2026-11-17、Mac は 2026-11-21 に再編）。2〜6 は、Herdr 側で
  -- ワークスペースを手動で追加したときだけ効く（存在しない番号は何も起きない）。
  -- ※ WezTerm 標準の「Ctrl+Shift+数字でタブ切替」を上書きしている。タブ移動は Ctrl+Tab / Ctrl+Shift+Tab を使う。
  { key = '1', mods = 'CTRL|SHIFT', action = wezterm.action_callback(function()
    wezterm.background_child_process { herdr_exe, 'workspace', 'focus', 'w1' }
  end) },
  { key = '2', mods = 'CTRL|SHIFT', action = wezterm.action_callback(function()
    wezterm.background_child_process { herdr_exe, 'workspace', 'focus', 'w2' }
  end) },
  { key = '3', mods = 'CTRL|SHIFT', action = wezterm.action_callback(function()
    wezterm.background_child_process { herdr_exe, 'workspace', 'focus', 'w3' }
  end) },
  { key = '4', mods = 'CTRL|SHIFT', action = wezterm.action_callback(function()
    wezterm.background_child_process { herdr_exe, 'workspace', 'focus', 'w4' }
  end) },
  { key = '5', mods = 'CTRL|SHIFT', action = wezterm.action_callback(function()
    wezterm.background_child_process { herdr_exe, 'workspace', 'focus', 'w5' }
  end) },
  { key = '6', mods = 'CTRL|SHIFT', action = wezterm.action_callback(function()
    wezterm.background_child_process { herdr_exe, 'workspace', 'focus', 'w6' }
  end) },
  -- Launcher menu: アプリ切り替え
  -- Win/Mac とも F9。Mac では Mission Control 等に F9 を奪われやすいので
  -- Cmd+Shift+9 も同じメニューに割り当てる（テーマ系の Mac 代替と同じ方針）。
  { key = 'F9', mods = 'NONE', action = launcher_action },
  { key = '9', mods = 'CMD|SHIFT', action = launcher_action },
  -- Hermes を新しいウィンドウで開く（上の hermes_action）
  { key = 'F10', mods = 'NONE', action = hermes_action },
}
-- Mac は F10 が OS に取られることがあるので Cmd+Shift+0 でも開く（Windows には割り当てない）
if not is_windows then
  table.insert(config.keys, { key = '0', mods = 'CMD|SHIFT', action = hermes_action })
end

-- ===== AI トークン残量ステータスライン =====
-- 右側に Claude(個/社) のプラン枠使用率（ccusage 近似）と
-- Codex(5h/週) の使用率を表示する。
-- ai_usage.ps1 が $TEMP\wez_ai_status.txt（1行目=UNIX秒, 2行目=本文）を書き、
-- ここではそれを読むだけ（同期 run_child_process はUIが固まるため廃止。2026-07-13）。
-- ファイルが古い（120秒超）ときに background_child_process で ai_usage.ps1 を非同期起動し、次回に備える。
-- 現在の更新元はこの処理だけ（2026-09-24 調査）。旧構成では⑤ペインの ai_usage_pane.ps1（30秒周期）も
-- 更新していたが、今はどこからも起動されていない。
if is_windows then
  local ai_status = ''
  local ai_read_last = 0
  local ai_spawn_last = 0
  local AI_READ_INTERVAL = 10   -- ファイル読み取りの間引き（秒）
  local AI_STALE = 120          -- これより古ければ refresh を非同期起動（秒）
  local temp_dir = os.getenv('TEMP')
  local ai_status_path = temp_dir and (temp_dir .. '\\wez_ai_status.txt') or nil
  wezterm.on('update-status', function(window, pane)
    if not ai_status_path then return end
    local now = os.time()
    if (now - ai_read_last) >= AI_READ_INTERVAL then
      ai_read_last = now
      local ts = nil
      local f = io.open(ai_status_path, 'r')
      if f then
        ts = tonumber(f:read('*l') or '')
        local line = f:read('*l')
        f:close()
        if line and line ~= '' then
          ai_status = line
        end
      end
      -- 古い/無いときだけ非同期で更新起動（多重起動は60秒間隔で抑止）
      if (not ts or (now - ts) > AI_STALE) and (now - ai_spawn_last) >= 60 then
        ai_spawn_last = now
        wezterm.background_child_process({
          'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass',
          '-File', wezterm.home_dir .. '\\dotfiles\\wezterm\\ai_usage.ps1',
        })
      end
    end
    if ai_status ~= '' then
      window:set_right_status(wezterm.format {
        { Foreground = { Color = '#7aa2f7' } },
        { Text = ' ' .. ai_status .. ' ' },
      })
    end
  end)
end

-- 明るい配色の試用中に残ったウィンドウ単位の上書きを、一度だけ解除する。
-- 以後の手動プロファイル選択は維持し、稼働中のAIプロセスには触れない。
wezterm.on('window-config-reloaded', function(window)
  if not is_windows then return end
  local key = 'golden_hour_default_20261026_' .. tostring(window:window_id())
  if wezterm.GLOBAL[key] then return end
  wezterm.GLOBAL[key] = true
  local o = window:get_config_overrides() or {}
  if o.color_scheme == 'Claude Coast' then
    o.color_scheme = nil
    o.background = nil
    o.window_background_opacity = nil
    window:set_config_overrides(o)
  end
end)

-- Grok Bot 専用ウィンドウの壁紙（2026-12-10）
-- タブ名が "Grok Bot" のタブを含むウィンドウ、または操作中ペインのユーザー変数
-- WEZTERM_PROFILE=grokbot を検出したら、プロファイル 'grokbot' をそのウィンドウにだけ一度適用する。
-- apply_profile は set_config_overrides のみ（wallpaper_state は書かない）ので、他のウィンドウには影響しない。
-- 呼び出し例（ペインに入力せず）: wezterm cli spawn --new-window → wezterm cli set-tab-title --pane-id <id> "Grok Bot"
-- 後から手動で別プロファイルを選べば、そのウィンドウはそちらが優先される（再適用しない）。
wezterm.on('update-status', function(window, pane)
  if not is_windows then return end
  -- 2026-12-17: 適用先を 'teal' に変更。キー名も変えて、旧壁紙を適用済みのウィンドウにも一度だけ当て直す。
  local key = 'teal_profile_20261217_' .. tostring(window:window_id())
  if wezterm.GLOBAL[key] then return end
  local hit = false
  local mw = window:mux_window()
  if mw then
    for _, tab in ipairs(mw:tabs()) do
      if tab:get_title() == 'Grok Bot' then hit = true break end
    end
  end
  if not hit and pane then
    local ok, vars = pcall(function() return pane:get_user_vars() end)
    if ok and vars and vars.WEZTERM_PROFILE == 'grokbot' then hit = true end
  end
  if not hit then return end
  wezterm.GLOBAL[key] = true
  for _, p in ipairs(profiles) do
    if p.id == 'teal' then
      apply_profile(window, p)
      return
    end
  end
end)

return config
