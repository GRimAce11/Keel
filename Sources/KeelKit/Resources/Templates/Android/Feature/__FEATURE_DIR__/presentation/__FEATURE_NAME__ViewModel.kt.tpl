package __FEATURE_PACKAGE__.presentation

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import __FEATURE_PACKAGE__.data.__FEATURE_NAME__Repository
import __FEATURE_PACKAGE__.domain.__FEATURE_NAME__
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

sealed interface __FEATURE_NAME__UiState {
    data object Loading : __FEATURE_NAME__UiState
    data class Loaded(val items: List<__FEATURE_NAME__>) : __FEATURE_NAME__UiState
    data object Failed : __FEATURE_NAME__UiState
}

class __FEATURE_NAME__ViewModel(private val repository: __FEATURE_NAME__Repository) : ViewModel() {
    private val state = MutableStateFlow<__FEATURE_NAME__UiState>(__FEATURE_NAME__UiState.Loading)
    val uiState: StateFlow<__FEATURE_NAME__UiState> = state.asStateFlow()

    init {
        load()
    }

    fun load() {
        state.value = __FEATURE_NAME__UiState.Loading
        viewModelScope.launch {
            state.value = try {
                __FEATURE_NAME__UiState.Loaded(repository.items())
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                __FEATURE_NAME__UiState.Failed
            }
        }
    }
}
