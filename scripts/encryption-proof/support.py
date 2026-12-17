"""Shared helpers for the encryption proofs and the review rehearsal: one disposable Convex instance and the development fixtures."""
from __future__ import annotations

import runpy
import urllib.parse
import urllib.request
from pathlib import Path

PROOFS = Path(__file__).resolve().parent
isolated = runpy.run_path(str(PROOFS / "isolated.py"))
helpers = isolated["helpers"]


class Failure(Exception):
    """Only fixed labels and route names may appear in the failure report."""


def check(condition, label):
    if not condition:
        raise Failure(label)


class NeverRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise Failure("HTTP redirect refused")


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
