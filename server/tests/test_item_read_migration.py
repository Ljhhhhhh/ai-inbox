from uuid import uuid4

from shiye import db
from shiye.store import item_json, touch


def test_upgrade_marks_legacy_items_read_only_once():
    paths = sorted(db.MIGRATIONS.glob("000[1-9]_*.sql"))
    *legacy, migration = paths
    assert migration.name == "0009_item_read.sql"
    upgrade = migration.read_text("utf-8")
    existing, trashed, fresh, device = (uuid4() for _ in range(4))
    insert_item = "INSERT INTO items (id, type, source_kind, captured_at, timezone) VALUES (%s, 'article', 'web', now(), 'UTC')"

    with db.tx() as conn:
        conn.execute("CREATE SCHEMA read_upgrade")
        conn.execute("SET LOCAL search_path TO read_upgrade")
        for path in legacy:
            conn.execute(path.read_text("utf-8"))
        for item_id in (existing, trashed):
            conn.execute(insert_item, (item_id,))
        conn.execute("UPDATE items SET deleted_at = now() WHERE id = %s", (trashed,))
        touch(conn, "item", existing, 1)
        touch(conn, "item", trashed, 2, "delete")
        cursor = conn.execute("SELECT max(seq) FROM changes").fetchone()["max"]

        conn.execute("INSERT INTO devices (id, name, platform, timezone, token_hash) VALUES (%s, 'test', 'macos', 'UTC', 'test')",
                     (device,))
        old = {"id": str(existing), "read_paragraph_id": None}
        new = old | {"read": True}
        receipts = [(200, old, new), (201, {"item": old}, {"item": new}),
                    (409, {"error": {"details": {"current": old}}}, {"error": {"details": {"current": new}}})]
        for status, body, _ in receipts:
            conn.execute("INSERT INTO idempotency (device_id, key, request_hash, status, body) VALUES (%s, %s, '', %s, %s)",
                         (device, uuid4(), status, db.J(body)))

        conn.execute(upgrade)
        assert item_json(conn, existing)["read"] is True and item_json(conn, trashed)["read"] is True
        [change] = conn.execute("SELECT entity_id, version, op, seq FROM changes WHERE seq > %s", (cursor,)).fetchall()
        new_cursor = change.pop("seq")
        assert change == {"entity_id": existing, "version": 1, "op": "upsert"}
        assert conn.execute("SELECT status, body FROM idempotency ORDER BY status").fetchall() == [
            {"status": status, "body": body} for status, _, body in receipts]

        conn.execute(insert_item, (fresh,))
        conn.execute("UPDATE items SET read = false WHERE id = %s", (existing,))
        conn.execute(upgrade)
        assert item_json(conn, existing)["read"] is False and item_json(conn, fresh)["read"] is False
        assert conn.execute("SELECT max(seq) FROM changes").fetchone()["max"] == new_cursor
        conn.execute("DROP SCHEMA read_upgrade CASCADE")
