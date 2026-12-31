package io.github.lnikitin.asterleo.core

/** A shared list as somebody sees it who only has the link. [tasks] are the open ones. */
class Look internal constructor(val link: Link, val name: String, val people: List<String>, val tasks: List<TaskItem>, internal val store: RowStore)

/** Who has access to a shared list, as the server says, the owner first. [open]: whoever has the link can join. */
class Members(val people: List<Member>, val open: Boolean) {
    class Member(val id: String, val name: String, val isOwner: Boolean, val isMe: Boolean)
}

/**
 * What a device does with shared lists. All this needs a connection, and all calls block. The server side is
 * rust/server/src/spaces.rs.
 */
class Sharing internal constructor(private val syncer: Syncer, private val storage: Storage) {
    private val who get() = Who.Token(storage.db.token)
    private fun space(list: String, action: String = "", body: Row? = null) = syncer.api().call(if (action.isEmpty()) "spaces/$list" else "spaces/$list/$action", body, who)

    /** An edit after a request, unless the user has signed out in the meantime */
    private fun edit(start: Database, body: Database.() -> Unit) = storage.edit { if (token == start.token) body() }

    /** The rows that go together with a request, so that nobody ever sees the list without them */
    private fun first(keys: Keys, people: List<Row>, list: Row? = null) = (people.map { Table.PEOPLE to it } + listOfNotNull(list?.let { Table.LISTS to it }))
        .map { (t, r) -> row("id" to keys.name(t, r["id"].string!!), "rev" to 0, "data" to keys.seal(t, r)) }

    /** With which a member introduces themselves: to whom a new secret is sealed, and how they are called */
    private fun card(db: Database, member: String, name: String, key: String): Row {
        val now = db.time() + db.clock
        return row("id" to member, "name" to name, "key" to key, "deleted" to false, "created_at" to now, "updated_at" to now)
    }

    private fun members(info: Row) = info["members"].array.orEmpty().mapNotNull { it.string }

    // Part of the sync

    /** The server hears that the user has left a list or does not share it any more. */
    internal fun passOnLeaving() {
        val db = storage.db
        for (list in db.main.all(Table.SPACES).filter { it.deleted && it.row["done"].bool == false }.map { it.id }.sorted()) {
            space(list, "leave", emptyMap())
            edit(db) { write(null, Table.SPACES, list, row("done" to true)) }
        }
    }

    /** False if the list is not here any more or cannot be synced now */
    internal fun sync(list: String, check: Boolean): Boolean {
        repeat(4) {
            val db = storage.db
            try {
                return syncer.exchange(list, check)
            } catch (_: ApiException.NeedsKey) {
                if (!repair(list, known = true)) return false
            } catch (e: ApiException.Server) {
                when (e.status) {
                    410 -> return false.also { edit(db) { forget(list, done = true) } }
                    404 -> if (!repair(list, known = false)) return false
                    else -> throw e
                }
            }
        }
        return false
    }

    /** Whether the server has done it */
    private fun tried(request: () -> Unit): Boolean = try {
        request()
        true
    } catch (e: ApiException) { if (e is ApiException.Offline) throw e else false }

    /** The server does not know the list or the member, or it has another key. True if it is worth trying again. */
    private fun repair(list: String, known: Boolean): Boolean {
        val db = storage.db
        val s = db.shared[list] ?: return false
        val mine = db.main.live(Table.SPACES, list)?.row ?: return false
        val member = mine["member"].string.orEmpty()
        val owner = mine["owner"].bool == true
        val epoch = mine["epoch"].long ?: 1
        val me = (s.store.row(Table.PEOPLE, member) ?: card(db, member, "", mine["public"].string.orEmpty())) + row("deleted" to false)
        // Without it this device has never seen the list, and another one has to make it again.
        val shared = s.store.row(Table.LISTS, list)
        val create = { syncer.api().call("spaces", row("id" to list, "member" to member, "key" to s.keys.check, "epoch" to epoch, "word" to s.keys.word, "items" to first(s.keys, listOf(me), shared)), who); Unit }
        if (!known) {
            // It was restored from a copy that is older than the list or than the member.
            if (owner && shared == null) return false
            val done = tried { if (owner) create() else space(list, "join", row("word" to s.keys.word, "member" to member, "items" to first(s.keys, listOf(me)))) }
            if (done) edit(db) {
                store(list)?.startOver()
                touched = true
            }
            return done // the owner has to be first; until then the list stays as it is
        }
        val info = try { space(list) } catch (_: ApiException.Server) { return true } // it is gone, and the next attempt finds that out
        if (info["key"].string == s.keys.check) return true
        val there = info["epoch"].long ?: 0
        if (there < epoch) {
            // The copy is older than the present key.
            if (!owner || shared == null) return false
            changeKey(list, info, s.keys, epoch, members(info).filter { s.store.entity(Table.PEOPLE, it)?.deleted == true })
            return true
        }
        val sealer = info["sealer"].string.orEmpty()
        val public = if (sealer == mine["keeper"].string) mine["keeper_key"].string else s.store.row(Table.PEOPLE, sealer)?.get("key").string
        val envelope = info["envelope"].string
        val secret = envelope?.let { Pocket.open(mine["private"].string.orEmpty(), public.orEmpty(), list, info["key"].string.orEmpty(), it) }
        if (secret != null) {
            edit(db) { newSecret(list, secret, there) }
            return true
        }
        // Two devices of the owner have begun to share the list at the same moment, and nothing is in it yet.
        val settled = owner && shared != null && envelope == null && tried(create)
        edit(db) { if (this.shared[list]?.keys === s.keys) lock(list, !settled) }
        return settled
    }

    private fun changeKey(list: String, info: Row, keys: Keys, epoch: Long, remove: List<String>) {
        val db = storage.db
        val s = db.shared[list] ?: throw ApiException.Server(410)
        val mine = db.main.live(Table.SPACES, list)?.row ?: throw ApiException.Server(410)
        // Without a key a member needs a new link.
        val envelopes = (members(info) - remove.toSet()).mapNotNull { m ->
            val public = if (m == mine["member"].string) mine["public"].string else s.store.row(Table.PEOPLE, m)?.get("key").string
            Pocket.seal(mine["private"].string.orEmpty(), public.orEmpty(), list, keys)?.let { m to it }
        }.toMap()
        val items = first(keys, s.store.allLive(Table.PEOPLE).map { it.row }.filter { it["id"].string !in remove }, s.store.row(Table.LISTS, list))
        space(list, "key", row("key" to keys.check, "epoch" to epoch, "word" to keys.word, "replaces" to info["key"], "envelopes" to envelopes, "remove" to remove, "items" to items))
        edit(db) {
            for (m in remove) write(list, Table.PEOPLE, m, row("deleted" to true))
            newSecret(list, keys.secret, epoch)
        }
    }

    // What the user does

    /** The list [list] of the account is shared from now on. [name] is what the others see of the user. */
    fun share(list: String, name: String) = share(list, name, Keys.new(), Keys.bytes(16).hex(), Pocket.new())

    internal fun share(list: String, name: String, keys: Keys, member: String, pair: Pocket): Unit = synchronized(syncer) {
        syncer.sync()
        val db = storage.db
        if (list in db.shared) return // another device of the user was faster
        val found = db.main.live(Table.LISTS, list)?.row?.takeIf { it["is_default"].bool != true } ?: throw ApiException.Server(410)
        val epoch = (db.main.row(Table.SPACES, list)?.get("epoch").long ?: 0) + 1
        val old = found.without(setOf("is_default", "moved"))
        val common = old.without(PLACE)
        val me = card(db, member, name, pair.public)
        syncer.api().call("spaces", row("id" to list, "key" to keys.check, "epoch" to epoch, "word" to keys.word, "member" to member, "items" to first(keys, listOf(me), common)), who)
        edit(db) {
            if (main.live(Table.LISTS, list) == null) return@edit
            enter(list, keys.secret, row(
                "epoch" to epoch, "member" to member, "private" to pair.private, "public" to pair.public, "keeper" to member, "keeper_key" to pair.public, "owner" to true,
            ) + row(*PLACE.map { it to old[it] }.toTypedArray()))
            store(list)!!.put(Table.PEOPLE, me)
            bringIn(list, Table.LISTS, common)
            write(null, Table.LISTS, list, row("deleted" to true, "moved" to list))
            for (t in main.allLive(Table.TASKS)) if ((t as TaskItem).listId == list) moveTask(t.id, list)
        }
        syncer.sync()
    }

    /** The link to a shared list. It leads to the web version if the server has one. */
    fun link(list: String): String {
        val web = try { syncer.api().authOptions().web } catch (_: ApiException) { storage.db.settings[WEB].string.orEmpty() }
        storage.edit { set(WEB, web) }
        return Link(list, storage.db.shared[list]?.keys?.secret ?: throw ApiException.Server(410)).text(web)
    }

    /** What is behind a link, for somebody who has not joined yet */
    fun look(link: Link): Look {
        val keys = Keys(link.secret)
        val store = RowStore(Table.SHARED)
        do {
            val before = store.cursor
            val reply = syncer.api().sync(link.list, keys, before, emptyMap(), Who.Link(keys.word))
            if (reply.more && reply.cursor == before) throw ApiException.NotAsterleo()
            store.merge(reply, emptyMap(), keys)
        } while (reply.more)
        val tasks = store.allLive(Table.TASKS).map { it as TaskItem }.filterNot { it.isDone }.sortedWith(Entity.order)
        return Look(link, store.row(Table.LISTS, link.list)?.get("name").string.orEmpty(), store.allLive(Table.PEOPLE).map { it.row["name"].string.orEmpty() }, tasks, store)
    }

    /** The user becomes a member of the list behind the link. */
    fun join(link: Link, name: String) = join(link, name, Keys.bytes(16).hex(), Pocket.new())

    internal fun join(link: Link, name: String, member: String, pair: Pocket): Unit = synchronized(syncer) {
        syncer.sync()
        val db = storage.db
        val list = link.list
        if (db.shared[list]?.locked == false) return
        if (db.main.live(Table.LISTS, list) != null) throw ApiException.Server(409) // a list of the account
        // First only as a visitor: so the key of the owner is known before anybody can change it.
        val look = look(link)
        val keys = Keys(link.secret)
        val me = card(storage.db, member, name, pair.public)
        val info = space(list, "join", row("word" to keys.word, "member" to member, "items" to first(keys, listOf(me))))
        val owner = info["owner"].string.orEmpty()
        edit(db) {
            val bottom = lists.fold(0.0) { p, x -> maxOf(p, x.position) } + 1
            enter(list, link.secret, row(
                "epoch" to info["epoch"], "member" to member, "private" to pair.private, "public" to pair.public, "owner" to (owner == member), "position" to bottom, "show_completed" to true,
                // Whose new secrets are to be trusted from now on
                "keeper" to owner, "keeper_key" to if (owner == member) pair.public else look.store.row(Table.PEOPLE, owner)?.get("key").string.orEmpty(),
            ))
            val store = store(list)!!
            for (t in Table.SHARED) for (e in look.store.all(t)) if (store.entity(t, e.id) == null) store.keep(t, e.id, e)
            store.put(Table.PEOPLE, me)
        }
        syncer.sync()
    }

    fun members(list: String): Members {
        val info = space(list)
        val names = storage.db.people(list).associate { it.id to it.name }
        return Members(members(info).map { Members.Member(it, names[it].orEmpty(), it == info["owner"].string, it == info["member"].string) }, info["open"].bool == true)
    }

    /** Takes the list away from these members, and gives the others a new secret. Without a name only the link changes. */
    fun remove(list: String, who: List<String>) = remove(list, who, Keys.new())

    internal fun remove(list: String, who: List<String>, keys: Keys) = synchronized(syncer) {
        syncer.sync()
        val info = space(list)
        val known = storage.db.main.row(Table.SPACES, list)?.get("epoch").long ?: 0
        changeKey(list, info, keys, maxOf(known, info["epoch"].long ?: 0) + 1, members(info).filter { it in who })
        syncer.sync()
    }

    /** Switches the link on or off. Those who have joined stay. */
    fun setOpen(list: String, open: Boolean) { space(list, "open", row("open" to open)) }

    /** A member leaves the list. If it is the owner, the others lose it, and with [keep] it is a list of the account again. */
    fun leave(list: String, keep: Boolean): Unit = synchronized(syncer) {
        syncer.sync()
        val db = storage.db
        if (list !in db.shared) return
        if (!db.owns(list)) {
            edit(db) { write(list, Table.PEOPLE, member(list), row("deleted" to true)) }
            try { syncer.exchange(list, false) } catch (e: ApiException) { if (e is ApiException.Offline || e is ApiException.Unauthorized || e is ApiException.Moved) throw e }
        }
        edit(db) {
            val shared = store(list)?.row(Table.LISTS, list)
            if (shared != null && keep && owns(list)) {
                val mine = main.row(Table.SPACES, list).orEmpty()
                bringIn(null, Table.LISTS, shared, row(*PLACE.map { it to mine[it] }.toTypedArray()))
                for (t in store(list)!!.allLive(Table.TASKS)) moveTask(t.id, list)
            }
            forget(list, done = false)
        }
        syncer.sync()
    }

    private companion object {
        /** The address of the web version, to which the links lead */
        const val WEB = "web"
    }
}
