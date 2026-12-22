package __PACKAGE__.features.articles.data

import __PACKAGE__.core.network.ApiClient
import __PACKAGE__.core.network.send
import __PACKAGE__.features.articles.domain.Article

/** Screens ask this for articles and do not know where they come from. */
interface ArticleRepository {
    suspend fun articles(): List<Article>
    suspend fun article(id: Int): Article
}

class RemoteArticleRepository(private val apiClient: ApiClient) : ArticleRepository {
    override suspend fun articles(): List<Article> =
        apiClient.send<List<ArticleDto>>(ArticleEndpoints.list).map { it.toArticle() }

    override suspend fun article(id: Int): Article =
        apiClient.send<ArticleDto>(ArticleEndpoints.detail(id)).toArticle()
}
