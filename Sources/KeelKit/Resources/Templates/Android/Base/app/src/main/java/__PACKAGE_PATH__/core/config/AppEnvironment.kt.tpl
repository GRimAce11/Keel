package __PACKAGE__.core.config

import __PACKAGE__.BuildConfig

/** Which backend this build talks to. Every host lives here. */
enum class AppEnvironment {
    Development,
    Production;

    companion object {
        val current: AppEnvironment = if (BuildConfig.DEBUG) Development else Production

        // keel:if exampleFeature
        // A public test API, so the project runs before you have a backend.
        // Replace both with your own hosts.
        val apiBaseUrl: String = when (current) {
            Development -> "https://jsonplaceholder.typicode.com"
            Production -> "https://jsonplaceholder.typicode.com"
        }
        // keel:else
        // TODO: replace with your own hosts.
        val apiBaseUrl: String = when (current) {
            Development -> "https://api.example.com"
            Production -> "https://api.example.com"
        }
        // keel:end
    }
}
