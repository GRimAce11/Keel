package __PACKAGE__.features.articles.data

import __PACKAGE__.core.network.ApiEndpoint

object ArticleEndpoints {
    // The sample API is public. Delete `requiresAuth` once yours needs a token.
    val list = ApiEndpoint(path = "posts", requiresAuth = false)

    fun detail(id: Int) = ApiEndpoint(path = "posts/$id", requiresAuth = false)
}
