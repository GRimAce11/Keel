package __PACKAGE__.core.auth

import kotlinx.serialization.Serializable

@Serializable
data class AuthToken(val accessToken: String, val refreshToken: String)
