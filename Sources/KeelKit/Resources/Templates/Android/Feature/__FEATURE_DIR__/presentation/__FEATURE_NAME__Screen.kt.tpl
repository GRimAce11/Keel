package __FEATURE_PACKAGE__.presentation

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
// keel:if lifecycleCompose
import androidx.lifecycle.compose.collectAsStateWithLifecycle
// keel:else
import androidx.compose.runtime.collectAsState
// keel:end

@Composable
fun __FEATURE_NAME__Screen(viewModel: __FEATURE_NAME__ViewModel, modifier: Modifier = Modifier) {
    // keel:if lifecycleCompose
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    // keel:else
    val state by viewModel.uiState.collectAsState()
    // keel:end

    Column(
        modifier = modifier.fillMaxSize().safeDrawingPadding(),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        when (val current = state) {
            is __FEATURE_NAME__UiState.Loading -> CircularProgressIndicator()
            is __FEATURE_NAME__UiState.Failed -> Button(onClick = viewModel::load) { Text("Retry") }
            is __FEATURE_NAME__UiState.Loaded ->
                if (current.items.isEmpty()) {
                    Text("Nothing here yet.")
                } else {
                    LazyColumn(Modifier.fillMaxSize()) {
                        items(current.items, key = { it.id }) { item ->
                            ListItem(headlineContent = { Text(item.title) })
                        }
                    }
                }
        }
    }
}
