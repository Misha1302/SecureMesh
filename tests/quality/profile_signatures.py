"""Real, ephemeral SSH signatures; the fixture contains only synthetic release data."""
from datetime import date, timedelta
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from profile_signatures import verify_release


class ProfileSignatures(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bundle = self.root / "app"
        self.bundle.write_bytes(b"fixture bundle")
        self.candidate = sha256(self.bundle.read_bytes()).hexdigest()
        self.scope = dict(candidate_sha256=self.candidate, platform="ios", profile="standard")
        spec = sha256(b"owner requirements").hexdigest()
        rule = {"expires":str(date.today()+timedelta(days=2)), "distribution_identity":"Lab",
                "spec_sha256":spec}
        self.checks = {}
        for role, name in (("build","signed-build"), ("audit","independent-review")):
            key = self.root / role
            subprocess.run(["ssh-keygen","-q","-t","ed25519","-N","","-f",str(key)], check=True)
            rule[role+"_key"] = " ".join(Path(str(key)+".pub").read_text().split()[:2])
            self.checks[name] = {"artifact":name+".json"}
        self.policy = self.root / "policy.json"
        pin = subprocess.check_output(["git","rev-parse",":tooling/compilationlab"], cwd=Path(__file__).resolve().parents[2], text=True).strip()
        self.policy.write_text(json.dumps({"framework_commit":pin, "platforms":{"ios":{"standard":rule}}}))
        self.matrix = {"spec_sha256":spec,"platforms":{"ios":{"profiles":{"standard":{"checks":self.checks}}}}}
        self.sign("build","signed-build",dict(self.scope, platform_signature_verified=True, distribution_identity="Lab"))
        self.report = self.root / "audit.txt"
        self.report.write_text("Synthetic offline review")
        self.audit = dict(self.scope, decision="PASS", spec_sha256=spec,
                          evidence_sha256={"signed-build":self.checks["signed-build"]["sha256"]},
                          audit_report=self.report.name, audit_report_sha256=sha256(self.report.read_bytes()).hexdigest())
        self.sign("audit","independent-review",self.audit)

    def sign(self, role, name, record):
        path = self.root / self.checks[name]["artifact"]
        path.write_text(json.dumps(record))
        Path(str(path)+".sig").unlink(missing_ok=True)
        subprocess.run(["ssh-keygen","-q","-Y","sign","-f",str(self.root/role),
                        "-n",f"securemesh-profile-{role}-v1",str(path)],check=True)
        self.checks[name]["sha256"] = sha256(path.read_bytes()).hexdigest()

    def verify(self):
        verify_release(self.root,self.matrix,"ios","standard",self.candidate,self.bundle,self.policy)

    def test_signature_requires_exact_bundle_report_and_covered_evidence(self):
        self.verify()
        self.bundle.write_bytes(b"another build")
        with self.assertRaisesRegex(ValueError,"bundle"):
            self.verify()
        self.bundle.write_bytes(b"fixture bundle")
        self.checks["SEC-01"] = {"sha256":"0"*64}
        with self.assertRaisesRegex(ValueError,"criteria"):
            self.verify()
        del self.checks["SEC-01"]
        self.report.write_text("another report")
        with self.assertRaisesRegex(ValueError,"report"):
            self.verify()

    def test_external_policy_rejects_another_validator_revision(self):
        policy=json.loads(self.policy.read_text())
        self.policy.write_text(json.dumps(policy | {"framework_commit":"0"*40}))
        with self.assertRaisesRegex(ValueError, "trusted revision"):
            self.verify()

    def test_approval_scope_signature_and_signer_separation(self):
        self.sign("audit","independent-review",self.audit | {"platform":"android"})
        with self.assertRaisesRegex(ValueError,"platform"):
            self.verify()
        self.sign("audit","independent-review",self.audit)
        (self.root/"independent-review.json").write_text("{}")
        self.checks["independent-review"]["sha256"] = sha256(b"{}").hexdigest()
        with self.assertRaisesRegex(ValueError,"signature"):
            self.verify()
        policy=json.loads(self.policy.read_text())
        rule=policy["platforms"]["ios"]["standard"]
        rule["audit_key"]=rule["build_key"]
        self.policy.write_text(json.dumps(policy))
        with self.assertRaisesRegex(ValueError,"independent"):
            self.verify()


if __name__ == "__main__":
    unittest.main()
