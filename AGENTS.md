# 作業するAIへ

- 実機のアプリを更新するときは `adb install -r <APK>` だけを使う。
- `flutter install`、`adb uninstall`、`pm clear` は使わない。保存したアイデアが消え、自動バックアップもないため戻せない。
- 署名の不一致などで上書きできないときは、別の方法を試さずに止めて、本人に知らせる。
- ビルドと署名の手順は `docs/HANDOVER.md` と `README.md` を見る。
