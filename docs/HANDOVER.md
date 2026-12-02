# 引き継ぎメモ（v0.6.0 現行同期）

## 現在地
- 現行バージョン: **v0.6.0+18**（`pubspec.yaml`、Dart SDK `^3.13.7`、Android / iOS 16.4以降）
- アプリ名: アイデアホリホリ / `applicationId`: `com.taigashinohara.horihori`
- コア機能:
  - 1行ストック（クイック追加） → AIの質問（3択＋自由入力、1セッション5問目安）に答えて確認用下書き（決めたこと4項目＋未確認のこと＋次に試すこと）を整え、企画メモとして版管理で保存。
  - 深掘り補助: 掘り方モード（友達／上司）、視点掘り（お金／技術／使う人）、逆張り質問、回答履歴＋1問もどる、途中保存・再開。
  - 育成・出力: タイトル・メモ編集、アーカイブ（復元・完全削除）、開発指示書のコピー、名前候補3つの提案、コンセプト＋コアピラー3つの定義（v0.6.0）。
  - 外部連携（条件付き）: ビルド時に `GOOGLE_WEB_CLIENT_ID` / `GOOGLE_IOS_CLIENT_ID` を指定した場合のみ、Google Workspace 連携（`drive.file` スコープ限定で企画メモを Google ドキュメント化）が有効になる。未設定ビルドでは関連UIを非表示。
- AI優先順とモデル:
  - 優先順: **端末AI（Android: Gemini Nano / iOS 26以降: Apple Intelligence） → クラウドAI（Gemini API + BYOK + クラウド送信同意） → ローカル定型フォールバック**
  - クラウド既定モデル: `gemini-3.5-flash-lite`（`lib/app_config.dart` で一元管理。旧 `gemini-2.0-flash*` 系は既定モデルへ自動フォールバック）。
  - Android の端末AI準備は設定画面の通常面「モデルを準備する」から行い、折りたたみ内「詳細・動作確認」に「Nanoで質問を試す」がある。
  - 旧 ChatGPT 連携は終了済み（更新後の初回起動で端末内の旧認証情報と送信同意の削除を試行、失敗時は設定から再試行可）。公式 ChatGPT 連携は OSS 検証ビルド（`HORIHORI_CHATGPT_OSS=true`）専用。

## 直近の修正（`fix/p0-core-bugs` ブランチ）
- **P0 (`f5ce2f3`)**:
  - 確認用下書きのグラウンディング改善（`lib/review_draft_grounding.dart` / `lib/fallback.dart`）：元メモ・回答に根拠のない補完を抑え、未決定・曖昧な回答を適切に扱うよう修正。
  - `DigScreen` の `summarize` 呼び出しで `conceptSet` を確実に引き継ぐよう修正。
  - Google Workspace 未設定ビルドで、設定画面・詳細画面に未設定UIが露出しないよう非表示化。
- **P1 (`349f45f`)**:
  - `DigScreen` の深掘りテンポ改善、AI初回質問の扱い改善、「1問もどる」の復元動作を改善。
  - `ConceptScreen` の下書き生成エラー時UXを改善。

## 正本ドキュメント
- 設計: `docs/DESIGN.md`
- アート方針: `docs/ART_DIRECTION.md`（Simple Glass、確定ボタン色 `#B34E14`）
- 端末AIの動作確認: `docs/ONDEVICE_POC.md` / `docs/ONDEVICE_NPE_INVESTIGATION.md`
- Google Workspace 設定手順: `docs/GOOGLE_WORKSPACE_SETUP.md`
- 公式 ChatGPT 連携（OSS検証ビルド）: `docs/CHATGPT_OSS.md`

## テスト・検証
- 静的解析: `flutter analyze`
- 自動テスト: `flutter test`（`test/` 配下のロジック・バックエンド・端末AI・確認用下書きグラウンディング・コンセプト・Google Workspace・UI安定性・ゴールデンテストを実行）
- ゴールデンテスト更新時のみ `flutter test --update-goldens test/ui_golden_test.dart`（通常は差分確認を必須とする）。

## ビルド
- VM環境での再現手順: `./build.sh`（`.local/flutter-sdk` とローカルミラーを使用、`pubspec.yaml` から `android/local.properties` へバージョンを同期）。
- Mac でのデバッグ検証: Flutter SDK・JDK 17・Android SDK を用意し、`flutter build apk --debug --target-platform android-arm64` を使う。Gradle はリポジトリの wrapper 指定に従う。
- 署名: 専用キーストア `.local/horihori.keystore`（`.local/` は git 管理外）。
- APK のファイル名はドット1つだけ（例 `アイデアホリホリ_v0-6-0.apk`）。

## リポジトリ
- GitHub: https://github.com/TaigaShinohara/idea-horihori （public）
- 署名鍵・APK・ビルド生成物は git 管理外（`.gitignore` 済み）
