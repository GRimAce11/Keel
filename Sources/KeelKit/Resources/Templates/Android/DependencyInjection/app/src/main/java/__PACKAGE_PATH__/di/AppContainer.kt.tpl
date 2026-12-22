package __PACKAGE__.di

import android.content.Context
// keel:if networking
import __PACKAGE__.core.config.AppEnvironment
import __PACKAGE__.core.network.ApiClient
import __PACKAGE__.core.network.HttpApiClient
import __PACKAGE__.core.network.NetworkMonitor
// keel:end
// keel:if keychain
import __PACKAGE__.core.storage.KeystoreSecureStore
import __PACKAGE__.core.storage.SecureStore
// keel:end
// keel:if authentication
import __PACKAGE__.core.auth.AuthManager
// keel:end
// keel:if persistence
import __PACKAGE__.core.persistence.AppDatabase
// keel:end
// keel:if exampleFeature
import __PACKAGE__.features.articles.data.ArticleRepository
import __PACKAGE__.features.articles.data.RemoteArticleRepository
// keel:end

/**
 * The composition root: the one place that knows which implementation stands
 * behind each interface. Everything else receives what it needs.
 */
class AppContainer(context: Context) {
    private val appContext = context.applicationContext

    // keel:if keychain
    val secureStore: SecureStore by lazy { KeystoreSecureStore(appContext) }
    // keel:end

    // keel:if authentication
    val authManager: AuthManager by lazy {
        AuthManager(secureStore, HttpApiClient(AppEnvironment.apiBaseUrl))
    }
    // keel:end

    // keel:if networking
    val networkMonitor: NetworkMonitor by lazy { NetworkMonitor(appContext) }

    // keel:if authentication
    val apiClient: ApiClient by lazy { HttpApiClient(AppEnvironment.apiBaseUrl, tokens = authManager) }
    // keel:else
    val apiClient: ApiClient by lazy { HttpApiClient(AppEnvironment.apiBaseUrl) }
    // keel:end
    // keel:end

    // keel:if persistence
    val database: AppDatabase by lazy { AppDatabase.create(appContext) }
    // keel:end

    // keel:if exampleFeature
    val articleRepository: ArticleRepository by lazy { RemoteArticleRepository(apiClient) }
    // keel:end
}
