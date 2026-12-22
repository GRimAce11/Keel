package __PACKAGE__.core.network

enum class HttpMethod {
    GET, POST, PUT, PATCH, DELETE;

    /** Whether sending it twice does what sending it once does. */
    val isIdempotent: Boolean
        get() = this == GET || this == PUT || this == DELETE
}
