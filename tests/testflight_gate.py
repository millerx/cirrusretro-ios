import contextlib
import io
import json
import runpy
import unittest
from pathlib import Path
from unittest.mock import patch

policy = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts/verify-testflight"))
verify_reviews = policy["verify_reviews"]
Rejected = policy["Rejected"]


class ReviewTests(unittest.TestCase):
    sha = "a" * 40
    first = "b" * 40

    def setUp(self):
        self.bot = {"id": policy["CODEX_ID"], "type": "Bot"}
        state = {"code_review": {"commit_sha": self.sha, "status": "completed", "has_unresolved_findings": False}}
        self.comments = [
            {"body": "<!-- codex-pull-request-review-summary -->\n<!-- codex-review-state:v1 "
                     + json.dumps(state) + " -->", "user": self.bot}
        ]
        for i, sha in enumerate([self.first, self.sha]):
            self.comments.append({"user": self.bot, "created_at": f"2026-11-27T11:00:0{2*i}Z",
                                  "html_url": f"https://example.test/{i}",
                                  "body": f"<!-- codex-review-receipt:v1 -->\n**Reviewed commit:** `{sha[:10]}`"})
        self.comments.insert(2, {"user": {"id": policy["OWNER_ID"]}, "body": "@codex review",
                                 "created_at": "2026-11-27T11:00:01Z"})
        self.responses = {"pulls/6/commits": [{"sha": self.first}, {"sha": self.sha}],
                          "pulls/6/reviews": [], "issues/6/comments": self.comments}

    def check(self):
        with patch.dict(verify_reviews.__globals__, items=self.responses.__getitem__):
            verify_reviews(6, self.sha)

    def test_receipts_for_two_distinct_passes(self):
        self.check()
        self.comments.pop(1)
        with self.assertRaises(Rejected):
            self.check()

    def test_duplicate_receipts_from_one_pass(self):
        self.comments.pop(2)
        with self.assertRaises(Rejected):
            self.check()

    def test_old_or_forged_verdict(self):
        self.comments[-1]["user"] = {"id": 123, "type": "Bot"}
        with self.assertRaises(Rejected):
            self.check()
        self.comments[-1]["user"] = self.bot
        self.comments[0]["body"] = self.comments[0]["body"].replace(self.sha, self.first)
        with self.assertRaises(Rejected):
            self.check()

    def test_tag_cannot_substitute_a_different_commit(self):
        verify = policy["verify"]
        with patch.dict(verify.__globals__, api=lambda path: {"object": {"type": "commit", "sha": self.first}}):
            with self.assertRaisesRegex(Rejected, "delivery tag"):
                verify(self.sha, "owner-testflight-6")



HEAD = "a" * 40
OLD = "b" * 40
OWNER = {"id": policy["OWNER_ID"], "type": "User"}
BOT = {"id": policy["CODEX_ID"], "type": "Bot"}
OTHER = {"id": 42, "type": "User"}
CLEAN = "Codex Review: Didn't find any major issues. Hooray!"
UI = {"filename": "ios/App/CirrusRetro.swift", "status": "modified"}
VERSION = {"filename": policy["PROJECT_PATH"], "status": "modified", "additions": 2,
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


def scope(sha=HEAD, user=OWNER, time="2027-01-01T01:04:00Z"):
    return comment(f"Review scope: routine {sha}", user, time)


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
        with patch.dict(verify_reviews.__globals__, items=lambda path: iter(fixtures[path]),
                        api=lambda path: pr if path == "pulls/1" else self.fail(path)), \
             contextlib.redirect_stdout(io.StringIO()):
            if accepted:
                verify_reviews(1, HEAD)
            else:
                with self.assertRaises(Rejected):
                    verify_reviews(1, HEAD)

    def test_single_clean_routine(self):
        self.check()
        self.check(comments=[request(time="2027-01-01T01:00:00Z"), receipt(), summary(), scope()])

    def test_scope_authority(self):
        for marker in [None, scope(OLD), scope(user=OTHER), scope(user={"id": policy["OWNER_ID"], "type": "Bot"}),
                       scope(time="2027-01-01T01:00:00Z")]:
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

    def test_broader_review_evidence_retains_two_passes(self):
        for state in ["CHANGES_REQUESTED", "COMMENTED", "DISMISSED", "APPROVED"]:
            with self.subTest(state=state):
                review = dict(comment("Independent review findings", OTHER), state=state, commit_id=HEAD)
                self.check(reviews=[review], accepted=False)
        self.check(inline=[{"user": OTHER}], accepted=False)
        self.check(reviews=[receipt()], comments=[summary(), scope()])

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
