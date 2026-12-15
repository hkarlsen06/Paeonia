"""Run both backends on one disposable Convex instance and isolate the two Swift installations."""
from __future__ import annotations

import json
import re
import runpy
import subprocess
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

PROOFS = Path(__file__).resolve().parents[1]
ROOT = PROOFS.parents[1]
BASELINE = "e77dba1c0efdb82b99abf38477219b5648e4354d"
isolated = runpy.run_path(str(PROOFS / "isolated.py"))
helpers = isolated["helpers"]
fingerprint = runpy.run_path(str(PROOFS / "fingerprint.py"))
WORK = fingerprint["WORK"]
operation = helpers["operation"]


class Failure(Exception):
    """Only fixed labels and route names may appear in the failure report."""


def check(condition, label):
    if not condition:
        raise Failure(label)


class NeverRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise Failure("HTTP redirect refused")


def local_file_url(url, port):
    parts = urllib.parse.urlsplit(url)
    check(parts.scheme == "http" and parts.netloc in (f"127.0.0.1:{port}", f"localhost:{port}"),
          "unexpected storage origin")
    return parts._replace(netloc=f"127.0.0.1:{port}").geturl()


class ExistingFixtures(helpers["Clerk"]):
    """Allow lookup of the two development fixtures and ticket sign-in only."""

    permitted = frozenset()

    def api(self, method, path, payload=None):
        if method == "GET" and path in {
            "/users?" + urllib.parse.urlencode({"external_id": account["external_id"]})
            for account in helpers["ACCOUNTS"]
        }:
            users = super().api(method, path)
            check(len(users) == 1 and users[0].get("email_addresses"), "missing existing test account")
            return users
        check(method == "POST" and path == "/sign_in_tokens" and payload["user_id"] in self.permitted,
              "refused account change")
        return super().api(method, path, payload)

    def tickets(self):
        accounts = helpers["ACCOUNTS"]
        check([user["external_id"] for user in accounts] == ["paeonia-test-first", "paeonia-test-second"],
              "expected development fixtures")
        # The shared helper verifies the external id, test flag and absence of linked providers.
        ids = [self.ensure_user(account) for account in accounts]
        check(len(set(ids)) == 2, "test accounts must be distinct")
        self.permitted = frozenset(ids)
        return [self.convex_token(user) for user in ids]


class Sandbox(isolated["Disposable"]):
    instance = None

    def prepare(self):
        check(helpers["ROOT"].resolve() == ROOT and self.backend.resolve().parent.parent == WORK,
              "unexpected checkout or temporary directory")
        check(self.url == f"http://127.0.0.1:{self.port}" and not (self.backend / ".env.local").exists()
              and not (self.backend / ".convex").exists(), "expected a fresh local instance")
        check(self.binary.is_file(), "missing local Convex dependencies")
        (self.backend / "convex").rename(self.root / "next")
        archive = subprocess.run(
            ["git", "--no-replace-objects", "archive", BASELINE, "--",
             "backend/convex", "backend/package.json", "backend/package-lock.json"],
            cwd=ROOT, check=True, capture_output=True,
        ).stdout
        subprocess.run(["tar", "-xf", "-"], input=archive, cwd=self.root, check=True, capture_output=True)
        for name in ("package.json", "package-lock.json"):
            check((self.backend / name).read_bytes() == (ROOT / "backend" / name).read_bytes(),
                  "baseline dependencies changed")
        check(not (self.backend / "convex/encryption.ts").exists() and
              (self.root / "next/encryption.ts").is_file(), "expected legacy and current backends")
        self.people = {}

    def local(self):
        # Disposable also calls this guard before every CLI operation, including exports.
        check(self.url == f"http://127.0.0.1:{self.port}" and self.env.get("CONVEX_AGENT_MODE") == "anonymous",
              "expected an anonymous loopback backend")
        if not super().local():
            return False
        config = json.loads((self.backend / ".convex/local/default/config.json").read_text())
        name = config["deploymentName"]
        check(name.startswith("anonymous-") and config["ports"]["cloud"] == self.port and
              config["ports"]["site"] == self.port + 1, "unexpected anonymous deployment")
        if self.instance is None:
            self.instance = name
        check(name == self.instance, "anonymous instance changed")
        return True

    def switch(self):
        check(self.process.poll() is not None and self.instance, "stop the first watcher before switching")
        (self.backend / "convex").rename(self.root / "before")
        (self.root / "next").rename(self.backend / "convex")

    def operator(self, name, data):
        check(name in {"review:register_review_demo_partner", "review:issue_review_access_code",
                       "review:generate_review_demo_upload_urls", "review:stage_review_demo_media",
                       "entitlementGrants:create_entitlement_grant", "streaks:detect_streak_breaks"},
              "unexpected operator function")
        result = self.cli("run", name, json.dumps(data))
        return json.loads(result) if result.strip() else None

    def file(self, url, data=None, mime=None, *, revoked=False):
        check(self.local(), "local media instance")
        url = local_file_url(url, self.port + 1 if data is None else self.port)
        request = urllib.request.Request(url, data=data, headers={"Content-Type": mime} if mime else {})
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                check(not revoked and response.status == 200, "unexpected live link")
                return response.read()
        except urllib.error.HTTPError as exc:
            check(revoked and exc.code == 404, "unexpected media response")

    def rpc(self, who, kind, path, args, *, deny=False):
        check(kind in ("query", "mutation") and self.local(), "local API instance")
        try:
            value = self.call(self.people[who]["token"], kind, path, args or {})
        except (urllib.error.HTTPError, SystemExit) as exc:
            body = exc.read().decode() if isinstance(exc, urllib.error.HTTPError) else str(exc)
            code = re.search(r'"code"\s*:\s*"(\d{5})"', body.replace('\\"', '"'))
            if not deny or not code or code[1] != "42501":
                reason = code[1] if code else "unknown response"
                raise Failure(f"{path} rejected with {reason}") from None
            return
        check(not deny, f"{path} allowed a legacy request")
        return value

    def query(self, who, path, args=None):
        return self.rpc(who, "query", path, args)

    def mutate(self, who, path, args=None):
        return self.rpc(who, "mutation", path, args)

    def refuse(self, who, path, args):
        self.rpc(who, "mutation", path, args, deny=True)

    def proof(self, stage, **extra):
        expected = {
            "setup-first": "First signed vault established",
            "setup": "Both signed vaults established",
            "authorize-live": "mutually signed relationship verified",
            "upgrade-import": "Both owners completed import",
            "upgrade-reopen": "Reopened after import",
        }
        check(stage in expected and self.local(), "local Swift stage")
        config = {**self.people, **extra, "stage": stage, "host": self.url,
                  "home": (self.root / "synthetic").as_uri(), "testDevice": False, "testExport": False}
        env = {**self.env, "HOME": str(self.root), "CFFIXED_USER_HOME": str(self.root), "TMPDIR": str(self.root)}
        result = subprocess.run([WORK / ".build/debug/Proof"], input=json.dumps(config), env=env, cwd=self.root,
                                capture_output=True, text=True, timeout=90)
        if result.returncode:
            for line in result.stdout.splitlines():
                if re.fullmatch(r"Failed [a-z -]+ \([a-zA-Z0-9 _.-]{1,64}\)|"
                                r"Upgrade (?:owner [12]|converted [0-9]+|unsupported [0-9]+|"
                                r"failed [a-zA-Z]+:[a-z_]+)", line):
                    print(line, flush=True)
        check(result.returncode == 0 and expected[stage] in result.stdout, f"Swift {stage} failed")
        check(self.local(), "instance changed during Swift stage")
