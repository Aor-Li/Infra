import json

from .support import Case


class Legacy(Case):
    def test_first_generation_refuses_old_locks_even_after_local_stop(self):
        old_id = "j1234"
        old_jobs = self.state / "host/hostA/jobs"
        old_jobs.mkdir(parents=True)
        (old_jobs / f"{old_id}.json").write_text(json.dumps({
            "job": old_id, "host": "hostA", "root": str(self.root), "status": "active",
            "role": "orchestrator", "delegates": ["reviewer"], "created": 1}))
        base = self.root / ".infra-agent"
        (base / "occupancy").mkdir(parents=True)
        task = base / "task.json"
        task.write_text(json.dumps({"job": old_id, "host": "hostA", "playbook": "feature"}))
        occupied = base / "occupancy/j4321-r2.json"
        occupied.write_text(json.dumps({"job": "j4321", "host": "hostB"}))
        old_files = {p: p.read_bytes() for p in (task, occupied)}
        for action in ("show", "resume"):
            self.refused(action, old_id)
        err = self.refused("run")
        for text in (old_id, "hostA", "j4321", "hostB", "--force", "stop"):
            self.assertIn(text, err)
        self.ok("stop", old_id)
        self.refused("run")
        self.assertFalse((base / "current").exists())
        self.start_job("--force")
        self.assertEqual(old_files, {p: p.read_bytes() for p in old_files})
