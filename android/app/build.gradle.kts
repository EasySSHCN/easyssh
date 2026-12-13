// EasySSH Android — :app 模块
// applicationId cn.easyssh.app / minSdk 26 / targetSdk 34（任务硬指标）。
// Compose BOM + Navigation-Compose + Material3 + WebView 终端 + biometric + security-crypto + workmanager。
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "cn.easyssh.app"
    compileSdk = 34

    defaultConfig {
        applicationId = "cn.easyssh.app"
        minSdk = 26
        targetSdk = 34
        versionCode = 5031000
        versionName = "5.3.10"
        // UniFFI 桥（crates/easyssh-android → libeasyssh_android.so）由 build-rust.ps1 产出后拷入 jniLibs。
        ndk {
            // SIZE_TRIM：不打包 .so 调试符号
            // 与 build-rust.ps1 的 -t 列表一致（模拟器 x86_64 调试 + 真机 arm64/armv7）。
            // ABI_RELEASE_ONLY：release 只打真机 ABI（x86_64 仅供模拟器 debug），显著减小分发包体积
            abiFilters += if (gradle.startParameter.taskNames.any { it.contains("Release", true) }) {
                listOf("arm64-v8a", "armeabi-v7a")
            } else {
                listOf("arm64-v8a", "armeabi-v7a", "x86_64")
            }
        }
    }

    signingConfigs {
        create("release") {
            // release 走环境变量注入 keystore 路径（任务规格）；变量缺失 → 回退 debug 签名出可安装 release 包。
            val ksPath = System.getenv("EASYSSH_KEYSTORE_PATH")
            val ksPassword = System.getenv("EASYSSH_KEYSTORE_PASSWORD")
            val ksAlias = System.getenv("EASYSSH_KEY_ALIAS")
            val ksKeyPassword = System.getenv("EASYSSH_KEY_PASSWORD")
            // RELEASE_SIGNING_REQUIRED：正式包必须用生产 keystore；缺材料时显式失败，禁止回落 debug 签名
            val releaseTaskRequested = gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
            if (releaseTaskRequested && (ksPath == null || !file(ksPath).exists() || ksPassword == null || ksAlias == null || ksKeyPassword == null)) {
                throw GradleException(
                    "缺少生产签名材料：需设置 EASYSSH_KEYSTORE_PATH / EASYSSH_KEYSTORE_PASSWORD / EASYSSH_KEY_ALIAS / EASYSSH_KEY_PASSWORD（见 docs/release-signing-requirements.md）"
                )
            }
            if (ksPath != null && file(ksPath).exists()) {
                storeFile = file(ksPath)
                storePassword = ksPassword
                keyAlias = ksAlias
                keyPassword = ksKeyPassword
            } else {
                // 回退：与 debug 同一 keystore（CI 烟测可安装）
                val debugStore = file(System.getProperty("user.home") + "/.android/debug.keystore")
                if (debugStore.exists()) {
                    storeFile = debugStore
                    storePassword = "android"
                    keyAlias = "androiddebugkey"
                    keyPassword = "android"
                }
            }
        }
    }

    buildTypes {
        debug {
            isMinifyEnabled = false // SIZE_TRIM：R8 会破坏 Compose 反射面，暂不开启；靠 strip/ABI/shrinkResources 控体积
        }
        release {
            isMinifyEnabled = false // SIZE_TRIM：R8 会破坏 Compose 反射面，暂不开启；靠 strip/ABI/shrinkResources 控体积
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            val releaseCfg = signingConfigs.getByName("release")
            // keystore 缺失时保留 debug 签名（出可安装包），有 release 配置则切换。
            signingConfig = if (releaseCfg.storeFile != null) releaseCfg else signingConfigs.getByName("debug")
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
    // Kotlin 2.x：compose 编译器由 org.jetbrains.kotlin.plugin.compose 管理，无需 composeOptions。

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
        // 全局 opt-in：ad-ui 页面使用 Material3 实验性 API（ModalBottomSheet/TopAppBar 等）
        // 与 foundation 实验手势 API；模块级放开避免逐函数 @OptIn 遗漏。
        freeCompilerArgs += listOf(
            "-opt-in=androidx.compose.material3.ExperimentalMaterial3Api",
            "-opt-in=androidx.compose.foundation.ExperimentalFoundationApi",
        )
    }
    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
        // UniFFI/JNI so 不做压缩对齐干预，AGP 默认即可。
    }
}

dependencies {
    // —— Compose（BOM 统一版本）——
    val composeBom = platform("androidx.compose:compose-bom:2024.10.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    // ad-ui 仅用 filled 基础图标集（Add/Home/List/Person/Build/MoreVert/Search…），icons-core 覆盖。
    implementation("androidx.compose.material:material-icons-core")
    debugImplementation("androidx.compose.ui:ui-tooling")

    // —— Navigation ——
    implementation("androidx.navigation:navigation-compose:2.8.3")

    // —— Activity / Fragment / Lifecycle ——
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.fragment:fragment-ktx:1.8.5") // BiometricPrompt 需要 FragmentActivity
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")

    // —— 安全存储 ——
    implementation("androidx.datastore:datastore-preferences:1.1.1")
    implementation("androidx.security:security-crypto:1.1.0-alpha06") // EncryptedSharedPreferences/EncryptedFile

    // —— 生物识别 ——
    implementation("androidx.biometric:biometric:1.1.0")

    // —— 后台任务（传输队列调度；长传走 ForegroundService） ——
    implementation("androidx.work:work-runtime-ktx:2.9.1")

    // —— 协程 ——
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")

    // —— UniFFI 生成层运行时（uniffi.easyssh_android.kt import com.sun.jna.*）——
    // Android 必须用 @aar 变体（含 libjnidispatch.so）；与 uniffi 0.28 模板兼容的最低线 5.x
    implementation("net.java.dev.jna:jna:5.14.0@aar")
}
