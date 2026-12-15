# アイデアホリホリ

アイデアを1行ストックして、AIの質問に答えながら企画メモに育てるアプリ。

- Flutter / Android・iOS（16.4以降）。アプリのバージョンは `pubspec.yaml` を参照。
- 対応するAndroid端末ではGemini Nanoを、iOS 26以降の対応端末ではApple Intelligenceを優先する。Androidのモデルは設定の「Nanoで質問を試す」から準備できる。iOSのモデルはOS側で準備される。
- クラウドのGemini APIは、APIキーを保存してクラウド送信を有効にした場合に利用できる。定型の質問と企画メモは端末だけで使える。
- Gemini APIへは、生成の内容に応じて、タイトル・元メモ・質問と回答（過去の回を含む）・過去の企画メモ・コンセプトとコアピラーを送ります。無料枠では入力がGoogleのモデル改善等に使われる場合があります。
- Google Workspace連携（Google CloudのクライアントIDを設定したビルドのみ）では、企画メモの画面で送信を操作すると、タイトル・企画メモ（体力測定を含む）・元メモ・質問と回答・コンセプトとコアピラーをGoogleドキュメントとして自分のドライブに保存します。権限は `drive.file`（このアプリが作ったファイルのみ）です。
- 旧ChatGPT連携は終了しました。更新後の初回起動で、このアプリが端末に保存した旧連携の認証情報と送信同意の削除を試みます。削除を確認できない場合は設定から再試行できます。保存済みの企画メモと生成元の表示は引き続き利用できます。
- [公式のChatGPT連携を検証するビルドと配布条件](docs/CHATGPT_OSS.md)
- [設計](docs/DESIGN.md) · [引き継ぎ](docs/HANDOVER.md) · [端末AIの動作確認](docs/ONDEVICE_POC.md)

## 署名

Androidの debug / release は、鍵があるときこのアプリ専用の鍵で署名する。指紋が違う鍵がある場合はビルドが止まる。鍵ファイルが無いときだけ debug 署名でビルドする（鍵は作らない。ストア提出では、鍵があるとき今までどおりその鍵を使う）。Play App Signing を使う予定で、その場合この鍵はアップロード鍵になる。

- 証明書 SHA-256: `dcd747782c03261bfba982b1ad34694f5f89c104c3e0e8c759134acfb4027bcd`
- 1Password: `Developer` 保管庫の「idea-horihori / Android署名 / 現役」
- 配置先（git 管理外）: `.local/idea-horihori.keystore` と `.local/signing.properties`

別のマシンでは、項目の `keystore` を `.local/idea-horihori.keystore` に取り出し、`.local/signing.properties` に `storePassword`・`keyAlias`・`keyPassword`（storePassword と同じ値）を書く。
