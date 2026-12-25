package io.github.lnikitin.runleo.core

import java.io.File
import java.io.FileOutputStream

/** The data file. All parts of the app run in one process and share one [Storage]. */
class Storage(private val directory: File, time: () -> Long = System::currentTimeMillis) {
    private val file = File(directory, "runleo.json")
    private val spare = File(directory, "runleo.json.bak")
    private val writing = Any()
    private var saved: Database

    /** The latest data. It does not change any more: an edit puts a new database here. */
    @Volatile
    var db: Database
        private set

    init {
        // If the file is damaged (the battery ran out, for example), the previous copy is used.
        db = sequenceOf(file, spare).firstNotNullOfOrNull { f -> runCatching { f.readText() }.getOrNull()?.let(Database::decode) } ?: Database()
        db.time = time
        saved = db
    }

    /** Runs [body] on a copy of the latest data. The change is visible at once; [save] writes it to the file. */
    @Synchronized
    fun <T> edit(body: Database.() -> T): T {
        val new = db.copy()
        val result = new.body()
        if (new.touched) {
            new.touched = false
            db = new
        }
        return result
    }

    /** Returns false if the disk is full: the change stays in memory and the next call tries again. */
    fun save(): Boolean = synchronized(writing) {
        val now = db
        if (now === saved) return true
        runCatching {
            directory.mkdirs()
            val temporary = File(directory, "runleo.json.tmp")
            FileOutputStream(temporary).use {
                it.write(now.encode().toByteArray())
                it.fd.sync()
            }
            file.renameTo(spare)
            check(temporary.renameTo(file))
            saved = now
        }.isSuccess
    }
}
