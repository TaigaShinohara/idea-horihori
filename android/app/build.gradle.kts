import java.security.KeyStore
import java.security.MessageDigest
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 専用署名鍵（.local/、git 管理外）。復元手順は README の「署名」。
// 鍵があるときは指紋を確認し、今までどおりその鍵で署名する。
// 鍵ファイルが無いときだけ debug 署名に落とす。鍵は作らない。
val keyRoot = rootProject.projectDir.parentFile
val keystoreFile = keyRoot.resolve(".local/idea-horihori.keystore")
val propsFile = keyRoot.resolve(".local/signing.properties")
val hasPersistentKey = keystoreFile.isFile && propsFile.isFile
val signingProps = if (hasPersistentKey) {
    Properties().apply { propsFile.inputStream().use { load(it) } }
} else {
    null
}
if (hasPersistentKey) {
    val props = signingProps!!
    val expectedCertSha256 = "dcd747782c03261bfba982b1ad34694f5f89c104c3e0e8c759134acfb4027bcd"
    val actualCertSha256 = KeyStore.getInstance("PKCS12").run {
        keystoreFile.inputStream().use { load(it, props.getProperty("storePassword").toCharArray()) }
        val cert = getCertificate(props.getProperty("keyAlias"))
            ?: throw GradleException("Refusing to build: signing key alias not found.")
        MessageDigest.getInstance("SHA-256").digest(cert.encoded).joinToString("") { "%02x".format(it) }
    }
    if (actualCertSha256 != expectedCertSha256) {
        throw GradleException("Refusing to build: signing certificate is $actualCertSha256, expected $expectedCertSha256.")
    }
}

android {
    namespace = "com.taigashinohara.horihori"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.taigashinohara.horihori"
        // v0.3.0: flutter_device_ai（ML Kit GenAI）が API 26 を要求するため引き上げ。
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // v0.4.2: flutter_device_ai が依存として引き込むローカルLLM実行系
    // （llamadart / LiteRT-LM / llama.cpp / ggml / WebGPU）を APK から除外。
    // 合計で約100MB（非圧縮）あり、120MB APK の主因だった。
    // 根拠: 本アプリのオンデバイス経路は AICore（ML Kit GenAI Prompt API）
    // のみで、生成は AICore のシステムプロセス側で実行されるため、これらの
    // .so は一切ロードされない。ローカルモデル用フォールバック
    // （LocalLlmFallbackAdapter / GGUF）も使っていない
    // （FlutterDeviceAi.withFallback() にアダプタを渡していない）。
    // 万一ローカルLLM経路を使う改修をする場合は、この除外を外すこと。
    packaging {
        jniLibs {
            excludes += listOf(
                "lib/*/libLiteRt*.so",
                "lib/*/libGemmaModelConstraintProvider.so",
                "lib/*/libggml*.so",
                "lib/*/libllama*.so",
                "lib/*/libmtmd.so",
                "lib/*/libwebgpu_dawn.so",
            )
        }
    }

    signingConfigs {
        if (hasPersistentKey) {
            val props = signingProps!!
            create("persistent") {
                storeFile = keystoreFile
                storePassword = props.getProperty("storePassword")
                keyAlias = props.getProperty("keyAlias")
                keyPassword = props.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            if (hasPersistentKey) {
                signingConfig = signingConfigs.getByName("persistent")
            }
        }
        release {
            // v0.5.3: R8 を明示的に無効化する。Flutter Gradle プラグインが
            // 条件付きで release の minify を有効化しており、R8 が ML Kit
            // GenAI のクラスを変換すると Pixel 10 Pro 実機で AICore 連携が
            // 理由なし NullPointerException で失敗した（状態確認・生成とも）。
            // R8 無効の検証ビルドで生成成功を確認済み（2026-11-28）。
            // 詳細: docs/ONDEVICE_NPE_INVESTIGATION.md
            isMinifyEnabled = false
            isShrinkResources = false
            signingConfig = if (hasPersistentKey) {
                signingConfigs.getByName("persistent")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
