"""A separate anonymous deployment for each rehearsal, never the developer’s paired simulators."""
import contextlib
import json
import os
from pathlib import Path
import runpy
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[2]
helpers = runpy.run_path(str(ROOT / "scripts/test-couple"))


@contextlib.contextmanager
def temporary_backend(issuer, *, daily=()):
    with tempfile.TemporaryDirectory(prefix="paeonia-rehearsal-") as root:
        db = Disposable(Path(root).resolve())
        with db.start():
            db.configure(issuer, daily=daily)
            yield db


def free_pair():
    # The app permits local download links only inside the debug backend's
    # port range. Reserve the site alongside the cloud port in that range.
    for port in secrets.SystemRandom().sample(range(3300, 3900, 2), 300):
        with socket.socket() as one, socket.socket() as two:
            try:
                one.bind(("127.0.0.1", port))
                two.bind(("127.0.0.1", port + 1))
                return port
            except OSError:
                continue
    raise SystemExit("No two adjacent local ports available")


class Disposable(helpers["Convex"]):
    def __init__(self, root):
        self.root = root
        self.snapshots = set()
        self.backend = root / "backend"
        self.backend.mkdir()
        for name in ("package.json", "package-lock.json"):
            shutil.copy(ROOT / "backend" / name, self.backend / name)
        shutil.copytree(ROOT / "backend" / "convex", self.backend / "convex")
        for name in ("node_modules", "questions", "games", "seed"):
            (self.backend / name).symlink_to(ROOT / "backend" / name)
        words = Path("ios/PaeoniaApp/Features/Games/DrawAndGuess/Words")
        shutil.copytree(ROOT / words, root / words)
        tools = root / "scripts"
        tools.mkdir()
        shutil.copy(ROOT / "scripts" / "sync-question-catalog", tools)
        shutil.copy(ROOT / "scripts" / "ensure-deps", tools)
        self.binary = self.backend / "node_modules" / ".bin" / "convex"
        self.port = free_pair()
        self.url = f"http://127.0.0.1:{self.port}"
        self.env = {key: os.environ[key] for key in ("HOME", "TMPDIR", "LANG") if key in os.environ}
        self.env.update(PATH=str(helpers["NODE_PATH"]) + ":" + os.environ["PATH"],
                        CONVEX_AGENT_MODE="anonymous", CONVEX_DISABLE_ANALYTICS="1")

    def local(self):
        # No parent --env-file, hosted credentials, CLI selection or caller-supplied paths.
        local = self.backend / ".env.local"
        if self.process.poll() is not None or not local.is_file():
            return False
        lines = local.read_text().splitlines()
        names = [line for line in lines if line.startswith("CONVEX_DEPLOYMENT=")]
        if len(names) != 1 or not names[0].startswith("CONVEX_DEPLOYMENT=anonymous:"):
            return False
        if not any(line.split("=")[-1].strip() == self.url for line in lines):
            return False
        path = self.backend / ".convex/local/default/config.json"
        if not path.is_file():
            return False
        expected = json.loads(path.read_text())["deploymentName"]
        try:
            with urllib.request.urlopen(self.url + "/instance_name", timeout=5) as response:
                return response.geturl().startswith(self.url + "/") and response.read().decode().strip() == expected
        except OSError:
            return False

    def cli(self, *args, value=None):
        if args[:2] == ("env", "set") and value is not None:
            # During the initial push a configuration write can race the
            # development watcher. Only repeat the exact disposable setting.
            try:
                return self._cli(args, value)
            except subprocess.CalledProcessError:
                time.sleep(1)
        try:
            return self._cli(args, value)
        except subprocess.CalledProcessError as error:
            raise SystemExit(f"Isolated Convex {args[0]} failed ({error.returncode})") from None

    def _cli(self, args, value):
        if not self.local():
            raise SystemExit("Refused to access anything except the isolated rehearsal")
        result = subprocess.run([self.binary, *args], input=value, env=self.env, cwd=self.backend,
                                text=True, capture_output=True, timeout=90)
        if result.returncode:
            # Limit diagnostics to fixed labels. Never output command bodies,
            # credentials, storage locations or the CLI's raw message.
            categories = ("concurrent", "conflict", "already exists", "version", "timed out", "econnrefused",
                          "econnreset", "fetch failed", "not running", "unauthorized", "not found", "internal server")
            kind = next((label for label in categories if label in result.stderr.lower()), "unclassified")
            print(f"Isolated Convex {args[0]} exited {result.returncode} ({kind})", file=sys.stderr, flush=True)
            raise subprocess.CalledProcessError(result.returncode, [self.binary])
        return result.stdout

    @contextlib.contextmanager
    def start(self):
        with (self.root / "local.log").open("w") as log:
            self.process = subprocess.Popen(
                [self.binary, "dev", "--local-cloud-port", str(self.port),
                 "--local-site-port", str(self.port + 1)], cwd=self.backend, env=self.env,
                stdout=log, stderr=log, start_new_session=True,
            )
            try:
                self.wait_for(self.local, "new anonymous instance")
                yield
            finally:
                if self.process.poll() is None:
                    os.killpg(self.process.pid, signal.SIGINT)
                    try:
                        self.process.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        os.killpg(self.process.pid, signal.SIGKILL)
                        self.process.wait()

    def wait_for(self, condition, stage):
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and self.process.poll() is None:
            if condition():
                return
            time.sleep(0.25)
        raise SystemExit("Local Convex failed at " + stage)

    def configure(self, issuer, *, daily=()):
        self.cli("env", "set", "CLERK_JWT_ISSUER_DOMAIN", value=issuer)
        for name in ("INVITE_CODE_PEPPER", "PAEONIA_MEDIA_URL_SECRET"):
            self.cli("env", "set", name, value=secrets.token_hex(32))
        self.wait_for(lambda: "Convex functions ready" in (self.root / "local.log").read_text(), "first push")
        self.cli("run", "catalog:seed_subscription_products")
        catalog = self.root / "scripts/sync-question-catalog"
        selected = []
        if daily:
            # Only the clean test database gets the reduced catalog. Never
            # remove, retire or change anything in the real questions tree.
            root = self.root / "single"
            questions, _ = runpy.run_path(str(catalog))["parse_catalog"](self.backend / "questions")
            chosen = next(q for q in questions if q.collection == "system" and q.status == "active" and
                          any(v.status == "active" and set(v.answer_kinds) == set(daily) for v in q.versions))
            shutil.copytree(chosen.path, root / "system" / chosen.key)
            selected = ["--catalog-root", str(root)]
        subprocess.run([catalog, "--apply", *selected], cwd=self.root,
                       env=self.env, check=True, capture_output=True, timeout=150)

    def snapshot(self, label, needles):
        target = self.root / (label + ".zip")
        if target.parent != self.root or target.exists():
            raise SystemExit("Unexpected snapshot path")
        self.cli("export", "--include-file-storage", "--path", str(target))
        with zipfile.ZipFile(target) as snapshot:
            if snapshot.testzip() is not None:
                raise SystemExit("Snapshot CRC failure")
            for name in snapshot.namelist():
                body = snapshot.read(name)
                if any(needle in body for needle in needles):
                    raise SystemExit("Plaintext found in portable export")
        self.snapshots.add(target)
        return target

    def rewind(self, source):
        if source not in self.snapshots or source.parent != self.root or source.is_symlink():
            raise SystemExit("Unexpected rollback source")
        self.cli("import", "--replace-all", "--yes", str(source))
