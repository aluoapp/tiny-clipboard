<div align="center">
  <img src="docs/assets/clipo-icon.png" width="112" height="112" alt="Clipo アプリアイコン" />

  <h1>Clipo</h1>

  <p>
    <strong>Pure Swift で構築された、超軽量・ネイティブ macOS クリップボード履歴マネージャー。</strong><br />
    余計な機能ゼロ・外部依存ゼロ・マイクロ秒検索・Raycast 級のキーボード操作体験。
  </p>

  <p>
    <a href="README.md">English</a> &nbsp;|&nbsp;
    <a href="README.zh-CN.md">简体中文</a> &nbsp;|&nbsp;
    <a href="README.zh-TW.md">繁體中文</a> &nbsp;|&nbsp;
    <strong>日本語</strong>
  </p>

  <p>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-111111?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+" />
    <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9+" />
    <img src="https://img.shields.io/badge/サイズ-~4%20MB-2ea44f?style=flat-square" alt="サイズ ~4 MB" />
    <img src="https://img.shields.io/badge/外部依存-0-007ACC?style=flat-square" alt="外部依存ゼロ" />
    <img src="https://img.shields.io/badge/対応言語-EN%20%7C%20简%20%7C%20繁%20%7C%20日本語-6f42c1?style=flat-square" alt="4言語対応" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" /></a>
  </p>
</div>

---

## スクリーンショット

<p align="center">
  <img src="docs/assets/screenshot-light.png" width="760" alt="Clipo ライトモード — 2 カラム＆カラープレビュー" />
</p>

<p align="center">
  <img src="docs/assets/screenshot-dark-actions.png" width="760" alt="Clipo ダークモード — ⌘K クイックアクション＆JSON 整形" />
</p>

<p align="center">
  <img src="docs/assets/screenshot-settings.png" width="560" alt="Clipo 環境設定 — ショートカット・ペースト動作・4 言語切替" />
</p>

---

## なぜ Clipo なのか？

Raycast のクリップボード履歴は最高だけど、そのためだけに数百 MB の巨大ランチャーを常駐させたくない——**Clipo** はそんな人のための純ネイティブ軽量ツールです。

メニューバーに静かに常駐し（アイドル時 **CPU 0.0%**）、呼び出しても**元の入力欄からフォーカスを奪わず**、検索・プレビュー・自動ペーストまで一瞬で完結します。

---

## パフォーマンス実測値

Apple Silicon（`Release` ビルド・履歴 1,000 件で計測）：

| 項目 | 実測値 | 仕組み |
| :--- | :---: | :--- |
| **アプリサイズ** | **約 4.0 MB** | 純 Swift + SwiftUI + AppKit + システム SQLite、**外部依存ゼロ** |
| **1,000 件あいまい検索** | **0.005 ms**（5 µs） | ゼロコピー ARM64 SIMD `memchr` + 軽量ソートキー（**SQLite 比 48 倍高速**） |
| **段階的入力検索** | **44.7 µs** | 直前の候補のみを再評価するインクリメンタル絞り込み |
| **新規コピーの登録** | **0.003 ms**（3 µs） | 非メインスレッド `ImageIO` 変換（メイン `< 0.3 ms`）+ O(1) 差分更新 |
| **アイドル時 CPU** | **0.0%** | 適応型ポーリング（連続コピー時 `0.2s` → アイドル時 `0.5s` 省電力） |
| **画像プレビュー＆リサイズ** | **約 0 ms / 120Hz** | 960px `ImageIO` 縮小 + フレーム統合 LRU + 単一 GPU Path チェッカーボード |

---

## 主な機能

- **フォーカスを奪わない Raycast 風パネル（`740 × 470`）**
  - フルスクリーンアプリや別スペース上でも即座に表示され、**元の入力欄のフォーカスを維持したまま** Enter で直接ペースト可能。
  - 明るいライト／深いダークのすりガラス UI、無骨なスクロールバーを排した 2 カラム設計、`Equatable` による部分再描画。
- **マイクロ秒マルチ検索**
  - あいまい検索・マッチ箇所ハイライト表示。
  - **`@アプリ名` フィルタ**：`@chrome`、`@xcode swift` のようにコピー元アプリで絞り込み。
  - **ピンイン／頭文字検索**：中国語テキストも IME を切り替えずに検索可能。
- **多彩なクリップボード形式に対応**
  - **テキスト＆コード**：コード自動判定カード、文字数・行数表示。
  - **16 進カラーコード**：`#38BDF8` / `#RRGGBBAA` のカラーチップ表示と **RGB / HSL** ワンクリックコピー。
  - **Web リンク**：ドメイン表示、`⌘O` でブラウザ表示、**トラッキングパラメータ除去**（`utm_*` / `fbclid` / `spm` など）。
  - **画像**：重複排除・サムネイル自動生成・透過チェッカーボード表示・WeChat / Chrome / Electron / Slack / Notion 完全互換（`public.png` + `public.file-url` + 遅延 `public.tiff`）・PNG 保存（`⌘S`）。
  - **ファイル**：複数ファイル対応、`⌘O` で Finder 表示、パスコピー。
- **デスクトップ最前面フローティングカード・配色テーマ・縦スナップ整列＆収納オーブ（`⌘T`）**
  - 履歴の**1 件または複数件**（テキスト・リンク・カラー・画像・ファイル）を、すべてのアプリやフルスクリーン画面の上に常に浮かぶカードとして固定表示。
  - **5 種類の厳選タイトルバー配色テーマ**：環境設定 →「固定カード」から *モランディソフト / エグゼクティブビジネス / キャンパス・ビビッド / キャンパス・パステル / ミニマル標準* を即時切替可能。新規カードごとに自動で色分けされ、パレットアイコンから個別変更もできます。
  - **自由リサイズ＆ワンクリックサイズ統一・縦スナップ整列**：右下角グリップで自由にリサイズでき、上部バーから `小 / 標準 / 大` 切替や、全カードを同じサイズに揃えて 1 列にぴったり縦スナップ整列可能。
  - **フローティング収納オーブ（`−`）**：`−` ボタンで全カードを枚数バッジ付きの**自由に動かせる丸いすりガラスオーブ**へ一括収納し、クリック 1 回で元の位置に復元。
  - **あらゆるアプリへのクロスアプリ D&D**：カード本体をドラッグすると WeChat・Chrome・Antigravity / Electron / VS Code・Figma・Terminal・Finder 等へフォーカスを奪わず直接ドロップ可能（テキストドロップを握りつぶす Electron チャット欄も `AXDropVerifier` で自動補完）。ダブルクリックで即ペーストにも対応。
- **`⌘K` クイックアクション＆`⌘Z` 削除の取り消し**
  - `⌘K` で **JSON 整形**、**改行除去 1 行化**、**大文字／小文字変換**、**URL クリーン化**、**閉じずにコピー（`⇧⌘C`）**、**画像を別名保存（`⌘S`）** を即実行。
  - 誤って削除しても **`⌘Z`** でテキストも画像ファイルも即座に復元可能。
- **プライバシー最優先・完全ローカル保存**
  - 1Password、Bitwarden、キーチェーン、KeePassXC などの `Concealed` / `Transient` 属性を自動除外。
  - 除外アプリリストをカスタマイズ可能。ネットワーク通信ゼロで全データは `~/Library/Application Support/Clipo` に保存。
- **4 言語リアルタイム切替**
  - **English / 简体中文 / 繁體中文 / 日本語** に対応。環境設定から再起動なしで即座に切替可能。
- **2 つのビルド構成（Direct ＆ App Store サンドボックス）**
  - **ダイレクト拡張版（標準）**：アクセシビリティ権限で Enter 自動ペーストに対応。設定で「コピーのみ」「シングルクリックで直接ペースト」にも切替可能。
  - **App Store サンドボックス版（`-DAPP_STORE`）**：`com.apple.security.app-sandbox` 有効で審査要件に準拠。

---

## キーボードショートカット

| ショートカット | 動作 |
| :--- | :--- |
| `⌥ V` | パネルの表示／非表示 *（環境設定で自由に変更・プリセット選択可）* |
| `↑` / `↓` または `⌃P` / `⌃N` | 項目を上下に移動 |
| `⌘↑` / `⌘↓` | リストの先頭／末尾へジャンプ |
| `PageUp` / `PageDown` | ページ送り |
| `Enter` | 選択項目をペースト *（設定でコピーのみに変更可）* |
| `⇧ Enter` | プレーンテキストとしてペースト／ファイルパスをコピー |
| `⌘ 1` – `⌘ 9` | 上位 9 件をワンキーで即ペースト |
| `⌘ K` | クイックアクションを開く *（JSON 整形・URL クリーン化・変換など）* |
| `⌘ C` | クリップボードにコピーして閉じる |
| `⇧ ⌘ C` | コピー *（パネルを開いたまま）* |
| `⌘ T` | 選択項目をデスクトップ最前面にフローティング固定 *（複数同時表示・D&D 対応）* |
| `⌘ P` | ピン留め／解除 *（ピン留め項目は自動削除されません）* |
| `⌘ ⌫` | 選択項目を削除 |
| `⌘ Z` | 直前の削除を元に戻す *（画像ファイル含む）* |
| `⌘ O` | ブラウザで開く／プレビューで開く／Finder で表示 |
| `⌘ S` | 選択画像を PNG として保存 |
| `Tab` / `⇧ Tab` | カテゴリ切替 *（すべて / テキスト / リンク / 画像 / ファイル / ピン留め）* |
| `⌘ F` / `⌘ L` | 検索欄にフォーカス |
| `⌘ ,` | 環境設定を開く |
| `Esc` | 検索語をクリア、またはパネルを閉じる |

---

## ダウンロードとインストール

### ビルド済みパッケージ（推奨）

[**GitHub Releases**](https://github.com/aluoapp/tiny-clipboard/releases/latest) から最新の **`Clipo-v*-arm64.dmg`**（または `.zip`）をダウンロードし、**Clipo.app** を **Applications** フォルダへドラッグしてください。

> **初回起動時の注意**：オープンソース版はアドホック署名のため、初回起動時に Gatekeeper の警告が表示された場合は右クリックで「開く」を選択するか、ターミナルで 1 度だけ以下を実行してください：
> ```bash
> xattr -cr /Applications/Clipo.app
> ```

### ソースからビルド

**macOS 13+** と Xcode Command Line Tools（Swift 5.9+）のみでビルド可能です（フル版 Xcode 不要）。

```bash
git clone https://github.com/aluoapp/tiny-clipboard.git
cd tiny-clipboard

# 全 15 件の単体テスト＆ベンチマークを実行
make test

# ダイレクト拡張版をビルドして /Applications/Clipo.app にインストール＆起動
make install

# インストールせずローカル起動のみ
make run

# Mac App Store サンドボックス版をビルド（dist/appstore/Clipo.app）
make build-appstore
```

---

## 権限について

- **履歴の監視・グローバルショートカット**：特別な権限なしでそのまま動作します。
- **Enter 自動ペースト（ダイレクト版のみ）**：**システム設定 → プライバシーとセキュリティ → アクセシビリティ** で **Clipo** を許可してください。未許可時は自動で「コピーのみ」にフォールバックします。
  - *ローカル再ビルド時の注意*：アドホック署名のため再インストールで署名が更新されます。自動ペーストが効かない場合はアクセシビリティ一覧から古い `Clipo` を `−` で削除して再追加（または `tccutil reset Accessibility com.clipo.app` を実行）してください。

---

## ライセンス

本プロジェクトは [MIT License](LICENSE) の下で公開されています。
