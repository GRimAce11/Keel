package __PACKAGE__.features.articles.presentation

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import __PACKAGE__.core.common.AppError
import __PACKAGE__.core.common.UiState
import __PACKAGE__.features.articles.data.ArticleRepository
import __PACKAGE__.features.articles.domain.Article
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

class ArticleDetailViewModel(
    private val id: Int,
    private val repository: ArticleRepository,
) : ViewModel() {
    private val state = MutableStateFlow<UiState<Article>>(UiState.Loading)
    val uiState: StateFlow<UiState<Article>> = state.asStateFlow()

    init {
        load()
    }

    fun load() {
        state.value = UiState.Loading
        viewModelScope.launch {
            state.value = try {
                UiState.Loaded(repository.article(id))
            } catch (error: AppError) {
                UiState.Failed(error)
            }
        }
    }
}
