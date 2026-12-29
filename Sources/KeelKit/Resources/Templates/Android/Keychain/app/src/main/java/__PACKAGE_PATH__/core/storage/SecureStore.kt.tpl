package __PACKAGE__.core.storage

/** Small secrets: tokens and keys, not documents. */
interface SecureStore {
    fun read(key: String): String?
    /** False when the value could not be stored. */
    fun write(key: String, value: String): Boolean
    fun delete(key: String)
}
