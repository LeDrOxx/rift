import org.gradle.internal.os.OperatingSystem

plugins {
    id("java")
    id("org.jetbrains.kotlin.jvm") version "2.2.21"
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.21"
    id("org.jetbrains.intellij.platform") version "2.10.4"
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
        create("PS", "2025.1") { useInstaller = false } // Maven zip; unpacking the macOS .dmg fails
        bundledPlugin("Git4Idea")
        bundledPlugin("org.jetbrains.plugins.terminal")
        composeUI()
        bundledModule("intellij.platform.jewel.foundation")
        bundledModule("intellij.platform.jewel.ui")
        bundledModule("intellij.platform.jewel.ideLafBridge")
    }
    compileOnly("com.google.code.gson:gson:2.10.1")

    testImplementation(kotlin("test"))
    testImplementation("org.junit.jupiter:junit-jupiter:5.11.4")
    testRuntimeOnly("org.junit.platform:junit-platform-launcher")
    testRuntimeOnly("junit:junit:4.13.2")
    testImplementation("com.google.code.gson:gson:2.10.1")
}

tasks.test {
    useJUnitPlatform()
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
            untilBuild = provider { null } // open-ended: install on any IDE from 2025.1 on
        }
    }
    pluginVerification {
        ides {
            create("PS", "2025.1") { useInstaller = false }
            // Set RIFT_VERIFY_IDE to a local IDE (e.g. Android Studio) to verify against it too.
            System.getenv("RIFT_VERIFY_IDE")?.let { local(it) }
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

// ./gradlew runLocalIde -PlocalIde="/Applications/Android Studio.app": sandbox run in an installed IDE.
intellijPlatformTesting.runIde.register("runLocalIde") {
    providers.gradleProperty("localIde").orNull?.let { localPath = file(it) }
}

intellijPlatformTesting.runIde.register("runIdeNative") {
    task { jvmArgumentProviders += CommandLineArgumentProvider { listOf("-Drift.chat.native=true") } }
}
