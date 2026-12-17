import json

from .support import Case


class Layout(Case):
    def test_first_run_records_generation_and_separates_materials(self):
        job = self.start_job()
        base = self.root / ".infra-agent"
        current = json.loads((base / "current").read_text())
        self.assertIsInstance(current["protocol"], int)
        self.assertEqual(current["host"], "hostA")
        self.assertTrue((base / "lock").is_file())
        generation = current["generation"]
        self.assertTrue((base / "meta" / generation / "jobs" / job / "manifest.json").is_file())
        self.assertTrue((base / "jobs" / job / "runs/r1").is_dir())
        self.assertEqual(self.json("list")[0]["generation"], generation)
        self.assertEqual(self.launches()[0]["env"]["INFRA_AGENT_GENERATION"], generation)

