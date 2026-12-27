package io.github.lnikitin.asterleo.core

import java.io.File
import java.io.FileOutputStream

/** The data file and the key. All parts of the app run in one process and share one [Storage]. */
class Storage(internal val directory: File, private val vault: Vault, time: () -> Long = System::currentTimeMillis) {
    private val file = File(directory, "asterleo.json")
    private val spare = File(directory, "asterleo.json.bak")
    private val writing = Any()
    private var saved: Database

    /** The latest data. It does not change any more: an edit puts a new database here. */
    @Volatile
    var db: Database
        private set

    /** Null until the first sync on the first device of an account, or until the user has entered the recovery code. */
    @Volatile
    var keys: Keys? = vault.load()?.let(::Keys)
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

    fun keep(keys: Keys?) {
        vault.save(keys?.secret)
        this.keys = keys
    }

    fun signIn(s: SignIn) {
        if (!db.hasAccount || s.server != db.server || s.username != db.username) signOut() // the key is not of this account
        edit { signedIn(s.server, s.username, s.token) }
    }

    fun signOut() {
        edit { signOut() }
        keep(null)
        File(directory, "files").deleteRecursively()
    }

    /** Returns false if the disk is full: the change stays in memory and the next call tries again. */
    fun save(): Boolean = synchronized(writing) {
        val now = db
        if (now === saved) return true
        runCatching {
            directory.mkdirs()
            val temporary = File(directory, "asterleo.json.tmp")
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
