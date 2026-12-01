#!/bin/bash
# Horihori build helper for this VM. Working recipe found on 2026-11-20:
# - Flutter 3.47.8 template = Gradle 9.3.1 / AGP 9.1.0. Gradle 9 always runs
#   in a daemon, and the daemon JVM does NOT inherit -D flags from
#   org.gradle.jvmargs, so it used IPv6 loopback and every request to the
#   local mirror was intercepted/reset. JAVA_TOOL_OPTIONS is picked up by
#   every JVM (client + daemon) and fixes it. This is the key setting.
# - Dependencies go through the local curl-backed mirror (tools/mirror.py,
#   port 18080) via .local/gradle-home/init.d/mirror.gradle, and Flutter
#   engine artifacts through .local/flutterio_mirror.py (port 18081).
# - Gradle 9.3.1 distribution is pre-seeded under .local/gradle-home/wrapper
#   (downloaded with curl; Java cannot download it directly).
set -e
cd "$(dirname "$0")"
# 既に環境変数がある場合はそれを使い、無いときだけこの作業マシンのパスを使う。
export JAVA_HOME="${JAVA_HOME:-$HOME/workspace/tools/jdk21}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/workspace/tools/android-sdk}"
export GRADLE_USER_HOME="${GRADLE_USER_HOME:-$HOME/workspace/idea-stock/.local/gradle-home}"
export FLUTTER_ROOT="${FLUTTER_ROOT:-$HOME/workspace/idea-stock/.local/flutter-sdk}"
export HORIHORI_TOOLS_DIR="${HORIHORI_TOOLS_DIR:-$HOME/workspace/tools}"
export HORIHORI_LOCAL_MIRROR=1
case "${JAVA_TOOL_OPTIONS:-}" in
  *preferIPv4Stack*) ;;
  *) export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:+$JAVA_TOOL_OPTIONS }-Djava.net.preferIPv4Stack=true" ;;
esac
export GRADLE_OPTS="${GRADLE_OPTS:--Xmx1024m -Dfile.encoding=UTF-8 -Djava.net.preferIPv4Stack=true}"
# v0.1.1: use the project-local Flutter SDK copy (.local/flutter-sdk).
# The shared SDK's flutter_tools included-build lock
# (packages/flutter_tools/gradle/.gradle/buildOutputCleanup) is held by
# other projects' Gradle daemons on this VM and release builds timed out
# waiting for it. android/local.properties flutter.sdk points at the copy.
export PATH="$FLUTTER_ROOT/bin:$JAVA_HOME/bin:$PATH"
# start mirrors if not listening
if ! curl -s -o /dev/null --max-time 3 http://127.0.0.1:18080/central/org/jetbrains/kotlin/kotlin-stdlib/2.4.0/kotlin-stdlib-2.4.0.pom; then
  (cd "$HORIHORI_TOOLS_DIR" && nohup python3 mirror.py > /tmp/mirror.log 2>&1 &)
  sleep 1
fi
if ! curl -s -o /dev/null --max-time 3 http://127.0.0.1:18081/flutterio/; then
  (cd .local && nohup python3 flutterio_mirror.py > /tmp/flutterio-mirror.log 2>&1 &)
  sleep 1
fi
# v0.3.0: sync version from pubspec.yaml into android/local.properties.
# Gradle-direct builds do not regenerate it, and a stale file silently
# ships the old versionName/versionCode (happened on the first v0.3.0 build).
VER=$(grep -E '^version:' pubspec.yaml | sed -E 's/version: *([0-9.]+)\+([0-9]+).*/\1 \2/')
VNAME=$(echo $VER | cut -d' ' -f1); VCODE=$(echo $VER | cut -d' ' -f2)
sed -i -E "s/^flutter.versionName=.*/flutter.versionName=$VNAME/; s/^flutter.versionCode=.*/flutter.versionCode=$VCODE/" android/local.properties
G="$GRADLE_USER_HOME/wrapper/dists/gradle-9.3.1-all/9ot9r568e8zfvvd4mn8rbu1j0/gradle-9.3.1/bin/gradle"
# v0.5.0: dart-define を .local/dart-defines.env（KEY=VALUE 形式、.local/ は
# gitignore 済み）から読み、Flutter Gradle プラグインの形式
# （各定義を base64 化してカンマ連結）で -Pdart-defines として渡す。
# Google Workspace 連携のクライアント ID はここから差し込む
# （docs/GOOGLE_WORKSPACE_SETUP.md）。ファイルが無ければ従来どおり。
DD_ARGS=()
if [ -f .local/dart-defines.env ]; then
  DD=$(python3 -c "
import base64, sys
defs = []
for line in open('.local/dart-defines.env', encoding='utf-8'):
    line = line.strip()
    if not line or line.startswith('#') or '=' not in line:
        continue
    defs.append(base64.b64encode(line.encode('utf-8')).decode('ascii'))
if defs:
    print('-Pdart-defines=' + ','.join(defs))
")
  [ -n "$DD" ] && DD_ARGS=("$DD")
  # iPhoneの戻りURLは、渡されたクライアントIDから決まった形に直すだけ。
  # 値が無ければファイルを作らず、設定画面は「準備中」のまま。
  python3 - <<'PY'
import re
from pathlib import Path
ios_id = ""
reversed_id = ""
for line in Path(".local/dart-defines.env").read_text(encoding="utf-8").splitlines():
    line = line.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    key, value = line.split("=", 1)
    key = key.strip()
    value = value.strip()
    if key == "GOOGLE_IOS_CLIENT_ID":
        ios_id = value
    elif key == "GOOGLE_REVERSED_CLIENT_ID":
        reversed_id = value
if not reversed_id and ios_id:
    match = re.fullmatch(r"([0-9]+-[0-9A-Za-z_-]+)\.apps\.googleusercontent\.com", ios_id)
    if match:
        reversed_id = "com.googleusercontent.apps." + match.group(1)
out = Path(".local/ios-google.xcconfig")
if reversed_id and re.fullmatch(r"com\.googleusercontent\.apps\.[0-9A-Za-z._-]+", reversed_id):
    out.write_text(f"GOOGLE_REVERSED_CLIENT_ID={reversed_id}\n", encoding="utf-8")
elif out.exists():
    out.unlink()
PY
fi
# Build serialization rule (user decision 2026-11-23, revised): at most 2
# builds VM-wide, via the shared semaphore wrapper.
cd android && exec "$HORIHORI_TOOLS_DIR/with-build-lock.sh" "$G" assembleRelease --max-workers=1 "${DD_ARGS[@]}" "$@"
