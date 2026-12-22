package __PACKAGE__.core.common

/**
 * Everything that can go wrong, in the app's own terms. Data sources translate
 * their failures into these, so screens never handle a library's exception.
 */
sealed class AppError(cause: Throwable? = null) : Exception(cause) {
    class Offline(cause: Throwable? = null) : AppError(cause)
    class Unauthorized : AppError()
    class Server(val statusCode: Int) : AppError()
    class Unknown(cause: Throwable? = null) : AppError(cause)
}
