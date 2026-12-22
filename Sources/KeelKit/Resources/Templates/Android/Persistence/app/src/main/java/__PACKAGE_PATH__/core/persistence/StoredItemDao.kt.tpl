package __PACKAGE__.core.persistence

import androidx.room.Dao
import androidx.room.Query
import androidx.room.Upsert
import kotlinx.coroutines.flow.Flow

@Dao
interface StoredItemDao {
    @Query("SELECT * FROM items ORDER BY createdAt DESC")
    fun observeAll(): Flow<List<StoredItem>>

    @Upsert
    suspend fun save(item: StoredItem)

    @Query("DELETE FROM items WHERE id = :id")
    suspend fun delete(id: String)
}
