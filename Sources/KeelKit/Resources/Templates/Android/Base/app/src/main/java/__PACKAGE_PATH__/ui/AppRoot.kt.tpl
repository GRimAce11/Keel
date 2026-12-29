package __PACKAGE__.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.lifecycle.viewmodel.navigation3.rememberViewModelStoreNavEntryDecorator
import androidx.navigation3.runtime.NavKey
import androidx.navigation3.runtime.entryProvider
import androidx.navigation3.runtime.rememberNavBackStack
import androidx.navigation3.runtime.rememberSaveableStateHolderNavEntryDecorator
import androidx.navigation3.ui.NavDisplay
import kotlinx.serialization.Serializable
// keel:if localization
import androidx.compose.ui.res.stringResource
import __PACKAGE__.R
// keel:end
// keel:if exampleFeature
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import __PACKAGE__.features.articles.presentation.ArticleDetailScreen
import __PACKAGE__.features.articles.presentation.ArticleDetailViewModel
import __PACKAGE__.features.articles.presentation.ArticleListScreen
import __PACKAGE__.features.articles.presentation.ArticleListViewModel
// keel:if dependencyInjection
import __PACKAGE__.__PROJECT_NAME__Application
// keel:else
import __PACKAGE__.core.config.AppEnvironment
import __PACKAGE__.core.network.HttpApiClient
import __PACKAGE__.features.articles.data.RemoteArticleRepository
// keel:if authentication
import __PACKAGE__.core.auth.AuthManager
import __PACKAGE__.core.storage.KeystoreSecureStore
// keel:end
// keel:end
// keel:end

/** Every place the app can be. A new screen starts with a key here. */
@Serializable
data object Home : NavKey

// keel:if exampleFeature
@Serializable
data class ArticleDetail(val id: Int) : NavKey

// keel:end
@Composable
fun AppRoot() {
    val backStack = rememberNavBackStack(Home)
    // keel:if exampleFeature
    val context = LocalContext.current.applicationContext
    // keel:if dependencyInjection
    val repository = remember { (context as __PROJECT_NAME__Application).container.articleRepository }
    // keel:else
    val repository = remember {
        // keel:if authentication
        val auth = AuthManager(KeystoreSecureStore(context), HttpApiClient(AppEnvironment.apiBaseUrl))
        RemoteArticleRepository(HttpApiClient(AppEnvironment.apiBaseUrl, tokens = auth))
        // keel:else
        RemoteArticleRepository(HttpApiClient(AppEnvironment.apiBaseUrl))
        // keel:end
    }
    // keel:end
    // keel:end

    Surface(Modifier.fillMaxSize()) {
        NavDisplay(
            backStack = backStack,
            onBack = { if (backStack.size > 1) backStack.removeLastOrNull() },
            // Gives each entry its own saved state and ViewModels, cleared when
            // the entry leaves the stack.
            entryDecorators = listOf(
                rememberSaveableStateHolderNavEntryDecorator(),
                rememberViewModelStoreNavEntryDecorator(),
            ),
            entryProvider = entryProvider {
                entry<Home> {
                    // keel:if exampleFeature
                    ArticleListScreen(
                        viewModel = viewModel(factory = viewModelFactory {
                            initializer { ArticleListViewModel(repository) }
                        }),
                        onSelect = { backStack.add(ArticleDetail(it)) },
                    )
                    // keel:else
                    Box(Modifier.fillMaxSize().safeDrawingPadding(), contentAlignment = Alignment.Center) {
                        // keel:if localization
                        Text(stringResource(R.string.home_message))
                        // keel:else
                        Text("Your app starts here.")
                        // keel:end
                    }
                    // keel:end
                }
                // keel:if exampleFeature
                entry<ArticleDetail> { key ->
                    ArticleDetailScreen(
                        viewModel = viewModel(factory = viewModelFactory {
                            initializer { ArticleDetailViewModel(key.id, repository) }
                        }),
                        // A second tap must not pop the screen underneath as well.
                        onBack = { if (backStack.lastOrNull() == key) backStack.removeLastOrNull() },
                    )
                }
                // keel:end
            },
        )
    }
}
