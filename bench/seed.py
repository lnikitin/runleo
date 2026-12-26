import sys, os, base64, secrets, sqlite3, hashlib, time
path, users, rows = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
c = sqlite3.connect(path, isolation_level=None); c.execute("PRAGMA synchronous=OFF"); c.execute("BEGIN")
out=[]; now=int(time.time()*1000)
for u in range(1, users+1):
    tok=secrets.token_urlsafe(32); tag=secrets.token_hex(4)
    ids=[secrets.token_hex(16) for _ in range(rows)]
    c.execute("INSERT INTO users (id,username,password_hash,created_at,key_check,rev,row_count,byte_count) VALUES (?,?,'',0,?,?,?,?)",(u,f"u{u}","0"*32,rows+1,rows,rows*440))
    c.execute("INSERT INTO tokens VALUES (?,?,?,?,?)",(hashlib.sha256(tok.encode()).hexdigest(),u,"b",now,now))
    c.executemany("INSERT INTO items VALUES (?,?,?,?)",[(u,i,n+2,base64.b64encode(os.urandom(330)).decode()) for n,i in enumerate(ids)])
    c.execute("INSERT INTO heads VALUES (?,?,?,?)",(u,rows+1,tag,now))
    out.append(f"{tok} {rows+1}.{rows+1}.{tag} {ids[0]} 2")
c.execute("COMMIT"); c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
open(path+".users","w").write("\n".join(out))
