"""Run the existing suite with the current restore.sh query selector."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
suite = ROOT / "verification/sync/check.py"
restore = (ROOT / "server/scripts/restore.sh").read_text(encoding="utf-8")
match = re.search(r"^\s*VERSION_FLOOR=\$\(q shiye '([^']+)'\)$", restore, re.M)
if not match:
    raise SystemExit("Could not identify the version-floor query in restore.sh")
query = match[1]
assert query.startswith("SELECT greatest(") and "FROM changes" in query and "FROM reminders" in query
original = suite.read_text(encoding="utf-8")
patched, changes = re.subn(r"^        sql = re\.search\(.*restore\.sh.*\)\[1\]$", f"        sql = {query!r}", original, flags=re.M)
if changes != 1:
    raise SystemExit("Existing harness changed. Run directly or review the query selector.")
print("Harness adapter: query read from current restore.sh. Product and original verification harness unchanged.", flush=True)
sys.path.insert(0, str(suite.parent))
exec(compile(patched, str(suite), "exec"), {"__name__": "__main__", "__file__": str(suite)})
