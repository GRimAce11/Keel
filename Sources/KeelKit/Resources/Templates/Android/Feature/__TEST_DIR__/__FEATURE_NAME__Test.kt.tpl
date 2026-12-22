// keel:if testing
package __FEATURE_PACKAGE__

import __FEATURE_PACKAGE__.domain.__FEATURE_NAME__
import org.junit.Assert.assertEquals
import org.junit.Test

class __FEATURE_NAME__Test {
    @Test
    fun keepsItsValues() {
        assertEquals("Title", __FEATURE_NAME__(id = "1", title = "Title").title)
    }
}
// keel:end
