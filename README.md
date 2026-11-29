# アイデアホリホリ

アイデアを1行ストックして、AIの質問に答えながら企画メモに育てるアプリ。

- Flutter / Android・iOS（16.4以降）。アプリのバージョンは `pubspec.yaml` を参照。
- 対応するAndroid端末ではGemini Nanoを、iOS 26以降の対応端末ではApple Intelligenceを優先する。Androidのモデルは設定の「Nanoで質問を試す」から準備できる。iOSのモデルはOS側で準備される。
- クラウドのGemini APIは、APIキーを保存してクラウド送信を有効にした場合に利用できる。定型の質問と企画メモは端末だけで使える。
- 旧ChatGPT連携は終了しました。更新後の初回起動で、このアプリが端末に保存した旧連携の認証情報と送信同意の削除を試みます。削除を確認できない場合は設定から再試行できます。保存済みの企画メモと生成元の表示は引き続き利用できます。
- [公式のChatGPT連携を検証するビルドと配布条件](docs/CHATGPT_OSS.md)
- [設計](docs/DESIGN.md) · [引き継ぎ](docs/HANDOVER.md) · [端末AIの動作確認](docs/ONDEVICE_POC.md)
