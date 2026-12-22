package __PACKAGE__.features.articles.presentation

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import __PACKAGE__.core.common.UiState
import __PACKAGE__.features.articles.domain.Article
import __PACKAGE__.ui.EmptyView
import __PACKAGE__.ui.ErrorView
import __PACKAGE__.ui.LoadingView
// keel:if localization
import androidx.compose.ui.res.stringResource
import __PACKAGE__.R
// keel:end

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ArticleListScreen(viewModel: ArticleListViewModel, onSelect: (Int) -> Unit) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()

    Scaffold(
        topBar = {
            TopAppBar(title = {
                // keel:if localization
                Text(stringResource(R.string.articles_title))
                // keel:else
                Text("Articles")
                // keel:end
            })
        },
    ) { padding ->
        val modifier = Modifier.padding(padding)
        when (val current = state) {
            is UiState.Loading -> LoadingView(modifier)
            is UiState.Failed -> ErrorView(current.error, onRetry = viewModel::load, modifier)
            is UiState.Loaded ->
                if (current.value.isEmpty()) {
                    // keel:if localization
                    EmptyView(stringResource(R.string.articles_empty), modifier)
                    // keel:else
                    EmptyView("No articles yet.", modifier)
                    // keel:end
                } else {
                    ArticleList(current.value, onSelect, modifier)
                }
        }
    }
}

@Composable
private fun ArticleList(articles: List<Article>, onSelect: (Int) -> Unit, modifier: Modifier) {
    LazyColumn(modifier.fillMaxSize()) {
        items(articles, key = { it.id }) { article ->
            ListItem(
                headlineContent = { Text(article.title) },
                supportingContent = { Text(article.body, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                modifier = Modifier.clickable { onSelect(article.id) },
            )
            HorizontalDivider()
        }
    }
}
