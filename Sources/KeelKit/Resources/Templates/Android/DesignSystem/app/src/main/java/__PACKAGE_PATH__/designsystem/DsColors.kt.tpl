package __PACKAGE__.designsystem

import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.ui.graphics.Color

/** The brand's colours, used where the wallpaper's are unavailable. */
object DsColors {
    val light = lightColorScheme(primary = Color(0xFF1F3A5F), secondary = Color(0xFF4F6D8F))
    val dark = darkColorScheme(primary = Color(0xFFA9C7FF), secondary = Color(0xFFBBC7DB))
}
