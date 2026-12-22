package __PACKAGE__.core.common

/** What a screen is showing. One value, so two states cannot be true at once. */
sealed interface UiState<out T> {
    data object Loading : UiState<Nothing>
    data class Loaded<T>(val value: T) : UiState<T>
    data class Failed(val error: AppError) : UiState<Nothing>
}
