# claude-api-worker

Claude Maxプランに付く月次APIクレジットを、`claude -p` のワーカー実行で使うためのラッパー。
APIキーの値はこのフォルダにもGitにも置かない。

## 仕組み

- Windows専用（pwsh と Doppler CLI が前提）。
- 起動口は `claude-api`。PowerShell・cmdからは `~/.local/bin/claude-api.cmd`、bash（Git Bash）からは同じフォルダの拡張子なしの `claude-api` が呼ばれる。どちらも、このフォルダの `claude-api.ps1` を呼ぶだけの短いファイルで、元は `bin/` にある。WezTermの既定のシェル（powershell.exe）、pwsh、Git Bashから呼べることを確認済み（2026-12-01）。
- 設定フォルダは `~/.claude-api`（`CLAUDE_CONFIG_DIR`）。サブスク用の `.claude` / `.claude-personal` / `.claude-work*` は使わない。
- APIキーは Doppler の `loop-reception` / `prd` / `ANTHROPIC_API_KEY` から `doppler run --only-secrets` で取り出し、claude の子プロセスにだけ渡す。同じconfigの他のシークレットは渡さない。シェル全体の環境変数には入らない。
- キーは、Maxの月次クレジットが付与されるOrganizationの、ワーカー用workspaceで発行したもの（月次のspend limitは$90）。ダッシュボード用のキーとは分けている。
- 起動前に、サブスク側の認証（`CLAUDE_CODE_OAUTH_TOKEN` など）と、呼び出し元のClaude Codeセッションから引き継いだ環境変数を外す。
- 常に `-p` で実行する。対話モードはクレジットの対象外なので、このラッパーでは起動しない。

## 導入（新しいWindows端末）

`~/.local/bin` はPATHに入っている前提。シンボリックリンクは管理者権限が要るため、起動口はコピーで置く。
`bin/` の起動口を変えたときは、同じコピーをやり直す。

```powershell
Copy-Item "$HOME\dotfiles\claude-api-worker\bin\claude-api*" "$HOME\.local\bin\"
claude-api --auth-status   # authMethod が api_key になっていれば導入完了
```

## 呼び出し方

```powershell
# 既定（Sonnet）で実行する
claude-api "README.md を3行で要約して"

# 長いプロンプトや記号を含むプロンプトは標準入力で渡す（cmd経由の引用崩れを避ける）
Get-Content task.md -Raw | claude-api

# モデルを上書きする（引数が優先。次に環境変数）
claude-api --model opus "..."
$env:CLAUDE_API_WORKER_MODEL = 'haiku'; claude-api "..."

# claude -p のオプションはそのまま渡せる
claude-api --output-format json --max-budget-usd 0.50 "..."

# この経路の認証状態だけを確認する
claude-api --auth-status
```

Herdr / WezTerm のワーカー枠では、ペインで `claude-api ...` を実行する。

### WezTerm の F9 メニュー（Windows）

F9 →「claude -p (APIクレジット)」で、選択中のエリアに入力ループ（`claude-api-repl.ps1`）が起動する。作業フォルダは `C:\claude`。

- 起動時に番号でモデルを選ぶ（1=sonnet、2=opus、3=haiku、4=fable（Fable 5.2、`claude-fable-5-2`。料金はSonnetの4倍）。Enterだけなら sonnet）
- Enter で送信、Shift+Enter または Alt+Enter で改行。複数行の貼り付けは Ctrl+V。↑ / ↓ で過去の入力を呼び出す（履歴は `~/.claude-api/repl-history.txt`）
- 返答は書いている途中から順に表示する。ファイルを読む・検索するなどの作業は「⎿ Read: ファイル名」のように1行で出す。最後にその回の費用と画面の合計を出す
- 既定で前のやり取りを引き継ぐ（この画面のセッションIDを `--resume` で渡すので、別のペインの会話とは混ざらない）。`/new` で新しい会話を始める
- `/model` で選択画面をもう一度出す。`/model opus` のように名前やモデルIDを直接指定してもよい
- `/exit` または入力中の Ctrl+C で終了する。この画面での合計費用を表示する
- `-p` の初期設定のままなので、ファイルの編集やコマンドの実行は許可されない（読む・検索するは可）

対話型の Claude Code を API キーで起動する項目は作らない。クレジットの対象外になるため。
IDE拡張・デスクトップアプリ・GitHub Action からは呼ばない。これらの経路では、`-p` を付けてもClaude Codeの利用として扱われるため。

## 注意

- クレジットを使い切ると、`Credit balance too low` で止まる。そのOrganizationには購入済みクレジットを入れず、自動チャージも有効にしない。こうしておけば追加の課金は起きない。
- APIキーを差し替えるときは、Dopplerの値だけを更新する。ラッパーを変更する必要はない。
- 毎月のクレジットは請求サイクルごとに失効し、翌月へ繰り越せない。
