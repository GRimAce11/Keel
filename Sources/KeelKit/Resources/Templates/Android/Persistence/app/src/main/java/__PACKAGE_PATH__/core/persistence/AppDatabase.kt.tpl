package __PACKAGE__.core.persistence

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase

// Once the app has shipped, turn schema export on and write a migration for
// every version bump.
@Database(entities = [StoredItem::class], version = 1, exportSchema = false)
abstract class AppDatabase : RoomDatabase() {
    abstract fun storedItems(): StoredItemDao

    companion object {
        /** Call once and keep the result: each call opens another instance. */
        fun create(context: Context): AppDatabase =
            Room.databaseBuilder(context, AppDatabase::class.java, "app.db").build()
    }
}
