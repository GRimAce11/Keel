package __PACKAGE__.core.network

/**
 * What the client needs from whoever signs the user in. Declared here so
 * networking does not depend on authentication.
 */
interface TokenProvider {
    suspend fun accessToken(): String?

    /**
     * Replaces [rejected], the token the server just refused. Returns false when
     * the user has to sign in again.
     */
    suspend fun refresh(rejected: String): Boolean

    suspend fun signOut()
}
