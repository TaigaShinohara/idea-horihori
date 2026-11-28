# Pixel 10 Pro の Gemini Nano 生成失敗調査

対象は Android 17、v0.5.2 の実機報告と main `1dbceb6`。Git、既存成果物メタデータ、ローカルの依存ソースを静的に調査した。ビルド・テスト・実機操作は行っていない。

## 1. 実測と成功 APK の来歴

- 本体 `com.taigashinohara.horihori` は当該端末で成功記録がなく、v0.3.x にも失敗報告がある。v0.5.2 の設定診断では状態確認が `Could not query AICore: null`、生成が `GENERATION_FAILED: java.lang.NullPointerException`。約1秒後の再試行と端末再起動後も失敗した。AICore は `26.10.15.11.release.prod_aicore_20261015.00_RC11`、使用量4.42 GB、Nanoモデル取得済み（実機報告）。iPhone 16 の成功は Apple Intelligence 経路の実績。出典は [ONDEVICE_POC.md](ONDEVICE_POC.md) と今回の実機情報。
- `2db25c7` が設定のサンプル生成と通常の深掘りでの成功を「別パッケージの検証版」と記録した。APIキーなし、クラウド送信オフ。コミットは `origin/codex/gemini-nano-pixel` にあるが、そのツリーの Gradle は本体と同じ applicationId、suffix や flavor の定義なし。debug/release は専用設定があれば同じ署名を選ぶ。追跡済みの `build.sh` は `assembleRelease`。この構成のまま debug に切り替えるだけでは別IDにならない。
- ローカルの Git 履歴・reflog に別IDの定義や当日の実行コマンドは見つからず、既存の APK 出力メタデータは本体 v0.5.2 release。成功 APK の実ID、署名、debuggable、ソースとの対応は未特定。未コミットの変更や別の検証プロジェクトも履歴からは判別できない。成功時の状態確認が同じ例外を返したというログもなく、`2db25c7` の追跡コード自体は状態確認に失敗すると生成前に止まる。

## 2. 履歴上の変更

| 区間 | Android の生成に影響しうる変更 |
| --- | --- |
| `2db25c7` | `FlutterDeviceAi()` の共有インスタンス、`generateText`（内部は使い捨ての `createSession → ask → close`）、事前トークン計測なし。状態確認を待ち、必要ならモデルを取得し、準備の成功をバックエンドの生存期間中保持。状態確認15秒、生成60秒（各呼び出し）、パース失敗時に再生成。 |
| `2db25c7 → 93d5017` | アダプタなし `withFallback()`、明示的なセッション、毎回の `countTokens`（2秒、失敗時はUTF-8バイト数で推定）、3400上限、短縮プロンプトでの再試行、revision/close による中断を導入。状態確認6秒、モデル取得120秒、生成枠18秒（形式再試行込み）。準備成功の Future キャッシュをやめ、通常処理のモデル取得を抑止、設定からの試行で許可。Gradle wrapper 9.3.1 → 9.5.0。ただし追跡済みの `build.sh` は引き続き9.3.1を直接使用。 |
| `93d5017 → 331960a` | `eac5c0c` が利用不可・要取得の短期状態キャッシュと単独モデル準備を導入。`db59380` で計測失敗時を `ceil(runes × 1.2)` に変更し、次処理の開始時に前処理を中断。`b334a8d` で Apple 系を追加。`0ff5f9a` で初回深掘りのプロンプト・パーサーと構造化出力の分岐を導入。Android は text を選択。`26d9285` は checkFailed でもアプリの準備を通過させたが、生成は依然プラグインの `createSession` で availability を再確認した。同コミットで JNI 除外。`331960a` が status=checkFailed の生成で初めて platform 直叩きを使用。iOS/macOS のトークン推定下限や企画メモ下書きのプロンプト・パーサー変更も入った。 |
| `331960a → main` | `f83c9ee` がネイティブ生成エラーの要約を診断に保存し、`OnDeviceAiGenerationException` を同じ経路で新規会話を作り約1秒後に1回再試行。既存の短縮・パース再試行込みで最大3生成、総生成枠18秒。Android の呼び出し順、生成設定、Manifest、JNI 除外の変更なし。 |

- 各差分で Android の追跡済み Manifest・MainActivity・applicationId・namespace・専用署名設定・minSdk 26・Flutter から受け取る targetSdk の宣言に差分なし。既存 v0.5.2 のマージ済み Manifest は targetSdk 36、AICore の package query、ML Kit 由来の `com.google.android.apps.aicore.service.BIND_SERVICE`、INTERNET を含む。宣言の存在は実際の bind 成功や権限付与の証明にはならない。
- 途中で一部ライブラリの compileSdk を36へ引き上げるルールを追加したが、対象は35未満で、`flutter_device_ai` は元から36。OAuth・Googleサインイン等の依存追加と Workspace 用 dart-defines のビルド引数追加あり。全地点で lock の `flutter_device_ai` は0.3.0、手元の同版は `genai-prompt:1.0.0-beta4` を宣言。成功 APK の解決済み依存一式や実効 targetSdk は未確認。
- **前提の訂正**。アプリの Gradle に明示的な minify 指定はないが、ローカル Flutter SDK の `FlutterPlugin.kt` は条件付きで release の minify を有効にする。既存 v0.5.2 release APK の `classes.dex` は R8 9.1.31・full mode と `pg-map-id` を含み、`build/app/outputs/mapping/release/mapping.txt` と ID が一致する。同マップには ML Kit の `GenerateContentRequest` の改名などがある。従って**手元の release APK では R8 が動いている**。実機インストール分との同一性や R8 の因果は未確認。

## 3. Dart と Kotlin の経路照合

参照は `~/.pub-cache/hosted/pub.dev/flutter_device_ai-0.3.0` の `lib/flutter_device_ai.dart`、`lib/flutter_device_ai_method_channel.dart`、`lib/src/session/{on_device_ai_session,session_backend}.dart`、`lib/src/models/generation_config.dart`、`android/src/main/kotlin/dev/flutter_device_ai/FlutterDeviceAiPlugin.kt`、アプリの [on_device_backend.dart](../lib/on_device_backend.dart)。

| 段階 | 通常と bypass の違い・共通点 |
| --- | --- |
| 状態確認 | Kotlin は package の可視性チェックを通過後、`client().checkStatus()` を実行。この try 内の例外は `unknown` と `e.message` に変換される。表示の `null` は状態結果の null を示さず、例外クラスも分からない。通常経路の Dart `createSession` はさらに availability と platform info を呼ぶ。bypass はその2つを省く。アプリ側の状態確認は実施済み。 |
| セッション | 両経路とも同じ MethodChannel 実装で ID を発行。Kotlin の createSession は ID で `Conversation` を登録するだけで、モデルの初期化や状態確認を要求しない。bypass は SDK の capability/ツール/構造化出力/フォールバックのラッパーを省くが、初回の Android テキストターンでは該当機能を使わない。 |
| 計測 | 両経路とも `sessionCountTokens(id,text: prompt)`。Kotlin は本文だけの `TextPart` リクエストを作り、会話の pending/history を触らず、同じ `GenerativeModel` で計測する。アプリは型付き例外と2秒タイムアウトを推定値で吸収。元 Future とネイティブ計測の停止は行わないため、タイムアウトの場合に直後の生成と重なりうる。Kotlin 側も計測ジョブを `convo.job` に保存せず、sessionClose で止められるのは生成ジョブ。計測が即時に例外終了した場合の並行実行はこの説明に該当しない。 |
| 問いと応答 | `ask` は `addQuery → getResponse`。bypass は同じ ID に問いを追加し、同じ config を明示して応答を取得。Kotlin は ID と pending を確認し、異常なら `SESSION_NOT_FOUND`、`EMPTY_TURN`、または `SESSION_BUSY`。現行の呼び出し順は満たしている。 |
| 設定 | 旧・現行とも Android のチャンネル上は `maxTokens:512, temperature:0.3, responseFormat:text`。text は旧設定でも既定値、null schema は送信されず、`maxRepairAttempts` はシリアライズされない。Kotlin は応答時の config から `Number` の安全なキャストで maxTokens、temperature、topK を取得し、候補数1。トップK・systemInstruction・画像は両版の当該経路で未指定。 |
| 終了 | Dart ラッパーの `close` は冪等。bypass は中断処理と finally の両方から close を呼びうるが、現行 Kotlin の `sessions.remove(id)?.job?.cancel()` は再呼び出しを許容。クライアント `GenerativeModel` はプラグインの engine detach まで再利用されるため、セッションの作り直しは ML Kit client のリセットを保証しない。 |

**例外の位置**。状態確認と生成は同じ遅延取得の `Generation.getClient()` を経由する。生成時の Kotlin の catch は client取得、request構築、ML Kit呼び出し、応答の候補読取、会話更新まで包む。`GENERATION_FAILED: java.lang.NullPointerException` は、文言なしの NPE がこの範囲から表面化したことを示し、Dart のパーサーや正常なコード付き GenAiException と区別できる。提示情報では ML Kit の generateContent 内部が発生箇所とされるが、既存診断にはスタックと cause がなく、コードと表示から独立に確定できるのは catch の範囲まで。AICore サービスが null を返したこと、状態確認も同じクラスの例外だったこと、当該試行で計測も NPE を返したことは、表示からは確定できない。

## 4. ローカル LLM の JNI 除外

`FlutterDeviceAi()` は Dart の共有インスタンス、`withFallback()` は独立インスタンスを返し、引数省略時の `fallbackAdapter` は null。アダプタの準備・フォールバックセッション生成はいずれも非 null が前提。アプリは `withLocalModel()` を使わず、プラグインの `LocalLlmFallbackAdapter` の `LlamaEngine.load` に至る参照経路もない。クラスの import/export や依存解決だけでモデルをロードするコードは確認できない。Android 側のプラグイン登録は `FlutterDeviceAiPlugin`、モデル取得は `Generation.getClient()`。

除外は `libLiteRt*.so`、`libGemmaModelConstraintProvider.so`、`libggml*.so`、`libllama*.so`、`libmtmd.so`、`libwebgpu_dawn.so`。既存 v0.5.2 APK の ZIP 一覧に該当ライブラリはなく、Flutter/app と dartjni 等の .so は残る。**アダプタなしの withFallback 初期化が除外ライブラリをロードする仮説はコード上棄却**。ML Kit バイナリ内の未知の参照まで証明したわけではないが、v0.3.x での不成功が除外より先で、観測例外も直接のネイティブロード失敗を指す `UnsatisfiedLinkError` ではない。除外の全面撤回を優先する根拠は薄い。

## 5. 順位付き仮説

| 順位 | 仮説 | 根拠と限界 |
| --- | --- | --- |
| 1 | ML Kit beta4 と AICore の接続・初期化・応答処理が、本体の呼び出し条件で失敗 | 状態確認と生成に共通するのは `Generation.getClient()` と ML Kit/AICore 経路。状態確認自体はプロンプトやセッションに依存せず、v0.3.x にも失敗がある。本体と別パッケージの記録から、呼び出し元の ID・署名・インストール状態による差を優先比較する。ただし両記録は同一条件の同時対照でなく、AICore に package allowlist があるという証拠もない。端末・ユーザープロファイル全体でのサービス状態、あるいは SDK と現行 OS/AICore の組み合わせの問題も残る。 |
| 2 | release の R8 または関連するビルド条件 | 手元 v0.5.2 APK で ML Kit も変換されており、状態確認と生成の双方に影響しうる。成功版の variant と署名は不明。R8 の実行は確認済みだが、具体的な変換不具合や過去との差は未確認。debug 対 release だけでは debuggable、Dart 実行モード等も変わる。 |
| 3 | 事前 `countTokens` が生成を悪化 | 成功を記録したコミットの経路にはない。現行では同じモデルで、失敗が診断から見えず、タイムアウトすると競合しうる。状態確認の例外と計測導入前の失敗はこの仮説では説明できない。v0.5.2 の NPE への寄与を個別に調べる価値がある。 |
| 4 | プロンプト・リクエスト内容、または残存する依存差 | ガイド付き深掘り、企画メモ、履歴短縮等で本文が差し替わった。設定診断も通常質問用の日本語プロンプトを作るため短い固定文字列の対照にはならない。本文や出力上限と SDK の相互作用は生成だけを説明しうる。現行の text/schema 設定とセッション順序に、旧経路とのネイティブ上の有意差は確認できない。 |

### 棄却・判定済み

- stub 版、Nano 未取得、再起動だけで回復する障害は提示された端末事実に合わない。モデルの機能登録やサービス内状態の正常性は未確定。
- 状態チェックだけで止まる説明は v0.4.2 の経路には該当するが、v0.5.2 の `GENERATION_FAILED` は bypass 後にネイティブ生成へ到達したことを示す。Kotlin の ID、pending のチェック失敗や Dart の出力形式パースは、今回の NPE の発生箇所から除外できる。
- config の null schema、明示 text、repair=0、アダプタなし withFallback による除外 .so ロードは、それぞれ送信内容・到達経路から除外できる。本体の Manifest で AICore query や bind 権限の**宣言**が欠ける仮説は手元 v0.5.2 の既存マージ結果と合わない。

## 6. 切り分け手順（優先順、今回未実施）

1. **APK の身元を確定する。** 当日の成功 APK、端末のインストール記録、交付時のログからパッケージ、versionCode、APK ハッシュ、署名証明書 SHA-256、debuggable、SDK 値と可能なら R8 マーカーを採取。本体の実機インストール分も確認し、既存ローカル APK と対応づける。成功 APK があれば現行 AICore の同じ Android ユーザーで先に再試行。既存の成功 APK が失われていれば、元のアーティファクトを再現できたとは扱わない。
2. **本体失敗の段階と stack を採る。** 同じ Android ユーザー、前景、一定入力で実行し、status・count・generate の各処理時間と Java 例外クラス、完全な stack/cause、GenAiException なら数値コード、AICore/ML Kit の同時刻ログを保持する。R8 フレームは対応するマップで復元。ログは synthetic prompt を使い、利用者の本文を採らない。1秒リトライとは別に、プロセスを再起動した初回も分けて記録する。
3. **一変数で本体と比較する。** まず同じ本体ID・署名・release設定・短い固定プロンプトで count の有無のみを比較し、さらに同じ条件で R8 の有無のみを比較する（必要なら count × R8 の4条件）。同一IDでの置換には同署名を使い、上書き・データ保持条件を確認する。続いて同じ署名・variant・依存・生成順で applicationId のみ変えた対照を取る。別IDの新規インストールにはアプリ状態差も伴うので、別IDだけ成功してもパッケージ制限と断定しない。debug 比較は最後に追加し、R8 単独対照と区別する。
4. **Flutter と ML Kit/AICore を分ける。** 同じ beta4 の最小ネイティブ呼び出しで `checkStatus` と短文 `generateContent` を段階別に計測し、count なしの Flutter bypass と比較。クライアント初期化やリクエストの差、ID・署名・R8 を記録。別 ID の同 API でも同じ stack なら端末全体または SDK/AICore 組み合わせを上位にする。既知のローカル AICore 機能も補助対照にできるが、Gmail 等でローカル推論が確認できない機能や別 API の結果には診断力の限界がある。
5. **残った差のみ調べる。** 固定短文が通れば旧版と現行の診断プロンプト、実際の履歴付き入力を順に戻す。R8 復元スタックが SDK 初期化を指せば依存解決結果・consumer rules を比較し、ロードエラーや JNI の cause が出たときに除外の有無を単独で比較する。

## 7. アプリ側の修正案

- 最優先は診断の段階分離。Kotlin で client取得・request構築・生成・応答読取の境界を記録し、status/count の失敗も stack/cause と数値コードを保持する。画面の短い説明は維持し、調査用ログに限定して詳細を残す。`null` だけの表示から端末障害を推定する必要がなくなる。
- Android の checkFailed 時の診断は、短い固定テキストを1ターンだけ、ネイティブ count とアプリの JSON パースを挟まずに生成できるようにする。短文成功後に通常の質問生成も個別に診断する。計測なしでのみ回復するなら、通常経路の推定値利用や、計測を実際に停止・直列化できる設計を検討する。
- bypass は現状の単発 Android テキストで Kotlin の前提を満たす。維持する場合は対象を明示し、状態の観測値と生成成功を別々に記録する。現行の `lastStatus` は診断と生成で共有されるため、bypass 判定・成功時の状態更新には各試行が得た状態を使うと、並行する診断による上書きの影響を避けられる。将来 SDK に状態再照会を省く公開 API があれば内部 platform interface への依存を解消できる。
- R8 無効化で再現性のある差が出た場合は、復元 stack と APK/依存差を確認して SDK 側ルール修正または狭い keep ルールを評価する。現段階で minify の全面停止、`.so` の復活、設定値の変更、無条件リトライ増加を根本修正とする証拠はない。
