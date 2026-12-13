// EasySSH Android — settings.gradle.kts
// 对齐 docs/mobile-ui-design.md §8 技术路线（UniFFI → Kotlin + Compose + WebView/xterm.js）。
// 骨架阶段仅挂 :app；后续可拆 :bridge（uniffi 生成物）/ :feature/*（对齐 Jmail 05 §2 模式）。
pluginManagement {
    repositories {
        google {
            content {
                includeGroupByRegex("com\\.android.*")
                includeGroupByRegex("com\\.google.*")
                includeGroupByRegex("androidx.*")
            }
        }
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "easyssh-android"
include(":app")
