plugins {
  id("io.github.takahirom.roborazzi") version "1.59.0"
  alias(libs.plugins.android.application)
  alias(libs.plugins.kotlin.compose)
  alias(libs.plugins.google.devtools.ksp)
  alias(libs.plugins.secrets)
  alias(libs.plugins.google.services)
  alias(libs.plugins.firebase.crashlytics)
}

android {
  namespace = "com.example"
  compileSdk { version = release(36) { minorApiLevel = 1 } }

  testOptions { unitTests { isIncludeAndroidResources = true } }

  defaultConfig {
    manifestPlaceholders["GOOGLE_MAPS_API_KEY"] = ""
    applicationId = "com.aistudio.sndmartvendor.vmrtxz"
    minSdk = 24
    targetSdk = 36
    // Play Store requires a higher versionCode for every uploaded release.
    versionCode = 15
    versionName = "1.2.1"

    testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
  }

  signingConfigs {
    // Release signing comes from the upload keystore. CI passes it via
    // -Pandroid.injected.signing.*; local builds can use KEYSTORE_PATH, STORE_PASSWORD,
    // KEY_ALIAS and KEY_PASSWORD. Without them the release build is left unsigned
    // (never signed with a debug key).
    create("release") {
      val keystorePath = System.getenv("KEYSTORE_PATH")
      val storePass = System.getenv("STORE_PASSWORD")
      if (keystorePath != null && storePass != null && file(keystorePath).exists()) {
        storeFile = file(keystorePath)
        storePassword = storePass
        keyAlias = System.getenv("KEY_ALIAS") ?: "upload"
        keyPassword = System.getenv("KEY_PASSWORD") ?: storePass
      }
    }
  }

  buildTypes {
    release {
      isMinifyEnabled = true
      isShrinkResources = true
      proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
      val releaseSigning = signingConfigs.getByName("release")
      if (releaseSigning.storeFile != null) {
        signingConfig = releaseSigning
      }
    }
  }
  compileOptions {
    sourceCompatibility = JavaVersion.VERSION_11
    targetCompatibility = JavaVersion.VERSION_11
  }
  buildFeatures {
    compose = true
    buildConfig = true
  }
  lint {
    checkReleaseBuilds = false
    abortOnError = false
  }
  dependenciesInfo {
    includeInApk = false
    includeInBundle = true
  }
}

// Secrets Gradle Plugin reads .env (falls back to .env.example) and exposes the values
// as BuildConfig fields and manifest placeholders (e.g. GOOGLE_MAPS_API_KEY).
secrets {
  propertiesFileName = ".env"
  defaultPropertiesFileName = ".env.example"
}

// Razorpay checkout asks for the LATEST standard-core; pinned like the customer and partner apps so the UPI option cannot vanish
// after a Razorpay release. Move on purpose, after testing UPI on a real phone.
configurations.all {
  resolutionStrategy.force("com.razorpay:standard-core:1.7.21", "com.razorpay:core:1.0.21")
}

dependencies {
  testImplementation(platform(libs.androidx.compose.bom))
  testImplementation("androidx.compose.ui:ui-test-junit4")
  debugImplementation("androidx.compose.ui:ui-test-manifest")
  testImplementation("androidx.test:core:1.7.0")
  testImplementation("androidx.test.ext:junit:1.3.0")
  testImplementation("org.robolectric:robolectric:4.16.1")
  testImplementation("io.github.takahirom.roborazzi:roborazzi:1.59.0")
  testImplementation("io.github.takahirom.roborazzi:roborazzi-compose:1.59.0")
  implementation(libs.razorpay.checkout)
  implementation(platform(libs.androidx.compose.bom))
  implementation(platform(libs.firebase.bom))
  implementation(libs.androidx.activity.compose)
  implementation(libs.androidx.compose.material.icons.core)
  implementation(libs.androidx.compose.material.icons.extended)
  implementation(libs.androidx.compose.material3)
  implementation(libs.androidx.compose.ui)
  implementation(libs.androidx.compose.ui.graphics)
  implementation(libs.androidx.compose.ui.tooling.preview)
  implementation(libs.androidx.core.ktx)
  implementation(libs.androidx.lifecycle.runtime.compose)
  implementation(libs.androidx.lifecycle.runtime.ktx)
  implementation(libs.androidx.lifecycle.viewmodel.compose)
  implementation(libs.coil.compose)
  implementation(libs.converter.moshi)
  implementation(libs.firebase.messaging)
  implementation(libs.firebase.crashlytics)
  implementation(libs.kotlinx.coroutines.android)
  implementation(libs.kotlinx.coroutines.core)
  implementation(libs.logging.interceptor)
  implementation(libs.moshi.kotlin)
  implementation(libs.okhttp)
  implementation(libs.play.services.location)
  implementation(libs.play.services.maps)
  implementation(libs.maps.compose)
  implementation(libs.play.app.update)
  implementation(libs.retrofit)
  testImplementation(libs.junit)
  // real org.json in local tests (Android's copy is only a stub there), for the JSON parsers
  testImplementation("org.json:json:20240303")
  debugImplementation(libs.androidx.compose.ui.tooling)
  "ksp"(libs.moshi.kotlin.codegen)
}
