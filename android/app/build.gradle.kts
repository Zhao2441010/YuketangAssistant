import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
} else {
    println("key.properties not found. Please create it in the android directory.")
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_11)
    }
}

android {
    namespace = "com.anerycoft.yuketangassistant"
    // 插件子项目被根 build.gradle.kts 强制 compileSdk 37，保持一致
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.anerycoft.yuketangassistant"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        // 应用版本号固定为 1.0（pubspec 的 1.0.0+1 仅为 Dart 三段式格式要求）
        versionName = "1.1"

        // 只保留 arm64-v8a 原生库：`--target-platform android-arm64` 只剔掉
        // Flutter 引擎与 Dart 代码，插件 AAR 自带 .so（ML Kit libbarhopper_v3、
        // libdartjni、CameraX 的 image_processing_util_jni 等）仍会带 v7a/x86_64
        // 各一份白占 9MB+。放在 defaultConfig（而非 release）里才真正生效。
        ndk {
            abiFilters.addAll(listOf("arm64-v8a"))
        }
    }

    signingConfigs {
        create("release") {
            // 仅在提供了 key.properties 时配置正式签名；否则回退 debug 签名以便本地打包
            if (keystoreProperties.containsKey("keyAlias")) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    // 插件 AAR 里自带的 .so（ML Kit / CameraX / dartjni）不经过 ndk.abiFilters，
    // 需要在打包阶段按 glob 显式排除 v7a / x86_64，否则它们会各留一份白占体积。
    packaging {
        jniLibs {
            excludes += setOf(
                "**/lib/armeabi-v7a/*.so",
                "**/lib/x86_64/*.so",
            )
        }
    }


    buildTypes {
        release {
            signingConfig = if (keystoreProperties.containsKey("keyAlias"))
                signingConfigs.getByName("release")
            else
                signingConfigs.getByName("debug")
            
            // 启用代码混淆
            isMinifyEnabled = true
            isShrinkResources = true

            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            
            // 禁用 lint 检查以加快构建速度并避免文件锁定问题
            lint {
                checkDependencies = false
                abortOnError = false
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}
