package __PACKAGE__.core.storage

/** Small secrets: tokens and keys, not documents. */
interface SecureStore {
    fun read(key: String): String?
    fun write(key: String, value: String)
    fun delete(key: String)
}
