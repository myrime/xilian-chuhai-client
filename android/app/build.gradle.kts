import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ★ 正式签名：android/key.properties（keystore 不入库，见 .gitignore）。
//   文件缺失时回退 debug 签名，保证开发构建不被阻断。
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasKeystore = keystorePropertiesFile.exists()
if (hasKeystore) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

android {
    namespace = "city.the9.xilian_app_client"
    compileSdk = flutter.compileSdkVersion
    // ★ shared_preferences_android / url_launcher_android 要求 NDK 27；
    //   本机已装 27.0.12077973（.so 为预编译，Gradle 仅打包不重编）
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // ★ 安卓端 applicationId 用 city.the9.xilian（Kotlin 包名保持
        //   city.the9.xilian_app_client 不变，避免改名连锁）
        applicationId = "city.the9.xilian"
        // ★ bindProcessToNetwork / NetworkCallback 等环回机制需要 API 23+
        minSdk = 23
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasKeystore) {
            create("release") {
                // key.properties 位于 android/ 根，storeFile 相对路径以
                // android/ 为基准解析（app 模块的 file() 基准是 android/app/）
                storeFile = rootProject.file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // 有 key.properties 用正式签名，否则 debug 签名（开发构建）
            signingConfig = if (hasKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}