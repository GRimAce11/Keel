package __PACKAGE__.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import __PACKAGE__.core.common.AppError
// keel:if localization
import androidx.compose.ui.res.stringResource
import __PACKAGE__.R
// keel:end

@Composable
fun LoadingView(modifier: Modifier = Modifier) {
    Centered(modifier) { CircularProgressIndicator() }
}

@Composable
fun EmptyView(message: String, modifier: Modifier = Modifier) {
    Centered(modifier) { Text(message, textAlign = TextAlign.Center) }
}

@Composable
fun ErrorView(error: AppError, onRetry: () -> Unit, modifier: Modifier = Modifier) {
    Centered(modifier) {
        Text(error.userMessage(), textAlign = TextAlign.Center)
        Button(onClick = onRetry) {
            // keel:if localization
            Text(stringResource(R.string.retry))
            // keel:else
            Text("Retry")
            // keel:end
        }
    }
}

@Composable
private fun AppError.userMessage(): String = when (this) {
    // keel:if localization
    is AppError.Offline -> stringResource(R.string.error_offline)
    is AppError.Unauthorized -> stringResource(R.string.error_unauthorized)
    is AppError.Server -> stringResource(R.string.error_server)
    is AppError.Unknown -> stringResource(R.string.error_unknown)
    // keel:else
    is AppError.Offline -> "You appear to be offline."
    is AppError.Unauthorized -> "Please sign in again."
    is AppError.Server -> "The server could not complete the request."
    is AppError.Unknown -> "Something went wrong."
    // keel:end
}

@Composable
private fun Centered(modifier: Modifier, content: @Composable () -> Unit) {
    Column(
        modifier = modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        content()
    }
}
