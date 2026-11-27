import java.net.URI
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
// Explicit test distribution only. The protected host signs the unsigned pilot APK.
val pilotBuild = providers.gradleProperty("tatuzinPilot").orNull == "true"
val keystorePropertiesFile = rootProject.file("keystore.properties")

if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use(keystoreProperties::load)
}

gradle.taskGraph.whenReady {
    val releasePackageTaskRequested = allTasks.any { task ->
        val taskName = task.name.lowercase()
        taskName.contains("release") &&
            (taskName.startsWith("assemble") ||
                taskName.startsWith("bundle") ||
                taskName.startsWith("package"))
    }
    if (releasePackageTaskRequested) {
        val defines = providers.gradleProperty("dart-defines").orNull.orEmpty()
            .split(",").filter(String::isNotBlank)
            .associate { String(Base64.getDecoder().decode(it), Charsets.UTF_8)
                .let { define -> define.substringBefore("=") to define.substringAfter("=") } }
        val pilotDefine = defines["TATUZIN_PILOT"] == "true"
        if (pilotDefine != pilotBuild) {
            throw GradleException("O pacote piloto e TATUZIN_PILOT=true precisam ser usados juntos.")
        }
        val officialPilot = defines["TATUZIN_PILOT_OFFICIAL"] == "true"
        val rawUrl = defines["TATUZIN_API_BASE_URL"].orEmpty().trim().trimEnd('/')
        if (officialPilot) {
            if (!pilotBuild || rawUrl != "https://api.tatuzin.com.br/api") {
                throw GradleException("O piloto oficial exige o pacote piloto e a API oficial do Tatuzin.")
            }
        } else if (pilotBuild) {
            val configuredUrl = rawUrl.removeSuffix("/api")
            val endpoint = runCatching { URI(configuredUrl) }.getOrNull()
            val host = endpoint?.host?.lowercase()?.trimEnd('.')
            val isolatedHttps = endpoint?.scheme == "https" && !host.isNullOrBlank() &&
                host != "tatuzin.com.br" && !host.endsWith(".tatuzin.com.br") &&
                endpoint.rawUserInfo == null && endpoint.rawPath.isEmpty() &&
                endpoint.rawQuery == null && endpoint.rawFragment == null
            if (configuredUrl != "http://127.0.0.1:45870" && !isolatedHttps) {
                throw GradleException("Informe um endpoint isolado para o APK piloto.")
            }
        }
    }
    if (releasePackageTaskRequested && !pilotBuild && !keystorePropertiesFile.exists()) {
        throw GradleException(
            "Release Android sem keystore.properties foi bloqueado. " +
                "Configure a assinatura release ou use Google Play App Signing antes de gerar o artefato."
        )
    }
}

android {
    namespace = "br.com.tatuzin.gestao"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "br.com.tatuzin.gestao"
        if (pilotBuild) {
            applicationIdSuffix = ".pilot2"
            versionNameSuffix = "-pilot"
        }
        manifestPlaceholders["appLabel"] = if (pilotBuild) "Tatuzin Piloto 2" else "@string/app_name"
        manifestPlaceholders["networkSecurityConfig"] =
            if (pilotBuild) "@xml/pilot_network_security" else "@xml/release_network_security"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            if (pilotBuild) {
                signingConfig = null
            } else if (keystorePropertiesFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

flutter {
    source = "../.."
}
