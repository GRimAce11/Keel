package __PACKAGE__.core.persistence

import androidx.room.Entity
import androidx.room.PrimaryKey

/** An example row. Replace it with your own entities. */
@Entity(tableName = "items")
data class StoredItem(
    @PrimaryKey val id: String,
    val title: String,
    val createdAt: Long = System.currentTimeMillis(),
)
