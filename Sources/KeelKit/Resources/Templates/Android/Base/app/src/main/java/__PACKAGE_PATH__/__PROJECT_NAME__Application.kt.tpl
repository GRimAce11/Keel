package __PACKAGE__

import android.app.Application
// keel:if dependencyInjection
import __PACKAGE__.di.AppContainer
// keel:end

class __PROJECT_NAME__Application : Application() {
    // keel:if dependencyInjection
    /** Built once, for as long as the app runs. */
    val container: AppContainer by lazy { AppContainer(this) }
    // keel:end
}
