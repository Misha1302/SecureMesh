import copy
import hashlib
import json
import subprocess
import tempfile
import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/"scripts"))
from check_v3_completion import pending


class Stages(unittest.TestCase):
    def test_scopes_and_conditional_are_cumulative(self):
        rows = [dict(ID=stage,Stage=stage,Status="BLOCKED") for stage in ("CORE","FULL","PRODUCTION","CONDITIONAL")]
        for stage, count in (("core",2),("full",3),("production",4)):
            with self.subTest(stage=stage):
                self.assertEqual(len(pending(rows,stage,ROOT)),count)

    def test_recorded_pass_needs_relevant_checkout_evidence(self):
        row = dict(ID="V3-09",Stage="CORE",Status="PASS",Commit=subprocess.check_output(["git","rev-parse","HEAD"], cwd=ROOT, text=True).strip(),Environment="fixture",
                   Evidence="reports/evidence/modernization-integrated.json",ExitCode="0")
        self.assertEqual(pending([row],"full",ROOT),[])
        for change in ({"Evidence":"."},{"Evidence":"../missing"},{"ExitCode":"1"},{"Environment":""},{"Commit":"unknown"}):
            self.assertEqual(pending([row|change],"full",ROOT),[("V3-09","INSUFFICIENT_EVIDENCE")])


class AddendumEvidence(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve() / "repo"
        self.root.mkdir()
        self.git("init", "--quiet")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "test@example.invalid")
        self.git("commit", "--quiet", "--allow-empty", "-m", "Build revision")
        sha = self.git("rev-parse", "HEAD")
        self.row = dict(ID="PQ-01", Stage="CORE", Status="PASS", Commit=sha, Environment="Linux runner",
                        Evidence="receipt.json", ExitCode="0")
        def artifact(name, content):
            (self.root / name).write_bytes(content)
            return {"path": name, "sha256": hashlib.sha256(content).hexdigest()}
        self.build = artifact("bundle", b"tested package")
        self.raw = artifact("raw.txt", b"positive and negative trials finished")
        self.test = {"argv": ["fixture", "--check"], "exit_code": 0, "artifacts": [self.raw]}
        self.doc = {"version": 1, "requirement_id": self.row["ID"], "commit": sha,
                    "environment": self.row["Environment"], "platform": "linux-x64",
                    "build": {"id": "test-linux-build", **self.build}, "tests": [self.test]}

    def git(self, *args):
        return subprocess.check_output(["git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                                        *args], cwd=self.root, text=True).strip()

    def commit_doc(self, doc):
        (self.root / "receipt.json").write_text(json.dumps(doc))
        self.git("add", "receipt.json")
        self.git("commit", "--allow-empty", "--quiet", "-m", "Capture receipt")

    def denied(self, **changes):
        row = self.row | changes
        self.assertEqual(pending([row], "full", self.root), [(row["ID"], "INSUFFICIENT_EVIDENCE")])

    def test_positive_and_failed_or_substituted_receipts(self):
        for requirement in ("PQ-01", "PQ-07", "NET-T08", "NET-T09", "NET-T10", "NET-T11", "NET-T12", "NET-T13", "NET-T14", "NET-T15", "NET-T16", "NET-T17", "NET-T18", "NET-T19", "NET-T20", "NET-T21", "NET-T22", "NET-T23", "NET-T24", "PQ-08", "PQ-09", "PQ-10", "PQ-11", "PQ-12", "PQ-13"):
            self.commit_doc(self.doc | {"requirement_id": requirement})
            self.assertEqual(pending([self.row | {"ID": requirement}], "full", self.root), [])
        for change in ({"platform": ""}, {"environment": "unmeasured host"}, {"commit": "f" * 40},
                       {"version": True}, {"tests": []}, {"tests": [self.test | {"argv": []}]},
                       {"tests": [self.test | {"exit_code": False}]},
                       {"tests": [self.test | {"exit_code": 1}]}, {"tests": [self.test | {"artifacts": []}]},
                       {"build": self.build}, {"build": self.doc["build"] | {"sha256": "0"*64}}):
            with self.subTest(change=change):
                self.commit_doc(self.doc | change)
                self.denied()
        self.commit_doc(self.doc)
        self.denied(Commit=self.row["Commit"][:7])
        self.denied(ID="PQ-02")
        for requirement in ("NET-T09", "NET-T10", "NET-T11", "NET-T12", "NET-T13", "NET-T14", "NET-T15", "NET-T16", "NET-T17", "NET-T18", "NET-T19", "NET-T20", "NET-T21", "NET-T22", "NET-T23", "NET-T24", "PQ-08", "PQ-09", "PQ-10", "PQ-11", "PQ-12", "PQ-13"):
            self.denied(ID=requirement, Evidence="raw.txt")
        (self.root / "receipt.json").write_text(json.dumps(self.doc | {"platform":"different"}))
        self.denied()
        self.commit_doc(self.doc)
        (self.root / "raw.txt").write_text("modified")
        self.denied()
        (self.root / "raw.txt").unlink()
        self.denied()

    def test_physical_ble_evidence(self):
        self.row.update(ID="NET-T01", Stage="FULL", Environment="phone lab")
        self.doc.update(requirement_id="NET-T01", environment="phone lab", platform="Android and iOS")
        def record(batches):
            trials = []
            for index, batch in enumerate(batches):
                path = self.root / f"result-{index}.json"
                data = json.dumps({"schema": "securemesh.net-t01.v1", "runs": batch}).encode()
                path.write_bytes(data)
                artifact = {"path": path.name, "sha256": hashlib.sha256(data).hexdigest(),
                            "role": "net-t01-runs"}
                trials.append(self.test | {"artifacts": [artifact, self.raw]})
            self.commit_doc(self.doc | {"tests": trials})

        runs = []
        for platforms in (("android", "android"), ("ios", "android"), ("ios", "ios")):
            for mode in ("foreground", "background", "screen-lock"):
                phones = [{"platform": os, "kind": "physical-phone", "ip_available": False}
                          for os in platforms]
                ids = ["test-a", "test-b"]  # Independent trials may reuse a fixture.
                runs.append(dict(phones=phones, mode=mode, manual_transfer_actions=0,
                                 transports_used=["ble"], already_trusted=True, queued_out_of_range=True,
                                 brought_into_range=True, accepted_ids=ids, stored_ids=ids[::-1], decrypted_ids=ids))

        self.commit_doc(self.doc)
        self.denied()  # A successful generic command with a raw log proves no physical trial.
        for batches in ([runs], [[run] for run in runs]):
            record(batches)
            self.assertEqual(pending([self.row], "full", self.root), [])
        (self.root / "result-0.json").write_text("{}")
        self.denied()
        record([runs[:-1]])
        self.denied()
        first = runs[0]
        for field, value in (("ip_available", True), ("ip_available", 0),
                             ("platform", "linux"), ("kind", "emulator")):
            record([[first | {"phones": [first["phones"][0], first["phones"][1] | {field: value}]}, *runs[1:]]])
            self.denied()
        for change in ({"mode": "unknown"}, {"transports_used": ["ble", "wifi"]},
                       {"manual_transfer_actions": False}, {"manual_transfer_actions": 1},
                       {"already_trusted": False}, {"queued_out_of_range": False}, {"brought_into_range": False},
                       {"accepted_ids": []}, {"accepted_ids": [" "]}, {"stored_ids": ["test-missing"]},
                       {"decrypted_ids": [*first["decrypted_ids"], first["decrypted_ids"][0]]}):
            with self.subTest(change=change):
                record([[first | change, *runs[1:]]])
                self.denied()

    def test_transitive_dtn_evidence(self):
        # Synthetic schema fixtures only. Each trace stands for one independent trial.
        self.row.update(ID="NET-T03", Stage="FULL")
        self.doc["requirement_id"] = "NET-T03"
        digest = hashlib.sha256(b"format fixture").hexdigest()
        def trace(n):
            nodes = ["A", *[f"R{i}" for i in range(n)], "B"]
            route = list(reversed(nodes)) if n < 2 else ["B", "X", "A"]
            return dict(
                sender="A", recipient="B", message_id="test-m", inner_sha256=digest,
                client_instances={label: f"install-{label}" for label in nodes + route},
                manual_transfer_actions=0, endpoints_in_range=n == 0,
                hops=[{"from": a, "to": b, "contact_start": 3*i, "contact_end": 3*i+1,
                       "message_id": "test-m", "inner_sha256": digest, "transport": "ble" if i==0 else "ip"}
                      for i, (a,b) in enumerate(zip(nodes, nodes[1:]))],
                relay_inspections={label: dict(consented=True, mls_member=False, chat_keys_found=False,
                                               plaintext_found=False, decrypted=False, restarted_at=3*i+2)
                                   for i, label in enumerate(nodes[1:-1])},
                stored_ids=["test-m"], decrypted_ids=["test-m"], visible_ids=["test-m"],
                ack=dict(issued_by="B", message_id="test-m", context_verified_by="A", authenticated=True,
                         after_durable_ingest=True, sender_delivered_before_ack=False,
                         sender_delivered_after_ack=True, route=route))

        def record(batches):
            trials = []
            for index, batch in enumerate(batches):
                path = self.root / f"dtn-{index}.json"
                data = json.dumps({"schema":"securemesh.net-t03.v1", "runs":batch}).encode()
                path.write_bytes(data)
                artifact = {"path":path.name, "sha256":hashlib.sha256(data).hexdigest(),
                            "role":"net-t03-runs"}
                trials.append(self.test | {"artifacts":[artifact]})
            self.commit_doc(self.doc | {"tests":trials})

        self.commit_doc(self.doc)
        self.denied()
        good = [trace(n) for n in range(4)]
        for batches in ([good], [[run] for run in good]):
            record(batches)
            self.assertEqual(pending([self.row], "full", self.root), [])
        (self.root / "dtn-2.json").write_text("modified")
        self.denied()
        for i in range(4):
            record([good[:i]+good[i+1:]])
            self.denied()

        # Mutate a single mandatory observation in the four-client path.
        for keys, value in [
            (["hops",1,"from"], "B"), (["hops",1,"to"], "A"),
            (["hops",1,"contact_start"], 1), (["hops",1,"message_id"], "other"),
            (["hops",1,"inner_sha256"], "0"*64), (["hops",1,"transport"], "typo"),
            (["manual_transfer_actions"], False), (["endpoints_in_range"], True),
            (["client_instances","R1"], "install-R0"), (["relay_inspections"], {}),
            (["relay_inspections","R0","restarted_at"], 4),
            (["relay_inspections","R0","consented"], False), (["relay_inspections","R0","mls_member"], True),
            (["relay_inspections","R0","chat_keys_found"], True), (["relay_inspections","R0","plaintext_found"], True),
            (["visible_ids"], ["test-m","test-m"]), (["decrypted_ids"], []),
            (["ack","issued_by"], "R0"), (["ack","authenticated"], False),
            (["ack","context_verified_by"], "R1"), (["ack","message_id"], "other"),
            (["ack","after_durable_ingest"], False), (["ack","sender_delivered_before_ack"], True),
            (["ack","route"], ["B","R0"]),
        ]:
            with self.subTest(field=keys):
                runs = copy.deepcopy(good)
                target = runs[2]
                for key in keys[:-1]:
                    target = target[key]
                target[keys[-1]] = value
                record([runs])
                self.denied()

        for missing in ("restart", "alternate", "mixed"):
            runs = copy.deepcopy(good)
            for run in runs:
                if missing == "restart":
                    for inspection in run["relay_inspections"].values():
                        inspection.pop("restarted_at")
                elif missing == "alternate":
                    run["ack"]["route"] = ["B", *[h["from"] for h in run["hops"][::-1]]]
                    run["client_instances"].pop("X", None)
                else:
                    for hop in run["hops"]:
                        hop["transport"] = "ble"
            record([runs])
            self.denied()

    def test_artifacts_cannot_escape_repository(self):
        outside = self.root.parent / "elsewhere"
        outside.write_bytes((self.root / "raw.txt").read_bytes())
        (self.root / "link").symlink_to(outside)
        for value in ("../elsewhere", str(outside), "link", ".git/config"):
            with self.subTest(value=value):
                self.commit_doc(self.doc | {"tests": [self.test | {"artifacts": [self.raw | {"path": value}]}]})
                self.denied()


if __name__ == "__main__":
    unittest.main()
