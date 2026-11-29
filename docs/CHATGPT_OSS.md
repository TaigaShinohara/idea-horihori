# 公式のChatGPT連携とストア配布

2026-11-29時点。無料・端末直接実行のOSS版を想定する。通常ビルドではChatGPT連携を無効にしている。公式経路を検証する開発ビルドでは `--dart-define=HORIHORI_CHATGPT_OSS=true` と、当該ビルドに適用するHTTPSのプライバシーポリシーURLを `--dart-define=HORIHORI_CHATGPT_PRIVACY_URL=...` で指定する。

## OpenAIの条件

- アプリ本体に適用するOSSライセンスを明示し、アプリ自身の名称と動的に発行されたOAuthクライアントを使う。第三者コード・素材・依存ライブラリの配布条件も確認する。MITなどの許諾型ライセンスは候補で、採用の確定には権利者の判断が必要。
- 利用者ごとの端末から、本人の操作で生成する。認証情報は当該端末の保護領域に保存する。アプリの有料アップグレードや会員加入を条件にせず、利用者のChatGPTプランの利用許可と上限に従う。
- 本人確認とプラン利用の許可を区別する。OpenAIへ送る企画データに対してもアプリで同意を得る。再起動・アカウント切替・同意撤回でアプリの送信許可を解除する。公開のプライバシーポリシーを認証前から閲覧できるようにする。
- 認証はシステムのブラウザと同一端末のループバックを使う。iOSはSafari View Controller、Androidは既定のブラウザを使用する。署名済みIDトークンで本人を確認し、同意がある場合だけ公開Responses APIで生成する。

[OpenAI公式クイックスタート](https://developers.openai.com/siwc/quickstart) · [認可仕様](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) · [規約](https://openai.com/policies/sign-in-with-chatgpt-terms/) · [RFC 8252](https://www.rfc-editor.org/rfc/rfc8252)

Android 17以降、別の仕事用・個人用プロファイルをまたぐループバック通信は遮断される。同じプロファイルのブラウザを使うことを実機で確認する。iOSではAppleのSafari View Controllerが発生させる通信にローカルネットワーク権限は不要とされる。認可完了までのブラウザ復帰は実機で確認する。 [Android 17の動作変更](https://developer.android.com/about/versions/17/behavior-changes-all#block-cross-profile-loopback-traffic) · [Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy?changes=__3)

## ストア提出前の条件

| 配布先 | 確認する内容 |
| --- | --- |
| App Store | §4.8はアプリの主アカウントを対象とする。企画メモはローカルのまま利用でき、任意のChatGPT接続はAI提供元を選ぶ用途に限定する。§5.1.2(i)に沿って、OpenAIへの第三者AI送信を事前に開示・同意取得する。§5.2.2に備え、公式の利用条件とOSSライセンスを審査メモに示す。§3.1.1の判定に備え、アプリの機能を有料解除する仕組みや購入・アップグレード誘導を入れず、利用状況リンクの画面遷移も対象地域ごとに確認する。 |
| Google Play | 既存のプランを利用し、アプリ内課金・外部の購入誘導を設けない。User Data方針に沿って第三者AIへの開示と同意を行い、Data safetyとプライバシーポリシーを実態に合わせる。AI生成コンテンツの制限とアプリ内の通報導線を確認する。 |

[Appleの審査ガイドライン](https://developer.apple.com/app-store/review/guidelines/) · [Google Playの決済方針](https://support.google.com/googleplay/android-developer/answer/10281818) · [User Data](https://support.google.com/googleplay/android-developer/answer/10144311) · [AI生成コンテンツ](https://support.google.com/googleplay/android-developer/answer/13985936)

審査メモには、ログインなしの基本フロー、ChatGPT接続の任意性、対象プラン、同意とサインアウトの確認手順を記載する。

課金やプラン購入は提供しない。OpenAIが案内する利用状況の確認は、ストア配布向けの実機で購入導線を含む遷移を確認する。公開資料には、個別のストア審査結果やモバイルの動作保証は示されていない。

公開ビルドで有効化する前に、両OSの実機で通常認証、MFA後の復帰、拒否、キャンセル、アカウント切替、更新、利用上限、サインアウト、旧版からの上書きを確認する。利用可能なプランはOpenAI側の判定に従う。旧Codex連携のトークンと送信同意は再利用しない。
