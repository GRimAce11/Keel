// keel:if exampleFeature
package __PACKAGE__.features

import __PACKAGE__.core.common.AppError
import __PACKAGE__.core.common.UiState
import __PACKAGE__.features.articles.data.ArticleRepository
import __PACKAGE__.features.articles.domain.Article
import __PACKAGE__.features.articles.presentation.ArticleListViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class ArticleListViewModelTest {

    /** A fake, so the test needs no network and no mocking library. */
    private class FakeRepository(private val result: () -> List<Article>) : ArticleRepository {
        override suspend fun articles() = result()
        override suspend fun article(id: Int) = result().first { it.id == id }
    }

    @Before
    fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())

    @After
    fun tearDown() = Dispatchers.resetMain()

    @Test
    fun showsWhatTheRepositoryReturns() {
        val articles = listOf(Article(id = 1, authorId = 1, title = "Title", body = "Body"))
        val viewModel = ArticleListViewModel(FakeRepository { articles })

        assertEquals(UiState.Loaded(articles), viewModel.uiState.value)
    }

    @Test
    fun showsAFailure() {
        val viewModel = ArticleListViewModel(FakeRepository { throw AppError.Offline() })

        assertTrue(viewModel.uiState.value is UiState.Failed)
    }
}
// keel:end
