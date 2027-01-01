# YguangbxiuCli

[![License](https://img.shields.io/github/license/yguangbxiu/yguangbxiu-cli?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/yguangbxiu/yguangbxiu-cli?style=flat-square)](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-007AFF?style=flat-square)](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)
> *AI コーディングのためのミニマルでモダンな macOS ターミナル。*

🇯🇵 日本語  ·  🇬🇧 [English](README.md)  ·  🇨🇳 [中文](README_CN.md)

[![YguangbxiuCli · インタラクティブプレビュー](img/preview-hero-dark.png)](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html)

*上の画像は最新のインタラクティブ原型のプレビューです。クリックするとブラウザでサイドバーの回路モーション、深浅テーマ、承認フローをそのまま試せます。*

AI コーディングのために作られた、ミニマルでモダンな macOS ターミナルです。サイドバーがすべてのプロジェクトとタスクを並べ —— `⌘F` でその場で検索でき、`⌘` を押し続けると `⌘1…⌘9` の行番号が現れます。水平 / 垂直の split pane、ワンクリックで agent を起動、各タスクの状態は行頭の 1 つのマークに表れ、未読の結果や待ちの作業は回路風の線を流れて伝わります。pane 下部では Git・Node・Python など作業環境の状態が一目で確認でき、アプリ内で自動更新されます。オープンソース、MIT ライセンス。アカウント不要、テレメトリなし、アプリの状態は端末内にのみ保存。GPU レンダリングは [libghostty](https://github.com/ghostty-org/ghostty) ベース。

> **このリポジトリについて。** YguangbxiuCli は [kooky](https://github.com/iAmCorey/kooky)（MIT）のダウンストリームフォークです。上流の著作権表示とすべてのサードパーティ表示は [LICENSE](LICENSE) と [NOTICE.md](NOTICE.md) に保持しています。これはライセンスの条件であり、任意の配慮ではありません。

**[最新版をダウンロード](https://github.com/yguangbxiu/yguangbxiu-cli/releases/latest)**  ·  [変更履歴](CHANGELOG.md)  ·  [最新のインタラクティブ原型を試す](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html)

---

## アプリアイコン

![YguangbxiuCli アプリアイコン](branding/icons/icon-128.png)

*プロンプトと、ひらめきのひと粒。*

深いネイビーのプレートに、アイボリーの `>` と短いアンダースコア（ターミナル）、琥珀色の四芒星（ひらめき）。**ターミナルエージェント + インスピレーション創造**を、ひとつのマークに。ベクター原版: [branding/AppIcon.svg](branding/AppIcon.svg)

## インタラクティブプレビュー

インストールする前に、画面と操作をそのまま確認できます。最新の [サイドバー回路モーション原型](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html) は自己完結型 HTML で、ブラウザで直接動きます（GitHub の README は JavaScript を実行しないため、リンク先でインタラクティブなページが開きます）：

| ダークテーマ | ライトテーマ |
| :---: | :---: |
| ![ダークテーマのプレビュー](img/preview-hero-dark.png) | ![ライトテーマのプレビュー](img/preview-hero-light.png) |

**30 秒で掴む使い方**（インタラクティブ原型で）：

1. 右上の **浅色主题** をクリックしてダーク / ライトを切り替えます。
2. **模拟后台跑完** / **触发新待批准** を押すと、未読結果や承認待ちがタスクの線に沿って流れます。**下一个待处理** で順に移動します。
3. **粒子流动** / **任务扫描** で演出スタイルを選び、**完整动效 / 省电静态** で性能モードを切り替えます。
4. 琥珀色の「待批准」カプセルがある行をクリックすると、右側に承認カードが開きます。

> プレビュー画像は最新のインタラクティブ原型から生成し、現在のビジュアル言語と操作設計を示すものです。リリース版の細部とは異なる場合があります。

## 機能

| ひと目でわかるポイント | 操作 |
| --- | --- |
| サイドバーのタスクツリー：项目 / 会话、状態マーク、回路モーション | `⌘F` で検索、`⌘` 長押しで `⌘1…⌘9` |
| フォルダとウィンドウをまたぐタスク切替：スイッチャー / 前回 / 対応が必要な次 | `⌥⌘P` / `⌥⌘` / `⌥⌘N` |
| split pane、複数ウィンドウ、tab のドラッグ移動 | `⌘D` / `⌘⇧D` で分割、`⌘⇧E` で pane を最大化 |
| 15 種の内蔵 AI agent + カスタム agent、再起動を跨いで再開 | `+` メニューで起動、履歴ページで再開 |
| Git worktree、SSH workspace、作業環境のリアルタイム表示 | 右クリック → Create Worktree…、File → New SSH Workspace… |
| Quick Open、保存済みコマンド、ファイル / Git パネル、Prompt composer | `⌘P` / `⌘⇧P` / `⌃⌘E` / `⌘⇧G` / `⌘⇧L` |
| ローカルファースト、MIT ライセンス、libghostty GPU レンダリング | アカウント不要、テレメトリなし、アプリ内更新 |

**サイドバー：プロジェクトとセッション。** 同じタスクを 2 通りに見る場所です。**プロジェクト**は所属フォルダでまとめ —— 已置顶（ピン留め）が先、その後に全プロジェクト、worktree は元リポジトリの下にネストし、終わったものは各フォルダの「已归档」に畳まれます。**セッション**は全プロジェクトをまたぐフラットな一覧で、「どこにあるか」ではなく「最近どれが動いたか」を見たいときに。各行の行頭にはマークが 1 つだけ：グリフが*誰*が走っているか、その外側のリングが*何をしているか*を表します。ヘッダー下の 4 つのアンダーラインタブが一覧を 全部 / 待处理 / 未读 / 运行 に絞ります。フォルダーの順序はドラッグで決められ、タスクの実行状況で並び替わることはありません。ソートボタンはフォルダー内のタスクとセッション一覧の順序だけを変更します。文字サイズは設定項目 (10–20、既定 16) で、サイドバーだけに効きます —— 2 つの列は読む距離が違うからです。`⌘⌃S` でサイドバーを畳め、右端をドラッグして広げられ、幅はウィンドウごとに記憶されます。

**フォルダの ＋ ホイール。** サイドバーのフォルダ行の右端にある `＋` を押すと、そのボタンを中心に不透明なダイヤルが開きます。12 時の位置は Terminal で固定、時計回りに `＋` メニューで起動可能なすべてのエージェントが並びます（ユーザー設定の順、そのフォルダで未起動のものも含む）。隣り合うアイコンは薄い弧でつながり、扇形・目盛り・軌道線はありません。ホバーするとアイコンだけが外へ飛び出して光り、中央に名前とコマンドが表示されます。リングは最大 5 枠：エージェントが 4 つまでならそのまま並び、それを超えると Terminal・更多（右上の 2 枠目）・先頭 3 つのエージェントになり、残りは右側の「更多」リストへ（スクロール可、行をクリックで作成、`Esc` / `←` でホイールに戻る）。`Esc` か外側クリックでキャンセル、数字キー `1–5` で直接選択できます。

**タスクをまとめて集めて一気に処理。** ヘッダーの一括選択ボタンで一覧が選択モードに入り、フィルタ chip が「已选 N / 归档 / 删除 / 全选 / 反选 / 取消」に変わります。各行は先頭の開閉シェブロンがチェックボックスに変わり (そのスロットは元から確保されているのでタイトルは動きません)、行のどこをクリックしても切り替わり、⇧ クリックでアンカーから範囲選択、行をまたいでドラッグすると選択帯が描かれます。選択はプロジェクトをまたげ、フォルダ見出しには 全选 / 半选 と ✓N バッジが出ます。アーカイブは従来どおり「已归档」の記録を残し、削除は 1 回だけ確認して何個が実行中かを明示します。

**サイドバーを検索 (⌘F / ⌘⇧F)。** キーボードがサイドバーにあるとき (行か入力欄をクリックした直後)、`⌘F` は今いるフォルダを検索します：そのタスクとサイドタスク、入力欄の下に「仅：<フォルダ>」chip が出て、その中の「搜索全部」で全フォルダに広がります。ターミナルにキーボードがあるときは `⌘F` は元の役目 —— ターミナル自身の検索バー —— を保ち、メニューの行もタイトルを変えて間違ったほうを約束しません。`⌘⇧F` は常に全フォルダを検索します。行を一度クリックしたあとは、ショートカットなしでそのまま打つとフォルダ検索が始まります：キーは飲み込まれて入力欄に再生されるので、shell に漏れることはありません。ターミナルをクリックすればその状態は終わります。`↑↓` で結果をたどり、`Enter` でカーソル行を開き (フォルダ名だけのヒットはフォルダ自体に落ちます) 検索を抜け、`Esc` でキーワードを消し、もう一度 `Esc` で入力欄を離れます。アーカイブ済みの記録はツリーと同じく結果に出ません。

**⌘ を押し続けると、キーがどこに落ちるか見えます。** 170ms 押し続けると (⌘C を軽く叩いただけでは何も光りません) 各行が自分のショートカットを表示します。今いるフォルダの見えているタスクは `⌘1…⌘9`、フォルダは一覧自身の順に `⌥⌘1…⌥⌘9`、メニューの番号も画面と同じものです。実際に描かれている行だけが番号を持ち、「更多 N」の後ろに畳まれた行は番号もなく到達もできず、検索は両方を画面に残ったものへ絞ります。そのため `⌘1…⌘9` はタブ切り替えからタスク行へ移りました：タブは `⌃⇥` / `⌃⇧⇥` と View メニューに残ります。フォルダに ⌥⌘ を使うのは、`⌘⇧3/4/5` が macOS のスクリーンショットキーでアプリに届かないからです。

**回路モーションは、緊急度に合わせて強弱をつけます。** 各タスク行は所属プロジェクトのカードへ線で結ばれ、未読結果・承認待ち・入力待ち・実行中・失敗ごとに粒子の形、リズム、速度が異なります。タスクの掃光とフォルダ外縁の光も同じビートで動くため、リスト全体がひとつの回路のように呼吸します。設定では粒子フロー・掃光・フロー速度（緩慢 / 標準 / 快速）のスタイルを選べ、サイドバー上部には省電力の静止モードもあります。「モーションを減らす」が有効ならすべてのアニメーションは止まり、状態の色とマークはそのまま読めます。各演出の比較は[最新のインタラクティブ原型](https://htmlpreview.github.io/?https://github.com/yguangbxiu/yguangbxiu-cli/blob/main/docs/prototypes/sidebar-circuit-prototype.html)で。

![サイドバーのタスクフローと掃光／粒子演出の比較（インタラクティブ原型）](img/preview-circuit-flow.png)

![ライトテーマのサイドバー、split pane、ファイルパネル（インタラクティブ原型）](img/preview-hero-light.png)

**split pane、複数ウィンドウ、そして行き来。** 各 pane が独自の tab バーとアクティブ tab を持ち、tab バー右側の 2 つのボタンや ⌘D / ⌘⇧D で右 / 下に分割できます。tab は ⌘R、プロジェクトは ⌘⇧R で名前を変更できます。`⌘⇧N` で新しいウィンドウを開きます。tab はドラッグで並び替え、pane 間の移動、サイドバーの別のプロジェクトへの移動、別ウィンドウへの移動が可能 —— セッションが scrollback と実行中のプロセスごとまるごと移動します。アプリ再起動後も状態は復元され、開いていた全ウィンドウが、閉じたときのサイズと位置のまま復元されます。任意のフォルダを新しいプロジェクトとして開く方法：Finder からサイドバーにドロップするか、⌘O（既存フォルダを開く、新規フォルダを作成、Git リポジトリをクローン）。`⌘⇧E` でアクティブな pane を最大化、もう一度押すと元に戻ります —— 他の pane は画面外にスライドしますが、プロセスは走り続けています。

**workspace を一目で見分ける。** workspace を右クリックして色を付けられます —— 7 つのプリセット、または **Custom Tag…** で好きな色と名前を。行の左端に縦線として表示されます。同じ色をもう一度クリックすれば解除されます。タグは agent パネルにも引き継がれるので、「誰があなたを必要としているか」順に並ぶあの一覧の中で、同じプロジェクトの agent が自然に一つのまとまりとして読めます (Settings → Appearance でオフにできます)。workspace にホバーすると、タイトル・`#タグ`・動いている agent・場所が表示されます。

**ワンクリックで AI agent セッション。** `+` メニューから選ぶだけで、最初の prompt を打つ前に agent が起動します。15 個すべてが各 CLI 固有の session ID を使って YguangbxiuCli の再起動を跨いで会話を resume するので、tab を閉じて再度開いても直前の続きから再開できます。

| Agent | コマンド | ユーザー待ち | ツール pill | セッション履歴 |
| --- | --- | :---: | :---: | :---: |
| Claude Code | `claude` | ✓ | ✓ | ✓ |
| Codex | `codex` | ✓ | ✗ | ✓ |
| Gemini CLI | `gemini` | ✓ | ✗ | ✓ |
| OpenCode | `opencode` | ✓ | ✗ | ✓ |
| Amp | `amp` | ✓ | ✗ | ✗ |
| Cursor CLI | `cursor-agent` | ✓ | ✗ | ✓ |
| Copilot CLI | `copilot` | ✓ | ✗ | ✓ |
| Grok Build | `grok` | ✗ | ✗ | ✓ |
| Antigravity CLI | `agy` | ✓ | ✗ | ✗ |
| Kimi Code | `kimi` | ✓ | ✗ | ✓ |
| Pi | `pi` | ✓ | ✓ | ✓ |
| Oh My Pi | `omp` | ✓ | ✓ | ✓ |
| Reasonix | `reasonix` | ✓ | ✓ | ✓ |
| Kiro CLI | `kiro-cli` | ✗ | ✗ | ✓ |
| Droid | `droid` | ✓ | ✗ | ✓ |

**ユーザー待ち**: agent が停止して応答を必要としている時 (ツールの承認待ちを含む)、グリフの外側のリングが「待ち」の線種に切り替わります。Grok Build と Kiro CLI はこの信号を出さないため、リングは実行中と終了のみを表します。**ツール pill**: 現在実行中のツールを pane 下部のステータスバーに表示します。**セッション履歴**: 過去の会話を agent パネルの履歴ページで閲覧・再開できる agent を示します —— 下記参照。使わない agent は Settings → Agents で非表示にできます。

**自分の agent を追加。** 一覧にないものは Settings → Agents から追加できます —— 名前とコマンドを入れれば `+` メニューに並び、他の tab と同じように起動します。さらに内蔵 agent をベースに選ぶと、その agent の起動バイナリ・アイコン・アクティビティ追跡まで引き継ぎます —— サイドバーのマークは内蔵 agent の wrapper が報告しているので、コマンドだけの場合は起動はしてもリングは変わりません。どちらの場合も独自のロゴ (PNG / JPEG / SVG、64×64 推奨) をアップロードでき、tab・サイドバー・agent パネル・Quick Open のすべてに反映されます。Claude ベースのものは独自の環境変数も持てるので、ミラーや proxy のエンドポイントを shell alias ではなく本物の agent として登録できます。

**Git worktree。** 任意の git workspace を右クリック → "Create Worktree…" で新しい branch (または既存 branch の checkout) に対する worktree を作成します。worktree はサイドバーで元のリポジトリの下にネストして表示され、独自の tab + agent を持ちます —— main で何かが走っている最中でも、Claude を feature branch で並行して動かせます。コマンドラインで `git worktree add` した worktree は、同じシートの adopt モードでいつでもサイドバーに取り込めます。ディレクトリが消えたエントリは起動時に自動でクリーンアップされます。

**SSH workspace。** File → New SSH Workspace… (または ⌘P) で、リモートマシン上に「住む」workspace を作成します。以降の新しい tab・分割ペイン・再起動時に復元される tab は、すべて同じホストへ自動で再接続します。agent tab を開くと agent はリモート側で起動 —— リモート自身のシェル設定を読み込んでから始まるので、nvm などで入れたツールもきちんと見つかります。ローカルのファイルやスクリーンショットを貼り付けると、YguangbxiuCli が先にアップロードしてからリモートパスを貼り付けるため、向こうの agent が実際に開けます。同一ホストへの接続は共有され、追加の tab は即座に接続。パスワード認証のホストでも貼り付けを含めて全部使えます。

**Keep-awake(スリープ防止)。** agent が作業中に Mac が寝てしまうことはありません。トップバーの呼吸するインジケーターライトをクリックすると 3 段階を循環します:Off;Auto —— agent の作業中や SSH 接続中はスリープせず(蓋を閉じても継続、初回のみ管理者認証が必要)、作業が終わった瞬間に通常のスリープへ戻ります;Always —— 目に見える caffeinate として、切り替えるまでずっと起きたままです。YguangbxiuCli の外でスリープ設定を変えても(`sudo pmset` や他のツール)、数秒でダイヤルが双方向に追従します。

**最近使ったプロジェクト。** YguangbxiuCli は workspace を開いたフォルダを自動で記憶します —— 設定も手動追加も不要。File → Open Recent から選ぶか、⌘P でプロジェクト名を入力して Enter で再オープン:閉じたプロジェクトは「recent」エントリとして表示されます。削除済みフォルダは自動的に隠れ、worktree / SSH ディレクトリがリストに混ざることもありません。

**マウスに触れずにタスクを切り替える。** `⌥⌘P` は全フォルダ・全ウィンドウを横断する MRU タスクスイッチャーを開きます（現在のタスクが最上部、前回タスクがプリセレクト、ショートカットの再押しか Tab で選択が進み、入力はタイトル / プロジェクトで絞り込み）。`⌥⌘` は前回タスクへ直行、連押で直前の 2 タスクを往復します。`⌥⌘N` は対応が必要なタスクを優先順（応答待ち → 未読 → 失敗 → 実行中 → 空闲）で次の 1 件へ進み、静かなタスクは飛ばします。これらのアプリ全体のショートカットはすべて Settings → Keyboard Shortcuts で再割り当てできます。

**選択範囲を右クリック → "Ask <agent>"。** ターミナル内でエラー / ログ / ファイルパスを選択して右クリック、好きな agent を選ぶと、新しい tab が開いた時点で選択範囲が最初の prompt として送信済みの状態になります。⌘C / ⌘V の往復なしで "これは何？" から答えに直行。

**ターミナル出力を次のメッセージに引用 (⌘⇧C)。** エラー・ログ块・パスを選択すると、Quote / Copy のフローティングバーが上がり、取得ごとに composer 上の chip になります — それぞれ補足メモ、配信方式（インライン、900 バイト超は使い捨ての `@…` ファイル）と最終ペイロードのプレビューを携え、次の prompt と一緒に送信されます。2 範囲目のドラッグ選択もそのまま機能し、マウスを占有する全画面プログラムではカーソル上の約 30 行の引用にフォールバックします。

**クイックオープン (⌘P)。** 全ウィンドウの workspaces、tabs、agents、Terminal preset、最近使ったプロジェクトを 1 つのフローティングパネルから fuzzy 検索。文字を打って絞り込み、↑↓ で選択、Enter でジャンプまたは起動。⌘P または上部 chrome の検索 pill から呼び出せます。

**保存済みコマンド。** 何度も打ち直す行を棚に置けます — `git pull --rebase`、`pnpm dev`、長い `kubectl port-forward` など。task の右クリックメニュー、tab のメニュー、前回コマンドバーの ☆、何も見つからなかった ⌘P の入力、Settings › Saved Commands から保存できます。⌘P の先頭セクション、task 右クリックの 5 行ショートカット、そしてターミナル自身の右クリックメニュー (`保存` に対応する「取り出す」行) に現れ、`⌘⇧P` (またはサイドバー下部の terminal アイコン) でスコープ別の一覧全体を開けます。選ぶと shell の入力行に文字が入るだけで、Return は押しません。`{{branch}}` と書いておけば、選んだときに値を尋ねる小さなフォーム (候補とライブプレビュー付き) が開き、組み立てた行が入力行に置かれます。`{{branch:main}}` なら `main` を事前入力し、フォームの「値を記憶」でコマンドごとに前回の値を保存できます。ターミナルの右クリックで選択範囲からも保存でき、同じ git リポジトリの worktree 間でコマンドを共有します。設定の「書き出し… / 読み込み…」でコマンド棚を移せます。実体は Application Support の `commands.json` です。

**タスクの前回コマンドを再生 — ターミナルがbusyでも可。** task の右クリックメニューには直前に実行したコマンドが入っており、再生すると入力行に置いた所で止まるので、実行するかどうかは自分で決められます。フォアグラウンドがまだ走っている場合は「停止して再生」が候補に出ます：停止シグナルを送り、shell がプロンプトへ戻った瞬間に再生が自動実行されます — もしフォアグラウンドが止まらなかった場合、再生は実行中のプログラムに叩き込むのではなく次のプロンプトまでキューに残ります。

**ファイルパネル。** プロジェクトのファイルは中央カラムの Files / Git タブで開きます：サイドバーのフォルダヘッダーをクリックするとタスクを折りたたみ / 展開し、シェブロン右のフォルダブリックをクリックするとそのフォルダの Files タブを中央で開きます（表示中はブリックが強調され、Files でもう一度押すとターミナルに戻り、Git タブなら Files に切り替わります。`⌃⌘E` も同じ切り替えです）—— 左サイドバーは常にタスクリストです。フル表示は 3 枚のカード：幅をドラッグできるツリーカード、プレビューカード、閉じられるアウトライン列。ツリーヘッダーには全フォルダの折りたたみ / 展開、**ファイルツリーで現在のファイルを表示**（`scope`）、Show in Finder、Open in IDE、パスをコピー。検索欄はファイル名の fuzzy 一致と内容検索（最初の一致行とスニペット）、末尾の「文档」ピルで Markdown / HTML だけに絞れます。フォルダは既定ですべて折りたたまれ、検索ヒットや「表示」で祖先が展開されます。ツリーヘッダーのツリー / フラット切り替えボタン（Git 変更ツリーと共通）で、ファイル名順に並べて右側に相対パスを出すフラット表示にできます。`.gitignore` で無視されたファイルは既定で非表示で、ヘッダーの斜線入り目のボタンで表示できます。ダブルクリックで既定アプリから開き、右クリックで Finder で表示 / パスをコピー / ターミナルにパスを挿入。ファイルやフォルダをターミナルにドラッグすればエスケープ済みパスが挿入されます。変更のあるファイルには `+X −Y` 行数が付き（折りたたんだフォルダはサブツリーを合算）、ルートはプロジェクト自身のフォルダ（`worktreePath ?? rootDirectory`）でディスクの変更は自動反映。プレビューは画像、Markdown（ブロックと見出しアウトライン）、HTML（ローカル WKWebView と見出しアウトライン）、JSON（2 スペース整形と色分け）、ソース / プレーンテキストに対応：`ソースコード | プレビュー` で切り替え、`⌘S` でアトミック保存、未保存はプレビューヘッダーとツリー行に `*` が付き、ファイルを切り替えるときは 保存 / 破棄 / キャンセル を確認。512 KB 超・バイナリ・非 UTF-8 は読み取り専用です。フォルダがリポジトリのプロジェクト行には `⎇ ブランチ` マーク（未コミットありで琥珀色のドット）が付き、クリックで Git パネルへ直行します。

**Git パネル（⌘⇧G）。** 上部バーの `ファイル | Git n` セグメントでファイル表示がプロジェクトの Git ワークスペースに切り替わります。更新ボタン（`⌘R`）で status / ブランチ / diff を再取得。ブランチ行は `⎇ main → origin/main ✓` カプセルとプル / プッシュ（`✓` は同期済み、幅 344pt 未満ではアイコン + 件数のみ）。カプセルをクリックすると行の下に検索できるブランチ一覧がカード幅いっぱいに展開し、ローカル / リモート / Worktree の 3 セクションに分かれます（ローカルは展開、他は折りたたみ。検索中はすべて展開して横断フィルタ）。行クリックで切り替え、行ホバーでマージ、右クリックでリネーム / コピー / 削除 / マージ / リベース（リモート行はチェックアウト / マージ / 削除）、末尾に新規ブランチと Worktree の入口。Esc は 検索クリア → 一覧を閉じる → 確認を閉じる → ファイル表示 の順で戻る。左カードは「履歴 / 変更」の 2 タブで、既定は履歴：コミット一覧は sha、タイトル、作者、相対時刻、ref ラベル、マージノードをレーン付きグラフで表示し、全項目 / 作者のみの検索と追加読み込みに対応。コミットを選ぶと右側にそのコミットのファイル diff を表示し、SHA コピー / この位置にブランチ作成 / cherry-pick / revert ができます。変更タブは追跡済みと未追跡の変更を分けて表示し、検索で絞り込み、ファイルツリーと同じくツリー / フラットを切り替えられます。変更ツリーは既定でディレクトリの `+/-` 合計だけを表示：行をクリックで diff プレビュー、チェックでコミット対象を選択、ヘッダー全体で全フォルダ展開 / 折りたたみ（`⌘E`、先頭チェックボックスは全選択のまま）。変更カード下部のコミット欄は選択パスだけをコミット（`⌘↵`）またはコミットしてプッシュ（`⇧⌘↵`）。diff カードは `git diff HEAD` を解析（未追跡ファイルは追加として表示）し、旧 / 新行番号と追加・削除の色分けを表示します。クリーンなツリーではプル / プッシュ / 更新への入口だけの空状態カードになります。ガードレールはトリガー箇所にインラインで確認：遅れていればプルしてからプッシュ、ダーティなら stash してから切り替え / 作成、マージ / リベース衝突は自動で中止 —— 作業ツリーがコンフリクト途中で止まることはありません。

**ストレスのない入力。** テキストを選択すると、マウスを離した瞬間にクリップボードへコピーされます — ⌘C は不要で、Ghostty の設定に関わらずどのマシンでも有効です (Settings → General → Clipboard でオフにできます)。⌘ を押しながら `/path/file.swift:42` のようなローカルファイルパスをクリックすると、指定したエディタで開けます。Web リンクに使うブラウザも選択できます (Settings → General → Open With)。zsh の prompt 上のどこをクリックしても shell カーソルがそこに移動します (modifier 不要、ghostty.app と同じ操作感)。Finder からファイル / フォルダを pane にドラッグすると、エスケープ済みの絶対パスがカーソル位置に挿入されます。 ⌘ を押しながら URL(または OSC 8 ハイパーリンク)にホバーすると、クリック前にバッジが実際のリンク先を表示します。中クリックでペーストできます。Option を Alt/Meta として使いたい場合(zellij、Emacs キーバインド)は settings.json で `macos-option-as-alt`(`true` / `"left"` / `"right"`)を設定してください — 未設定なら macOS ネイティブの特殊文字入力のままです。分割表示中は `focus-follows-mouse` でポインタの下の pane にキーボードフォーカスが移り、`mouse-hide-while-typing` で入力中はカーソルが自動的に隠れます。

**クリップボードと入力の安全。** 貼り付けた瞬間に実行されかねないテキスト(bracketed-paste 保護外の複数行)は、内容プレビュー付きの確認を先に表示します — Web からコピーした罠付き `curl … | sh` が ⌘V で即実行されることはありません。リモートプログラムによる OSC 52 でのクリップボード読み取り(tmux、SSH 上の nvim)は承認が必要で、`clipboard-write = ask` は書き込みも同様に守ります。sudo / ssh のパスワード入力中は YguangbxiuCli が macOS のセキュア キーボード入力を保持し、他プロセスはキー入力を監視できません。

**Prompt composer (⌘⇧L)。** pane 下部からチャット風の入力ボックスがせり上がり、長い複数行の prompt を落ち着いて書けます —— うっかり Return で途中送信されることはありません。Return で現在の agent (または shell) に送信、Shift+Return で改行、Esc でキャンセル (下書きは保持)。⌘⇧L か pane 下部ステータスバーの compose ボタンで開きます。

**各タスクの状態は、行頭の 1 つのマークに。** サイドバーのそのマークは 2 つの問いに同時に答えます：グリフが*誰*が走っているか、外側のリングが*何をしているか* —— 作業中は回転する弧、承認待ちは破線、入力待ちは点線 (承認は 1 クリック、質問は入力が必要なので線種を分けています)、完了は実線、失敗は一段太く、まだ何も起きていなければごく淡い破線。線種と動きが色と一緒に状態を担うので、モーションを減らす設定でも、色覚が違っても読めます。あなたの応答を待っているタスクは枠線を短い破線が流れ、件数はフォルダのバッジが受け持ちます (未読が 1 件だけなら `1` は書きません —— 枠線がどの行かすでに示しているから)。直前のコマンドが非ゼロ終了すると tab とフォルダ見出しが赤くなり、ホバーで `exit N · 12.4s` が見えます。上の表でツール pill が付いている agent は、pane 下部のステータスバーに今走らせているツール (Bash / Edit / Read など) と経過時間も表示されます —— pill をクリックすればセッション全体の履歴を確認でき、失敗したツール呼び出しはすぐに赤くなります。pill は Settings → Status Bar で agent ごとに表示/非表示を切り替えられます。

**zsh・bash・fish に対応。** 手入力した agent の検出、cwd 追跡、ステータスバーの各スロット、ワンクリック agent 起動が 3 つの shell すべてで同じように動作します —— Fig / Amazon Q / kiro のような shell 補完ツールを併用していても動き続けます。

**通知。** 見ていない tab で agent がユーザー待ちになったり、そこでコマンドが失敗したりすると、YguangbxiuCli が macOS 通知を出します —— 種類ごとに Settings → Notifications でオン / オフできます。上部 chrome のベル (⇧⌘I) は、それらの通知を全ウィンドウ横断で 1 つの受信箱にまとめます —— 誰が待っているか、何が失敗したか、何が完了したか —— 未読があれば赤いドットが点きます。エントリをクリックすればその tab に直接ジャンプ、tab に切り替えればその通知は自動でクリアされます。 ターミナル内のプログラム自身も通知を出せます(OSC 9/777、`printf '\e]9;done\a'`):tab が見えていなければバナーが出て、どちらにしても受信箱に残ります。ベル(`\a`)はデフォルトで Dock のアテンションを要求し、`bell-features` でシステム音やカスタム音声も設定できます。

**Agent パネル。** 上部のトグル (左サイドバーと同じ開く / 閉じるの 2 状態) で右サイドバーを開くと、全ウィンドウの agent を一覧でき、あなたを必要とする順に並びます —— ユーザー待ち、失敗、実行中、アイドル。任意の行をクリックすればその tab に直接ジャンプできます。

**セッション履歴。** Agent パネルを 2 ページ目 (下部の時計アイコン) に切り替えると、ほとんどの内蔵 agent (上の表参照) の過去の会話を新しい順に一覧できます —— YguangbxiuCli の外で始めた会話も含まれます。タイトルやプロジェクトで検索、agent や現在のワークスペースで絞り込み (ローカルのワークスペースのみ —— SSH ワークスペースのセッションはリモート側にあります)、行をクリックすればその会話を再開: 会話の元のフォルダに新しい tab が開き、agent 自身のセッション ID でコンテキストが完全に復元されます。カスタム agent の **DSH TUI** (`dsh-tui` または `dst` を実行するコマンド) も同じページに並びます: DSH 公式のセッションストア `~/.dsh/sessions` を読み取り専用で参照し (`DSH_HOME` / `DSH_TUI_SESSION_ROOT` の上書きも有効)、外の `dsh` で始めた会話も表示され、クリックすると `dsh-tui --resume <id>` でその会話を再開します —— 別の dsh-tui が同じセッションをマウント中の場合は、同じログに二重書き込みする tab を開かず、その旨を表示します。DSH の行にマウスを重ねると文書アイコンが現れ、**会話全文をアプリ内で読み取り専用表示**できます: ユーザー / アシスタントのメッセージ (Markdown 表示)、折りたたみ可能な思考プロセス、ツール呼び出しとその引数・出力 (失敗は赤、長すぎる出力は切り詰め表示)、フッターの「Continue in DSH」ボタン。プロジェクトの未オープン・未アーカイブの DSH 履歴会話は**左側のタスク一覧に直接混ざって表示**されます: 行をクリックすると `--resume` で実際のタスクとして開き、ホバーで全文表示やアーカイブができ、アーカイブはアプリ自身の「アーカイブ済み」だけに書き込みます (DSH のデータは変更せず、DSH 側でも引き続き表示されます)。アーカイブから復元すると DSH タスクとして再び開きます。これらの履歴行は通常のタスクカードと同じレイアウト (左側のステータスリング枠、右端の時刻列、2 行目のブランドアイコン + agent 名) で、サイドバーの「直近 N 日」ウィンドウにも従うため、古いものは「以前の記録を表示」にまとめられます。フォルダの表示件数上限 (既定 5 件) にもカウントされ、ライブタスクが先に枠を取り、残りは「他 N 件のタスク」に折りたたまれます。

**セッション情報。** Agent パネルの 3 ページ目 (下部の ⓘ アイコン) はアクティブな tab のインスペクタです: workspace・ディレクトリ・リモートホスト・git branch / リポジトリ / diff・Python venv・Node バージョン・proxy に加え、CPU・メモリ・listen 中のポートを示すライブなプロセスツリー、直前に完了したコマンドとその終了コード・所要時間 (zsh/fish)、ターミナルタイトルまで確認できます。見るだけではありません: フィールドにホバーして完全な値をワンクリックでコピー、ポートをクリックしてブラウザで開く、プロセスを右クリックして PID のコピーや終了ができ、ローカルセッションで失敗したコマンドには **Ask AI** ボタンが現れて、コマンド・終了コード・ディレクトリをそのまま agent の新しい tab に渡します。折りたたみ状態は再起動後も保持され、作業に合わせてリアルタイムに更新されます。コマンドラインはメモリ内にのみ保持され、ディスクには書き込まれません。

**メニューバーの Agent 一覧。** macOS のメニューバーに任意で YguangbxiuCli アイテムを表示でき、未読の結果があるときだけその件数が付きます。開くとワンクリックですべて既読にでき、「未読」「すべて」の 2 つのタブを並列で切り替えられ（既定では直近 7 日間にアクティブだったタスクのみ、各既定 5 件、残りは「その他」へ）、プロジェクトパスを確認して直接ジャンプできるほか、Open YguangbxiuCli、Settings、Keep Awake の 3 段階切り替え、Quit も利用できます。表示対象の期間はポップオーバー下部または Settings → General → `Task window` で変更でき、Settings → General → `show-in-menu-bar` で表示を切り替えられます。

**スケジュールタスク。** タイトルの時計ピルは次回実行時刻を常時表示し、実行失敗や未実行があると赤 / アンバーと未処理件数に変わり、クリックで例外優先パネル（再試行・ルール編集・今回を無視、最近の実行と今後の予定）を開きます。フォルダの右クリックメニューまたは Settings → Scheduled Tasks から、毎日 / 毎週 / 1 回・タイムゾーン指定、対象はフォルダ内の新規タスクまたは既存タスクへの注入、内容は `{{date}}` / `{{time}}` などの変数とキートークンに対応。既定は「入力のみ」で、自動送信は明示的な確認が必要で高リスクコマンドは拒否されます。ルールは `scheduled-tasks.json` に保存され、指定時刻に launchd（アプリ内タイマーがフォールバック）で実行され、すべての実行が「実行履歴」ウィンドウに記録されます。

**エディタやターミナルで開く。** 上部 chrome の分割ボタンが、現在の tab のディレクトリを別のアプリに渡します。アイコンをクリックすると直前に使ったアプリで再度開き、シェブロンをクリックすると Mac にインストール済みの対応アプリから選べます: VS Code · Cursor · Windsurf · Zed · Sublime Text · Antigravity · Trae · Kiro · Xcode · IntelliJ IDEA · PyCharm · WebStorm · Terminal · iTerm · Ghostty · Warp · Finder。Settings → Open in で並べ替えや非表示ができます。

**作業環境の状態が一目で見える。** pane 下部のステータスバーに Git リポジトリ + branch + diff (`N files +X −Y`)、Python venv、Node バージョン、有効中の proxy (`https_proxy` / `http_proxy` / `all_proxy`)、そしてリモートに SSH したときのログイン先 `user@host` (Settings → General で有効化) を表示。agent の Bash ツールや別ターミナルで branch を切り替えても自動で更新されます。Node バージョンや Git branch の pill をクリックすればコマンドを打たずに切り替え可能、リポジトリの pill をクリックすると GitHub (GitLab / Bitbucket も対応) で開く・URL のコピー・Finder で表示ができ、proxy pill をクリックすると完全な `name=value` を表示してコピーできます。

**SwiftUI ネイティブ、ミニマルな chrome。** Onest + JetBrains Mono。カスタム About パネル、ショートカットヒント付きのネイティブメニュー、日本語 IME を完全サポート。

**Light + Dark のペアテーマ。** Light 用と Dark 用の terminal 配色をそれぞれ選び、System / Light / Dark の外観モードは別に設定できます。System は macOS の変更にリアルタイムで追従し、terminal とウィンドウ全体を同時に切り替えます。50 種類以上の組み込み配色には **Eye Care（護眼）** グループとして日間 5 種（Paper Moon / Morning Mist / Celadon / Solarized Dawn / Rosé Dawn）と夜間 5 種（Ember / Nord / Rosé Pine / Everforest / Kanagawa）があり、純白・純黒を避けた地色と中程度の本文コントラストを terminal とウィンドウ全体で共有します。ほかに **Ghostty Dark**、Ayu、Catppuccin、Everforest、GitHub、Gruvbox、Material、Night Owl、Nord、Rosé Pine、Codex Desktop でも使われているオープンソーステーマが含まれます。`~/.config/ghostty/themes` のカスタムテーマは背景色に応じて Light または Dark の picker に自動表示されます。組み込みテーマの設定値には `ygbx:` 名前空間を使うため、同名の Ghostty カスタムテーマもアップグレード後にそのまま維持されます。以前の Default の挙動も維持され、テーマを選んだことがない場合は Appearance を変更するまで Ghostty の設定を引き継ぎます。 ターミナル内のプログラムが「背景は暗い?」と問い合わせると(nvim の background 自動検出、delta)、現在の YguangbxiuCli テーマに基づく答えが返ります。引き継いだ Ghostty 設定の `theme = light:X,dark:Y` 条件テーマも正しく解決されます。

**設定可能。** Settings (`⌘,`) ではフォント、カーソル、背景の不透明度(liquid-glass または数値の `background-blur` と組み合わせると、どの macOS でも伝統的なすりガラス表現になります)、デフォルトの新規 tab 挙動、Terminal preset、agents、Open in、pane ステータスバーも調整できます。`confirm-close-surface` をオンにすると、プロセスが動作中の tab を閉じる前に確認が入ります。外観の変更は開いているすべてのウィンドウに即時反映されます。

**更新は向こうから届きます。** アプリは 1 日 1 回 GitHub に問い合わせ、メニューの Check for Updates… で同じ確認をいつでも手動で走らせられます。新しいリリースがあれば、Sparkle の標準ウィンドウが変更点を示し、DMG をダウンロードし、EdDSA 署名を検証し、アプリを置き換えて再起動します —— すべて確認のあとで、黙ってインストールされることはありません。Sparkle 入りの最初のリリースだけは下の DMG から手動で入れる必要がありますが、以降のアップグレードは自動です。署名証明書は変わらないので、与えたプライバシー権限もアップグレードのたびに聞き直されません。

**ディープリンク。** 他のアプリから YguangbxiuCli で agent の会話を再開できます。`ygbx-cli://resume?agent=<agent>&id=<会話id>[&cwd=<パス>]` は、会話がすでに開いていればその tab へジャンプし、なければ会話のプロジェクトディレクトリで新しい tab として再開します（`agent` は History パネルと同じ id を受け付けます: `claude-code`、`codex`、`copilot`、`cursor`、`opencode`、`kiro`、`gemini` など）。オプションの `cwd` を付けると、セッションスキャンの保持範囲より古い会話も再開できます。会話 id は厳密に検証され、リンクからプロンプトやコマンドは渡せません。拒否されたリンクは理由をシートで表示します。`cwd` のスペースは `%20` でエンコードしてください（`+` はデコードされません）。

**ローカルファースト。** アカウント不要、テレメトリなし、クラウド同期なし。YguangbxiuCli の状態はすべて端末内に保存されます。

**libghostty 駆動。** ghostty と同じ GPU 加速セルレンダリングエンジン。画面のリフレッシュレートに同期して描画するので、120Hz / ProMotion ディスプレイでもスクロールが滑らかでティアリングしません。

## CLI

`ygbx-cli` を使うと、スクリプトや他のローカルアプリから起動中の YguangbxiuCli を操作できます — tab を開いてコマンドを実行、agent の会話を再開、tab の一覧 / フォーカス / クローズ：

```sh
ygbx-cli open --cwd ~/Github/vibex -e "npx @deepseek-ai/dsh web"   # 新しい tab: そこへ cd してコマンドを実行
ygbx-cli open --cwd ~/Github/vibex --agent claude-code             # 新しい tab で agent テンプレートを起動
ygbx-cli open --agent claude-code                                  # --cwd なし: アクティブな workspace のディレクトリで開く
ygbx-cli open --agent preset-1                                     # Terminal preset は自前のディレクトリを持つ
ygbx-cli open -e "npm run dev" --title "dev server" --no-focus     # 名前を付けてバックグラウンドで開く
ygbx-cli resume --agent codex --id <会話id>                        # ygbx-cli://resume ディープリンクと同じ意味論
ygbx-cli list --json                                               # ウィンドウ → workspace → tab のツリーと id
ygbx-cli focus --tab <session-uuid>                                # tab を最前面へ
ygbx-cli close --tab <session-uuid>                                # アプリ内の確認ルールに従います
ygbx-cli rename --tab <session-uuid> --title <タイトル>            # tab のタイトルを設定
ygbx-cli status                                                    # バージョンと状態。未起動なら終了コード 1
```

`status` 以外のコマンドは、YguangbxiuCli が起動していなければ先に起動します。終了コード 0 はリクエスト受理を意味し、失敗時は stderr に理由を 1 行出力します。`--agent` は Settings → Agents と同じテンプレート id(ビルトイン、カスタム、Terminal preset)を受け付けます。`--cwd` は省略可能です: 省略するとアクティブな workspace のディレクトリで開き、Terminal preset は自身の固定ディレクトリを使います —— どちらの場合も `--cwd` を渡せばそちらが優先されます。`--title` は自動タイトルより優先され、手動リネームと同じ扱いです。`--no-focus` はバックグラウンドで開きます: YguangbxiuCli は前面に出ず(CLI が YguangbxiuCli を起動する場合も含む)、いま見ている内容も切り替わりません —— tab はバックグラウンドですでに動いています。見たくなったら `focus` で前面に呼び出せます。

バイナリは app 内の `YguangbxiuCli.app/Contents/MacOS/ygbx-cli` に同梱され、YguangbxiuCli は起動のたびに安定パス `~/Library/Application Support/yguangbxiu-cli/bin/ygbx-cli` へコピーを更新します。外部ツールからはこちらを呼んでください: このパスはアップデートをまたいで不変で、macOS Gatekeeper が `/Applications` 内から exec される未公証ヘルパーを kill する問題も回避できます。PATH に入れたい場合は symlink を:

```sh
ln -s ~/Library/Application Support/yguangbxiu-cli/bin/ygbx-cli /usr/local/bin/ygbx-cli
```

コマンドは YguangbxiuCli のローカルな owner-only ソケットだけを通ります — `ygbx-cli://` URL からは今までどおりコマンドを渡せません。

## インストール

[Releases](https://github.com/yguangbxiu/yguangbxiu-cli/releases) から最新の `.dmg` をダウンロード、開いて `YguangbxiuCli.app` を `Applications` フォルダにドラッグしてください。

**初回起動は Gatekeeper にブロックされます**。すべてのビルドは Apple Developer ID ではなく、このリポジトリ自身の固定証明書で署名されているためです。この署名は意図的に固定しています —— 変わらないからこそ、インストール済みのコピーが自分のアップデートを受け入れられ、与えたプライバシー権限もリリースごとに聞き直されません —— とはいえ macOS はこの証明書を知らないので、初回起動は拒否されます。*"YguangbxiuCli cannot be opened because Apple cannot check it for malicious software"* または *"is damaged and cannot be opened"* というエラーが出ます。下記の 3 通りからどれか一つを実行してください：

<details>
<summary><b>方法 A —— システム設定から <i>(推奨)</i></b></summary>

1. まず `YguangbxiuCli.app` をダブルクリック。macOS が警告を出すのでダイアログを閉じます。
2. **システム設定 → プライバシーとセキュリティ** を開き、**セキュリティ** セクションまでスクロール。
3. *"YguangbxiuCli was blocked to protect your Mac"* の隣に表示される **Open Anyway** をクリックし、パスワードを入力。
4. もう一度 `YguangbxiuCli.app` をダブルクリック、今度は **Open** ボタンが表示されるのでクリックして完了。
</details>

<details>
<summary><b>方法 B —— ターミナル 1 行</b></summary>

```sh
xattr -d com.apple.quarantine /Applications/YguangbxiuCli.app
```
</details>

<details>
<summary><b>方法 C —— "Open Anyway" ボタンすら表示されない場合</b></summary>

Sequoia 以降では、macOS がまったく識別できないアプリ（自己署名・未公証）に対して "Open Anyway" ボタンが完全に隠れることがあります。その場合は旧版の "Anywhere" オプションを一旦有効化してから方法 A をやり直します：

```sh
sudo spctl --global-disable      # macOS 15+；古いシステムは --master-disable
# システム設定 → プライバシーとセキュリティ → "Allow applications from" で Anywhere を選択
# YguangbxiuCli.app をダブルクリック → 起動できるはず
sudo spctl --global-enable       # YguangbxiuCli が一度起動したら、すぐに Gatekeeper を戻す
```

注意：これは **システム全体の設定** です。無効の間はあらゆる未署名アプリの起動を許可してしまいます。YguangbxiuCli が一度起動したら必ず元に戻してください。YguangbxiuCli 自体は個別に信頼済みとして記憶されるので、以後ブロックされません。
</details>

macOS は **初回起動のみブロック** します。それ以降は Spotlight / Dock / Finder から通常のアプリと同じように起動できます —— そして手動インストールはこれが最後です。以降のリリースはアプリ自身のアップデータが届け、署名証明書は変わらないので、権限を聞き直されることもありません。

## ソースからビルド

Xcode 26+ と macOS 14+ (Sonoma —— `@Observable` の最低システム要件) が必要です。

```sh
./scripts/setup-libghostty.sh        # 初回のみ：プリビルドの libghostty xcframework を Vendor/ にダウンロード
./scripts/setup-sparkle.sh           # 初回のみ：Sparkle（更新エンジン + リリース用ツール）を取得
swift build
swift run                            # 開発モードで直接起動
swift test                           # 1800+ 個のユニットテスト
./scripts/bench.sh                   # パフォーマンスベンチマーク (release ビルド、結果は bench-history.jsonl に記録)

./scripts/build-app.sh               # dist/YguangbxiuCli.app を出力
./scripts/build-dmg.sh --build       # dist/YguangbxiuCli-vX.Y.Z.dmg を出力
```

どちらの setup スクリプトも冪等で、`build-app.sh` も代わりに実行します —— ただし `Package.swift` はこの 2 つの framework を binary target として宣言しているので、クローン直後に `swift build` / `swift test` を直接叩くなら先に取得が必要です。`Vendor/` と `dist/` は `.gitignore` 済みです。

## リリースパイプライン

`.github/workflows/package.yml` は上記のローカルパッケージスクリプトを GitHub Actions 上でそのまま実行します：

- `main` への push：テストを実行し `.app` をビルド、`YguangbxiuCli-vX.Y.Z.dmg`、`.sha256`、`appcast.xml` をその workflow の artifact として添付します。
- `vX.Y.Z` タグの push（または既存タグを指定して手動実行）：同じビルドを行い、この 2 ファイルに **`appcast.xml`** を加えて [Releases](https://github.com/yguangbxiu/yguangbxiu-cli/releases) に公開します。この feed こそがインストール済みのコピーが読むものなので、公開後に appcast をダウンロードして検証して初めてリリースは完了します。

署名はローカルの都合ではなくパイプラインの一部です：CI はリポジトリの固定証明書をインポートし、タグビルドでそれが無ければ公開を拒否し（ad-hoc ビルドは `main` の artifact としては可、リリースとしては不可）、証明書の leaf を固定して同名の別証明書ではビルドが失敗するようにし、appcast の各エントリを EdDSA 鍵で署名、生成した feed を対象の DMG と突き合わせて検証します。どちらの資格情報もローテーションできません —— 証明書は designated requirement を安定させ、EdDSA 鍵はインストール済みコピーが検証に使う基準だからです —— ので、両方ともバックアップし、規則は [`docs/guides/自动更新-运维配置.md`](docs/guides/自动更新-运维配置.md) に書いてあります。

リリース手順：`Sources/YgbxKit/App/AppInfo.swift` の `displayVersion` を上げ、`CHANGELOG.md` に `## vX.Y.Z — YYYY-MM-DD` の節を足してコミットしたあと：

```sh
git tag -a vX.Y.Z -m "Release vX.Y.Z"
git push origin vX.Y.Z
```

タグ・`displayVersion`・CHANGELOG の見出しが食い違えば、ビルドはパッケージ作成前に失敗します。成果物は自己署名なので初回起動は上記の Gatekeeper の説明どおりで、Developer ID 署名と公証は別途のステップです。

## スター履歴

[![Star History Chart](https://api.star-history.com/chart?repos=yguangbxiu/yguangbxiu-cli&type=date&legend=top-left&sealed_token=ZX5h8laOXIE38b__FRNpP7ae52yRupThIRrcgidF7RI0OOzVcsKIo1iJ_iDp6UcMoxzNCL99N3RY__N7TFUszIgxzljBSBRRiAPYPt9QC9lKf7X3ShAQJg)](https://www.star-history.com/?type=date&repos=yguangbxiu%2FYguangbxiuCli)

## ライセンス

MIT —— [LICENSE](LICENSE) を参照。同梱されているサードパーティ製アセットはそれぞれのライセンスに従います。詳細は [NOTICE.md](NOTICE.md) を参照。
