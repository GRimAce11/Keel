package __PACKAGE__.ui.theme

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
// keel:if designSystem
import __PACKAGE__.designsystem.DsColors
import __PACKAGE__.designsystem.DsTypography
// keel:end

@Composable
fun AppTheme(darkTheme: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    // Android 12 and later take their colours from the user's wallpaper.
    val colorScheme = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
            val context = LocalContext.current
            if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        }
        // keel:if designSystem
        darkTheme -> DsColors.dark
        else -> DsColors.light
        // keel:else
        darkTheme -> darkColorScheme()
        else -> lightColorScheme()
        // keel:end
    }

    // keel:if designSystem
    MaterialTheme(colorScheme = colorScheme, typography = DsTypography, content = content)
    // keel:else
    MaterialTheme(colorScheme = colorScheme, content = content)
    // keel:end
}
