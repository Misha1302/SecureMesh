import subprocess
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


if __name__ == "__main__":
    unittest.main()
