package __PACKAGE__.designsystem

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import java.io.IOException
import java.net.URL
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Holds at most an eighth of the app's memory. */
private val cache = object : LruCache<String, Bitmap>((Runtime.getRuntime().maxMemory() / 8).toInt()) {
    override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
}

private suspend fun load(url: String): Bitmap? = withContext(Dispatchers.IO) {
    cache.get(url) ?: try {
        URL(url).openStream().use(BitmapFactory::decodeStream)?.also { cache.put(url, it) }
    } catch (error: IOException) {
        null
    }
}

/**
 * A remote image with a placeholder. It decodes at full size, so use it for
 * images already sized for a phone.
 */
@Composable
fun DsAsyncImage(url: String, contentDescription: String?, modifier: Modifier = Modifier) {
    val bitmap by produceState<Bitmap?>(initialValue = cache.get(url), url) { value = load(url) }
    val image = bitmap

    if (image == null) {
        Box(modifier.shimmer())
    } else {
        Image(image.asImageBitmap(), contentDescription, modifier, contentScale = ContentScale.Crop)
    }
}
