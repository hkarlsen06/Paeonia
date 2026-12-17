"""Read-only samples of down-south during a load test, one JSON line per interval on stdout.

scripts/load-test/run pipes this file to `ssh down-south python3 - <seconds>`, and runs it with
`--local` on the load machine for its own CPU and memory. It reads /proc, the containers' cgroups,
Postgres statistics views, the Convex function log (with the admin key file, never printed) and the
watchdog's journal. It changes nothing. A line with "alarm" means the server is failing or the watchdog
raised a problem or security event, and the run stops.
"""
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.request

INTERVAL = float(sys.argv[1]) if len(sys.argv) > 1 else 5
LOCAL = "--local" in sys.argv
CONTAINERS = ["convex-backend-1", "convex-postgres-1", "tidex-convex-backend-1", "supabase-db"]
DISK = "sda"
NIC = "mainif"


def emit(row):
    sys.stdout.write(json.dumps({"t": int(time.time() * 1000), **row}, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def sh(command):
    """A command's output, or nothing when it takes over 20 s on a loaded host."""
    try:
        return subprocess.run(command, shell=True, capture_output=True, text=True, timeout=20).stdout
    except subprocess.TimeoutExpired:
        return ""


def cpu():
    fields = [int(x) for x in open("/proc/stat").readline().split()[1:]]
    return fields  # user nice system idle iowait irq softirq steal


def diskstats():
    for line in open("/proc/diskstats"):
        parts = line.split()
        if parts[2] == DISK:
            return [int(parts[i]) for i in (3, 5, 7, 9, 12)]  # reads, sectors read, writes, sectors written, io ms
    return [0] * 5


def net():
    for line in open("/proc/net/dev"):
        if line.strip().startswith(NIC + ":"):
            parts = line.split(":")[1].split()
            return [int(parts[0]), int(parts[8])]
    return [0, 0]


def generator():
    """CPU ticks of each process the load test started (everything under this sampler's parent), by pid."""
    parents, ticks = {}, {}
    for pid in os.listdir("/proc"):
        if pid.isdigit():
            try:
                head, tail = open(f"/proc/{pid}/stat").read().rsplit(")", 1)
            except OSError:
                continue
            fields = tail.split()
            parents[int(pid)] = int(fields[1])
            ticks[int(pid)] = (head.split("(", 1)[1], int(fields[11]) + int(fields[12]))
    ours, root = {}, os.getppid()
    for pid in ticks:
        node = pid
        while node > 1 and node != root:
            node = parents.get(node, 1)
        if node == root and pid != os.getpid():
            ours[pid] = ticks[pid]
    return ours


def meminfo():
    values = {}
    for line in open("/proc/meminfo"):
        key, value = line.split(":")
        values[key] = int(value.split()[0]) // 1024
    return {"available_mb": values["MemAvailable"], "swap_used_mb": values["SwapTotal"] - values["SwapFree"]}


def cgroups():
    paths = {}
    for name in CONTAINERS:
        full = sh(f"sudo -n docker inspect --format '{{{{.Id}}}}' {name} 2>/dev/null").strip()
        if full:
            paths[name] = f"/sys/fs/cgroup/system.slice/docker-{full}.scope"
    return paths


def read_cgroup(path):
    def keyed(name):
        try:
            return {k: int(v) for k, v in (line.split() for line in open(f"{path}/{name}"))}
        except OSError:
            return {}
    stat = keyed("cpu.stat")
    memory = keyed("memory.stat")
    events = keyed("memory.events")
    io = {"rbytes": 0, "wbytes": 0}
    try:
        for line in open(f"{path}/io.stat"):
            for part in line.split()[1:]:
                key, value = part.split("=")
                if key in io:
                    io[key] += int(value)
    except OSError:
        pass
    current = int(open(f"{path}/memory.current").read()) if stat else 0
    return {"cpu_us": stat.get("usage_usec", 0), "mem_mb": current // 2**20,
            "anon_mb": memory.get("anon", 0) // 2**20, "file_mb": memory.get("file", 0) // 2**20,
            "oom_kill": events.get("oom_kill", 0), "high": events.get("high", 0), **io}


PG_SQL = (
    "select json_build_object("
    "'conns',(select count(*) from pg_stat_activity where datname='paeonia'),"
    "'active',(select count(*) from pg_stat_activity where datname='paeonia' and state='active'),"
    "'waits',(select coalesce(json_object_agg(w,n),'{}') from (select coalesce(wait_event_type||':'||wait_event,'cpu') w,"
    " count(*) n from pg_stat_activity where datname='paeonia' and state='active' and pid<>pg_backend_pid() group by 1) x),"
    "'db',(select row_to_json(d) from (select xact_commit,xact_rollback,blks_read,blks_hit,tup_returned,tup_fetched,"
    "tup_inserted,tup_updated,tup_deleted,temp_bytes,deadlocks from pg_stat_database where datname='paeonia') d),"
    "'wal',(select wal_bytes from pg_stat_wal),"
    "'size_mb',(select pg_database_size('paeonia')/1048576))"
)


def postgres():
    out = sh(f'sudo -n docker exec convex-postgres-1 psql -U convex -d paeonia -Atc "{PG_SQL}" 2>/dev/null').strip()
    try:
        return json.loads(out)
    except ValueError:
        return {}


class FunctionLog(threading.Thread):
    """Execution time of every function the backend ran, from its in-memory log, by kind and name."""

    def __init__(self):
        super().__init__(daemon=True)
        self.lock = threading.Lock()
        self.rows = {}
        self.read_errors = 0

    def run(self):
        key = open("/srv/paeonia/convex/admin-key").read().strip()
        cursor = 0
        first = True
        while True:
            try:
                request = urllib.request.Request(
                    f"http://127.0.0.1:3210/api/stream_function_logs?cursor={cursor}",
                    headers={"Authorization": f"Convex {key}"})
                with urllib.request.urlopen(request, timeout=30) as response:
                    body = json.load(response)
                cursor = body.get("newCursor", cursor)
                if first:  # The backlog predates this run.
                    first = False
                    continue
                with self.lock:
                    for entry in body.get("entries", []):
                        if entry.get("kind") != "Completion":
                            continue
                        name = f"{entry.get('udfType', '?')[0]}:{entry.get('identifier', '?')}"
                        row = self.rows.setdefault(name, {"ms": [], "err": {}, "cached": 0})
                        if entry.get("cachedResult"):
                            row["cached"] += 1
                        row["ms"].append(round(float(entry.get("executionTime", 0)) * 1000, 1))
                        error = str(entry.get("error") or "")
                        if error:
                            kind = ("timeout" if re.search(r"timed out|time out", error) else
                                    "overloaded" if "Too many concurrent" in error else
                                    (re.search(r"\b(53300|42501|40001|23505|23514|22023|P0001|55P03)\b", error) or [None, "other"])[1]
                                    if re.search(r"\b(53300|42501|40001|23505|23514|22023|P0001|55P03)\b", error) else "other")
                            row["err"][kind] = row["err"].get(kind, 0) + 1
            except Exception:
                self.read_errors += 1
                time.sleep(2)
            time.sleep(1)

    def take(self):
        with self.lock:
            rows, self.rows = self.rows, {}
        return rows


def watchdog(since):
    text = sh(f"sudo -n journalctl -u supabase-watchdog.service --since @{int(since)} --no-pager -o cat 2>/dev/null")
    problems = [line for line in text.splitlines() if "PROBLEMS" in line or line.startswith("paeonia:")]
    security = [line for line in text.splitlines() if line.startswith("security-watch:") and "ok, 0 event" not in line]
    return problems, security


def health():
    out = sh("sudo -n docker inspect --format '{{.Name}} {{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}} {{.RestartCount}}'"
             " convex-backend-1 convex-postgres-1 2>/dev/null")
    return {parts[0].strip("/"): parts[1:] for parts in (line.split() for line in out.splitlines()) if parts}


def main():
    paths = {} if LOCAL else cgroups()
    log = None
    if not LOCAL:
        log = FunctionLog()
        log.start()
    before = (cpu(), diskstats(), net(), {name: read_cgroup(path) for name, path in paths.items()}, postgres() if not LOCAL else {})
    ours = generator() if LOCAL else {}
    last_watch = time.time()
    oom_start = {name: values["oom_kill"] for name, values in before[3].items()}
    turned_away_since = time.time()
    while True:
        time.sleep(INTERVAL)
        now = (cpu(), diskstats(), net(), {name: read_cgroup(path) for name, path in paths.items()}, postgres() if not LOCAL else {})
        c0, c1 = before[0], now[0]
        total = sum(c1) - sum(c0) or 1
        row = {
            "cpu": {name: round(100 * (c1[i] - c0[i]) / total, 1)
                    for i, name in enumerate(["user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal"])},
            "load": float(open("/proc/loadavg").read().split()[0]),
            "mem": meminfo(),
        }
        if LOCAL:
            latest = generator()
            used = {}
            for pid, (name, ticks) in latest.items():
                if pid in ours:
                    used[name] = used.get(name, 0) + ticks - ours[pid][1]
            scale = os.sysconf("SC_CLK_TCK") * INTERVAL
            row["generator_cores"] = round(sum(used.values()) / scale, 2)
            row["generator_by_process"] = {name: round(value / scale, 2) for name, value in used.items() if value}
            row["cores"] = os.cpu_count()
            ours = latest
        if not LOCAL:
            d0, d1 = before[1], now[1]
            row["disk"] = {"r_iops": round((d1[0] - d0[0]) / INTERVAL, 1), "r_kbs": round((d1[1] - d0[1]) / 2 / INTERVAL, 1),
                           "w_iops": round((d1[2] - d0[2]) / INTERVAL, 1), "w_kbs": round((d1[3] - d0[3]) / 2 / INTERVAL, 1),
                           "util": round((d1[4] - d0[4]) / (INTERVAL * 10), 1)}
            n0, n1 = before[2], now[2]
            row["net_kbs"] = {"rx": round((n1[0] - n0[0]) / 1024 / INTERVAL, 1), "tx": round((n1[1] - n0[1]) / 1024 / INTERVAL, 1)}
            row["containers"] = {}
            for name, values in now[3].items():
                prior = before[3].get(name, values)
                row["containers"][name] = {
                    "cpu_pct": round((values["cpu_us"] - prior["cpu_us"]) / (INTERVAL * 1e4), 1),
                    "mem_mb": values["mem_mb"], "anon_mb": values["anon_mb"], "file_mb": values["file_mb"],
                    "r_kbs": round((values["rbytes"] - prior["rbytes"]) / 1024 / INTERVAL, 1),
                    "w_kbs": round((values["wbytes"] - prior["wbytes"]) / 1024 / INTERVAL, 1),
                    "oom_kill": values["oom_kill"], "high": values["high"]}
                if values["oom_kill"] > oom_start.get(name, 0):
                    row["alarm"] = f"{name} was killed for memory"
            p0, p1 = before[4], now[4]
            if p1.get("db") and p0.get("db"):
                row["pg"] = {"conns": p1["conns"], "active": p1["active"], "waits": p1["waits"], "size_mb": p1["size_mb"],
                             **{k: round((p1["db"][k] - p0["db"][k]) / INTERVAL, 1) for k in p1["db"]},
                             "wal_kbs": round((p1["wal"] - p0["wal"]) / 1024 / INTERVAL, 1)}
            row["functions"] = log.take()
            # The watchdog emails on both, so the load stops on them too.
            stalled = sum(f["err"].get("timeout", 0) + f["err"].get("overloaded", 0)
                          for f in row["functions"].values() if isinstance(f, dict) and "err" in f)
            if stalled:
                row["alarm"] = f"{stalled} function runs timed out or were turned away"
            row["log_read_errors"] = log.read_errors
            states = health()
            for name, state in states.items():
                if state[0] != "running" or (len(state) > 2 and state[1] != "healthy"):
                    row["alarm"] = f"{name} is {' '.join(state)}"
            row["restarts"] = {name: state[-1] for name, state in states.items()}
            if time.time() - turned_away_since >= 30:
                count = sh(f"sudo -n docker logs --since {int(time.time() - turned_away_since)}s convex-backend-1 2>&1"
                           " | grep -c -E 'Too many concurrent requests|SystemTimeout|Query execution time out'").strip()
                row["turned_away"] = int(count or 0)
                if row["turned_away"]:
                    row["alarm"] = f"{row['turned_away']} requests turned away or timed out in the backend log"
                turned_away_since = time.time()
            if time.time() - last_watch >= 60:
                problems, security = watchdog(last_watch)
                last_watch = time.time()
                if problems:
                    row["watchdog"] = problems[:5]
                    row["alarm"] = "watchdog: " + problems[-1][:120]
                if security:
                    row["alarm"] = "security event: " + security[0][:120]
        emit(row)
        before = now


if __name__ == "__main__":
    main()
