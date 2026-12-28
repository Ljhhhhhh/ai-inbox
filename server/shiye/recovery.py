"""从备份恢复之后的收尾。"""
from .auth import drop_codes
from .store import SETTINGS_ID, touch


def after_restore(conn, keep_devices: bool, version_floor: int = 0) -> list[dict]:
    """换新同步周期，并让版本号高于恢复前可能出现过的值。返回仍有效的设备。

    客户端手里的版本来自恢复前，可能比备份中的大。不抬高版本，离线修改会被当作无效请求，
    新的提醒计划会被当作旧计划忽略。有旧库时也参考恢复前已对外发布的最大版本。"""
    conn.execute("UPDATE meta SET value = substr(md5(random()::text), 1, 8) WHERE key = 'epoch'")
    up = "greatest({}, %s, floor(extract(epoch FROM now() - timestamptz '2026-01-01Z'))::int) + 1"
    for table, kind, key in (("items", "item", "id"), ("reminders", "reminder", "id"), ("knowledge_drafts", "knowledge_draft", "id"),
                             ("settings", "settings", "entity_id")):
        conn.execute(f"UPDATE {table} SET version = {up.format('version')}", (version_floor,))
        conn.execute(f"UPDATE changes c SET version = t.version FROM {table} t WHERE c.entity_type = %s AND c.entity_id = t.{key} "
                     "AND c.op = 'upsert'", (kind,))
    touch(conn, "settings", SETTINGS_ID, conn.execute("SELECT version FROM settings").fetchone()["version"])
    # 各端的闹钟可能是恢复前的时间，全部重新登记
    conn.execute("DELETE FROM reminder_deliveries WHERE reminder_id IN (SELECT id FROM reminders WHERE status = 'scheduled')")
    conn.execute(f"UPDATE reminders SET plan_version = {up.format('plan_version')} WHERE status = 'scheduled'", (version_floor,))
    drop_codes(conn)
    if not keep_devices:
        conn.execute("UPDATE devices SET revoked_at = now(), is_primary_reminder = false WHERE revoked_at IS NULL")
    return conn.execute("SELECT * FROM devices WHERE revoked_at IS NULL ORDER BY paired_at").fetchall()
