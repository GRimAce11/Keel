// Plugins are declared once here and applied in the modules that need them.
// Kotlin itself is built into the Android Gradle plugin from 9.0.
plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.compose.compiler) apply false
    alias(libs.plugins.kotlin.serialization) apply false
    // keel:if persistence
    alias(libs.plugins.ksp) apply false
    // keel:end
}
