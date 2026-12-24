pluginManagement {
    repositories {
        google()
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

// 连接能力的公共库，和本仓库放在同一个目录下
includeBuild("../../remote-link/android")

rootProject.name = "RemoteSync"
include(":app")
