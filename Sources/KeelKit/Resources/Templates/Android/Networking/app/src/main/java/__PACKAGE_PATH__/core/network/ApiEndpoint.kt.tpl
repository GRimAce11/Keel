package __PACKAGE__.core.network

/** One request, described. Features declare theirs beside their repository. */
data class ApiEndpoint(
    val path: String,
    val method: HttpMethod = HttpMethod.GET,
    val query: Map<String, String> = emptyMap(),
    val headers: Map<String, String> = emptyMap(),
    /** JSON, already encoded. */
    val body: String? = null,
    val requiresAuth: Boolean = true,
)
