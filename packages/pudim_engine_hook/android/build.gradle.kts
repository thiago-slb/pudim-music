group = "io.github.thiagoslb.pudim.hook"
version = "1.0"

plugins {
    id("com.android.library")
}

android {
    namespace = "io.github.thiagoslb.pudim.hook"
    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        minSdk = 24
    }
}
