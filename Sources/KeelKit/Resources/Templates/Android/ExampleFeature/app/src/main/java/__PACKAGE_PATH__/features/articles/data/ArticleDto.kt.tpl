package __PACKAGE__.features.articles.data

import __PACKAGE__.features.articles.domain.Article
import kotlinx.serialization.Serializable

/** The wire format, kept apart so a change in the API changes only this file. */
@Serializable
data class ArticleDto(val id: Int, val userId: Int, val title: String, val body: String) {
    fun toArticle() = Article(id = id, authorId = userId, title = title.trim(), body = body.trim())
}
