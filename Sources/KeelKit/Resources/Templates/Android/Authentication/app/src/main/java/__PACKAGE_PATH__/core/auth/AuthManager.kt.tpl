package __PACKAGE__.core.auth

import __PACKAGE__.core.common.AppError
import __PACKAGE__.core.network.ApiClient
import __PACKAGE__.core.network.TokenProvider
import __PACKAGE__.core.network.send
import __PACKAGE__.core.storage.SecureStore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Owns the session: stores the tokens, refreshes them and signs out.
 *
 * @param client one without a token provider of its own, used to refresh.
 */
class AuthManager(
    private val store: SecureStore,
    private val client: ApiClient,
) : TokenProvider {

    private val refreshLock = Mutex()
    private val signedIn = MutableStateFlow(store.read(ACCESS) != null)
    val isSignedIn: StateFlow<Boolean> = signedIn.asStateFlow()

    /** False, and signed out, when the tokens could not be stored. */
    fun signIn(token: AuthToken): Boolean {
        val saved = store.write(ACCESS, token.accessToken) && store.write(REFRESH, token.refreshToken)
        if (!saved) {
            store.delete(ACCESS)
            store.delete(REFRESH)
        }
        signedIn.value = saved
        return saved
    }

    override suspend fun accessToken(): String? = store.read(ACCESS)

    override suspend fun refresh(rejected: String): Boolean = refreshLock.withLock {
        // Several requests can be refused at once. Only the first refreshes.
        val current = store.read(ACCESS)
        if (current != null && current != rejected) return@withLock true
        val refreshToken = store.read(REFRESH) ?: return@withLock false
        try {
            signIn(client.send<AuthToken>(AuthEndpoints.refresh(refreshToken)))
        } catch (error: AppError.Unauthorized) {
            false
        }
    }

    override suspend fun signOut() {
        store.delete(ACCESS)
        store.delete(REFRESH)
        signedIn.value = false
    }

    private companion object {
        const val ACCESS = "access_token"
        const val REFRESH = "refresh_token"
    }
}
