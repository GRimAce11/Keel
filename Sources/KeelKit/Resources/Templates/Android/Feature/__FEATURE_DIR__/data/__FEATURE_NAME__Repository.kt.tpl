package __FEATURE_PACKAGE__.data

import __FEATURE_PACKAGE__.domain.__FEATURE_NAME__
// keel:if networking
import __API_PACKAGE__.ApiClient
// keel:end

/** The only part of the feature that knows where its values come from. */
interface __FEATURE_NAME__Repository {
    suspend fun items(): List<__FEATURE_NAME__>
}

// keel:if networking
class Default__FEATURE_NAME__Repository(private val apiClient: ApiClient) : __FEATURE_NAME__Repository {
    // Replace with a real endpoint: decode a DTO here and map it, which keeps
    // the API's shape out of the rest of the app.
    override suspend fun items(): List<__FEATURE_NAME__> = emptyList()
}
// keel:else
class Default__FEATURE_NAME__Repository : __FEATURE_NAME__Repository {
    // Load from wherever this feature's data lives.
    override suspend fun items(): List<__FEATURE_NAME__> = emptyList()
}
// keel:end
