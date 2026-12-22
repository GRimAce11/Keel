package __PACKAGE__

import __PACKAGE__.core.common.AppError
import __PACKAGE__.core.common.UiState
import org.junit.Assert.assertEquals
import org.junit.Test

class UiStateTest {
    @Test
    fun loadedCarriesItsValue() {
        assertEquals(3, UiState.Loaded(3).value)
    }

    @Test
    fun failedCarriesItsError() {
        val state = UiState.Failed(AppError.Server(503))
        assertEquals(503, (state.error as AppError.Server).statusCode)
    }
}
