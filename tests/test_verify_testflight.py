#!/usr/bin/env python3
"""Offline fixture tests for the trusted TestFlight review gate; no GitHub calls."""
import contextlib
import io
import json
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest.mock import patch

loader = SourceFileLoader("verify_testflight", str(Path(__file__).resolve().parents[1] /
                          "scripts/verify-testflight"))
gate = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(gate)
HEAD = "a" * 40
OLD = "b" * 40
OWNER = {"id": gate.OWNER_ID, "type": "User"}
BOT = {"id": gate.CODEX_ID, "type": "Bot"}
OTHER = {"id": 42, "type": "User"}
CLEAN = "Codex Review: Didn't find any major issues. Hooray!"
UI = {"filename": "ios/App/CirrusRetro.swift", "status": "modified"}
VERSION = {"filename": gate.PROJECT_PATH, "status": "modified", "additions": 2,
           "deletions": 2, "changes": 4,
           "patch": "@@ -1 +1 @@\n-  MARKETING_VERSION = 0.5.11;\n+  MARKETING_VERSION = 0.6.0;\n"
                    "@@ -10 +10 @@\n-  MARKETING_VERSION = 0.5.11;\n+  MARKETING_VERSION = 0.6.0;"}


def comment(body, user=BOT, time="2027-01-01T01:01:00Z"):
    return {"body": body, "user": user, "created_at": time, "html_url": "https://example.invalid/review"}


def receipt(sha=HEAD, verdict=CLEAN, user=BOT, time="2027-01-01T01:01:00Z"):
    return comment("<!-- codex-review-receipt:v1 -->\n\n" + verdict +
                   "\n\n**Reviewed commit:** " + chr(96) + sha[:10] + chr(96), user, time)


def summary(**updates):
    state = dict(commit_sha=HEAD, status="completed", has_unresolved_findings=False, has_any_findings=False)
    state.update(updates)
    return comment("<!-- codex-pull-request-review-summary -->\n<!-- codex-review-state:v1 " +
                   json.dumps({"code_review": state}) + " -->")


def scope(sha=HEAD, user=OWNER):
    return comment(f"Review scope: routine {sha}", user)


def request(time="2027-01-01T01:02:00Z", user=OWNER):
    return comment("@codex review", user, time)


class ReviewGateTests(unittest.TestCase):
    def check(self, comments=None, files=None, reviews=None, inline=None, count=None,
              current_head=HEAD, *, accepted=True):
        if comments is None:
            comments = [receipt(), summary(), scope()]
        if files is None:
            files = [UI, VERSION]
        fixtures = {"pulls/1/commits": [{"sha": HEAD}, {"sha": OLD}],
                    "issues/1/comments": comments, "pulls/1/reviews": reviews or [],
                    "pulls/1/files": files, "pulls/1/comments": inline or []}
        pr = {"head": {"sha": current_head}, "changed_files": len(files) if count is None else count}
        with patch.object(gate, "items", side_effect=lambda path: iter(fixtures[path])), \
             patch.object(gate, "api", side_effect=lambda path: pr if path == "pulls/1" else self.fail(path)), \
             contextlib.redirect_stdout(io.StringIO()):
            if accepted:
                gate.verify_reviews(1, HEAD)
            else:
                with self.assertRaises(gate.Rejected):
                    gate.verify_reviews(1, HEAD)

    def test_single_clean_routine(self):
        self.check()
        self.check(comments=[request(time="2027-01-01T01:00:00Z"), receipt(), summary(), scope()])

    def test_scope_authority(self):
        for marker in [None, scope(OLD), scope(user=OTHER), scope(user={"id": gate.OWNER_ID, "type": "Bot"})]:
            with self.subTest(marker=marker):
                self.check(comments=[receipt(), summary()] + ([marker] if marker else []), accepted=False)

    def test_sensitive_paths(self):
        for path in ["scripts/verify-testflight", "AGENTS.md", ".github/workflows/ios.yml",
                     "ios/App/ArtworkImage.swift", "ios/App/PackV3.swift",
                     "ios/App/PlayerModel.swift", "ios/App/CollectionStore.swift", "new.swift"]:
            with self.subTest(path=path):
                self.check(files=[UI, {"filename": path, "status": "modified"}], accepted=False)

    def test_incomplete_or_moved_scope(self):
        self.check(count=3, accepted=False)
        self.check(count=3000, accepted=False)
        self.check(files=[], accepted=False)
        self.check(files=[UI, UI], accepted=False)
        self.check(current_head=OLD, accepted=False)
        self.check(files=[dict(UI, status="removed")], accepted=False)
        self.check(files=[dict(UI, status="renamed", previous_filename="other.swift")], accepted=False)

    def test_non_version_project_changes(self):
        for f in [dict(VERSION, patch=None), dict(VERSION, additions=3, changes=5),
                  dict(VERSION, patch=VERSION["patch"].replace("MARKETING_VERSION", "CODE_SIGN_IDENTITY")),
                  dict(VERSION, status="added")]:
            self.check(files=[UI, f], accepted=False)

    def test_verdict_must_be_clean_and_current(self):
        for state in [summary(commit_sha=OLD), summary(status="pending"),
                      summary(has_any_findings=True), summary(has_any_findings=None),
                      summary(has_unresolved_findings=True)]:
            self.check(comments=[receipt(), scope(), state], accepted=False)
        self.check(comments=[receipt(OLD), scope(), summary()], accepted=False)
        self.check(comments=[receipt(verdict="Codex Review: suggestions"), scope(), summary()], accepted=False)
        self.check(comments=[receipt(user=OTHER), scope(), summary()], accepted=False)
        self.check(comments=[receipt(), scope(), summary(), summary()], accepted=False)
        self.check(comments=[receipt(), scope()], accepted=False)
        self.check(inline=[{"user": BOT}], accepted=False)

    def test_multiple_or_incomplete_receipts_not_single(self):
        for earlier in [receipt(OLD), receipt(verdict="Findings"), comment("<!-- codex-review-receipt:v1 -->")]:
            self.check(comments=[earlier, receipt(), summary(), scope()], accepted=False)
        self.check(comments=[receipt(), summary(), scope(), request()], accepted=False)
        self.check(comments=[request(time="2027-01-01T00:58:00Z"),
                             request(time="2027-01-01T00:59:00Z"), receipt(), summary(), scope()],
                   accepted=False)

    def test_original_two_pass_gate(self):
        files = [{"filename": "scripts/verify-testflight", "status": "modified"}]
        final = receipt(time="2027-01-01T01:03:00Z")
        for first in [receipt(OLD), receipt()]:
            self.check(comments=[first, request(), final, summary()], files=files)
            self.check(comments=[first, final, summary()], files=files, accepted=False)
            self.check(comments=[first, request(user=OTHER), final, summary()], files=files, accepted=False)
            self.check(comments=[first, request(), final, summary(has_unresolved_findings=True)],
                       files=files, accepted=False)


if __name__ == "__main__":
    unittest.main()
