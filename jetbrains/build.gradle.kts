import org.gradle.internal.os.OperatingSystem

plugins {
    id("java")
    id("org.jetbrains.kotlin.jvm") version "2.0.21"
    id("org.jetbrains.intellij.platform") version "2.2.1"
}

group = "dev.rift"
version = "0.1.0"

repositories {
    mavenCentral()
    intellijPlatform {
        defaultRepositories()
    }
}

dependencies {
    intellijPlatform {
        create("PS", "2025.1")
        bundledPlugin("Git4Idea")
        bundledPlugin("org.jetbrains.plugins.terminal")
    }
    compileOnly("com.google.code.gson:gson:2.10.1")
}

kotlin {
    jvmToolchain(21)
}

intellijPlatform {
    buildSearchableOptions = false
    pluginConfiguration {
        id = "dev.rift.jetbrains"
        name = "Rift"
        version = project.version.toString()
        ideaVersion {
            sinceBuild = "251"
        }
    }
    pluginVerification {
        ides {
            ide("PS", "2025.1")
        }
    }
}

val isWin = OperatingSystem.current().isWindows
val npmCmd = if (isWin) "npm.cmd" else "npm"

val buildVscode = tasks.register<Exec>("buildVscode") {
    workingDir = file("../vscode")
    commandLine(npmCmd, "run", "build")
}

val copyWebview = tasks.register("copyWebview") {
    dependsOn(buildVscode)
    doLast {
        val webviewResDir = file("src/main/resources/webview")
        val metaInfDir = file("src/main/resources/META-INF")
        val iconsDir = file("src/main/resources/icons")
        webviewResDir.mkdirs()
        metaInfDir.mkdirs()
        iconsDir.mkdirs()

        copy {
            from("../vscode/dist/webview.js")
            from("../vscode/dist/style.css")
            from("../vscode/media/rift.svg")
            into(webviewResDir)
        }
        copy {
            from("../vscode/media/rift.svg")
            into(iconsDir)
        }
        copy {
            from("../vscode/media/rift.svg") {
                rename { "pluginIcon.svg" }
            }
            into(metaInfDir)
        }
    }
}

tasks.named("processResources") {
    dependsOn(copyWebview)
}
