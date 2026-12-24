import sqlite3


def open(db_path: str):
    conn = sqlite3.connect(db_path)
    conn.execute(
        "CREATE TABLE IF NOT EXISTS tasks ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT, "
        "title TEXT NOT NULL, "
        "done INTEGER NOT NULL DEFAULT 0)"
    )
    conn.commit()
    return conn


def listTasks(conn) -> list[dict]:
    rows = conn.execute("SELECT id, title, done FROM tasks ORDER BY id ASC").fetchall()
    return [{"id": int(r[0]), "title": str(r[1]), "done": bool(r[2])} for r in rows]


def createTask(conn, title: str) -> dict:
    cur = conn.execute("INSERT INTO tasks (title, done) VALUES (?, 0)", (title,))
    conn.commit()
    return {"id": int(cur.lastrowid), "title": title, "done": False}


def toggleTaskImpl(conn, task_id: int):
    row = conn.execute("SELECT id, title, done FROM tasks WHERE id = ?", (task_id,)).fetchone()
    if row is None:
        return None
    new_done = 0 if row[2] else 1
    conn.execute("UPDATE tasks SET done = ? WHERE id = ?", (new_done, task_id))
    conn.commit()
    return {"id": int(row[0]), "title": str(row[1]), "done": bool(new_done)}


def deleteTask(conn, task_id: int) -> bool:
    cur = conn.execute("DELETE FROM tasks WHERE id = ?", (task_id,))
    conn.commit()
    return cur.rowcount > 0


def close(conn) -> None:
    conn.close()
