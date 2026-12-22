package __PACKAGE__.core.network

import __PACKAGE__.core.common.AppError
import __PACKAGE__.core.common.AppLogger
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.serializer

interface ApiClient {
    suspend fun <T> send(endpoint: ApiEndpoint, deserializer: DeserializationStrategy<T>): T
}

/** `val user: User = client.send(endpoint)` */
suspend inline fun <reified T> ApiClient.send(endpoint: ApiEndpoint): T = send(endpoint, serializer<T>())

/** An [ApiClient] on the platform's own `HttpURLConnection`. */
class HttpApiClient(
    private val baseUrl: String,
    private val tokens: TokenProvider? = null,
    private val json: Json = Json { ignoreUnknownKeys = true },
) : ApiClient {

    private class Response(val status: Int, val body: String)

    override suspend fun <T> send(endpoint: ApiEndpoint, deserializer: DeserializationStrategy<T>): T =
        withContext(Dispatchers.IO) {
            val token = if (endpoint.requiresAuth) tokens?.accessToken() else null
            var response = performWithRetry(endpoint, token)

            // One refresh and one more try. A second 401 means the session is over.
            if (response.status == 401 && token != null && tokens != null) {
                if (tokens.refresh(token)) {
                    response = performWithRetry(endpoint, tokens.accessToken())
                }
                if (response.status == 401) tokens.signOut()
            }

            when (response.status) {
                in 200..299 -> try {
                    json.decodeFromString(deserializer, response.body)
                } catch (error: SerializationException) {
                    AppLogger.error("Could not decode ${endpoint.path}", error)
                    throw AppError.Unknown(error)
                }
                401 -> throw AppError.Unauthorized()
                else -> throw AppError.Server(response.status)
            }
        }

    /** Retries only requests that are safe to repeat. */
    private suspend fun performWithRetry(endpoint: ApiEndpoint, token: String?): Response {
        val attempts = if (endpoint.method.isIdempotent) 3 else 1
        var attempt = 1
        while (true) {
            try {
                val response = perform(endpoint, token)
                if (response.status !in RETRYABLE || attempt == attempts) return response
            } catch (error: IOException) {
                if (attempt == attempts) throw AppError.Offline(error)
            }
            delay(500L * attempt)
            attempt += 1
        }
    }

    private fun perform(endpoint: ApiEndpoint, token: String?): Response {
        val connection = URL(url(endpoint)).openConnection() as HttpURLConnection
        try {
            connection.requestMethod = endpoint.method.name
            connection.connectTimeout = 15_000
            connection.readTimeout = 30_000
            connection.setRequestProperty("Accept", "application/json")
            token?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
            endpoint.headers.forEach { (name, value) -> connection.setRequestProperty(name, value) }
            endpoint.body?.let { body ->
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json")
                connection.outputStream.use { it.write(body.toByteArray()) }
            }
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            return Response(status, stream?.bufferedReader()?.use { it.readText() }.orEmpty())
        } finally {
            connection.disconnect()
        }
    }

    private fun url(endpoint: ApiEndpoint): String {
        val query = endpoint.query.entries.joinToString("&") { (name, value) ->
            "${URLEncoder.encode(name, "UTF-8")}=${URLEncoder.encode(value, "UTF-8")}"
        }
        val address = baseUrl.trimEnd('/') + "/" + endpoint.path.trimStart('/')
        return if (query.isEmpty()) address else "$address?$query"
    }

    private companion object {
        val RETRYABLE = setOf(502, 503, 504)
    }
}
