package __PACKAGE__.core.auth

import __PACKAGE__.core.network.ApiEndpoint
import __PACKAGE__.core.network.HttpMethod
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

object AuthEndpoints {
    @Serializable
    private data class RefreshBody(val refreshToken: String)

    // Change the path and body to match your backend.
    fun refresh(refreshToken: String) = ApiEndpoint(
        path = "auth/refresh",
        method = HttpMethod.POST,
        body = Json.encodeToString(RefreshBody.serializer(), RefreshBody(refreshToken)),
        requiresAuth = false,
    )
}
