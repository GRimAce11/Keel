package __PACKAGE__.features.articles.presentation

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import __PACKAGE__.core.common.UiState
import __PACKAGE__.ui.ErrorView
import __PACKAGE__.ui.LoadingView
// keel:if localization
import androidx.compose.ui.res.stringResource
import __PACKAGE__.R
// keel:end

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ArticleDetailScreen(viewModel: ArticleDetailViewModel, onBack: () -> Unit) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    // keel:if localization
                    Text(stringResource(R.string.article_title))
                    // keel:else
                    Text("Article")
                    // keel:end
                },
                navigationIcon = {
                    TextButton(onClick = onBack) {
                        // keel:if localization
                        Text(stringResource(R.string.back))
                        // keel:else
                        Text("Back")
                        // keel:end
                    }
                },
            )
        },
    ) { padding ->
        val modifier = Modifier.padding(padding)
        when (val current = state) {
            is UiState.Loading -> LoadingView(modifier)
            is UiState.Failed -> ErrorView(current.error, onRetry = viewModel::load, modifier)
            is UiState.Loaded -> Column(
                modifier = modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(current.value.title, style = MaterialTheme.typography.headlineSmall)
                Text(current.value.body, style = MaterialTheme.typography.bodyLarge)
            }
        }
    }
}
