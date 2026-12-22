package __PACKAGE__.core.common

import android.util.Log
import __PACKAGE__.BuildConfig

/** Debug builds only, so nothing is written to a user's device log. */
object AppLogger {
    fun debug(message: String) {
        if (BuildConfig.DEBUG) Log.d("__PROJECT_NAME__", message)
    }

    fun error(message: String, cause: Throwable? = null) {
        if (BuildConfig.DEBUG) Log.e("__PROJECT_NAME__", message, cause)
    }
}
