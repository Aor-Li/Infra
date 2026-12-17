import json
from unittest.mock import patch

from agentctl import jobs, roots, store
from agentctl.context import Context, Refused
from .race_support import PausedProcess


class Registry(PausedProcess):
    def test_establishing_parent_and_child_exclude_each_other_before_mkdir(self):
        for child_first in (False, True):
            parent = self.tmp / f"outer-{child_first}"
            child = parent / "inner"
            child.mkdir(parents=True)
            first, second = (child, parent) if child_first else (parent, child)
            with self.subTest(first=first):
                with self.paused(("run",), f"""
                    def gate(event, args):
                        if event == "os.mkdir" and str(args[0]) == {str(first / ".infra-agent")!r}:
                            pause()
                    sys.addaudithook(gate)
                """, cwd=first) as proc:
                    self.assertFalse((first / ".infra-agent").exists())
                    self.assertIn(str(first), self.refused("run", cwd=second, host="hostB"))
                self.assertEqual(proc.returncode, 0)

    def test_a_legacy_inner_root_is_backfilled_on_first_use(self):
        inner = self.root / "inner"
        (inner / ".infra-agent").mkdir(parents=True)
        jobs_dir = self.state / "host/hostA/jobs"
        jobs_dir.mkdir(parents=True)
        (jobs_dir / "j1234.json").write_text(json.dumps({"host": "hostA", "root": str(inner)}))
        self.assertIn(str(inner), self.refused("run"))

    def test_only_owner_can_expire_a_registration_and_only_on_the_original_filesystem(self):
        inner = self.root / "child"
        inner.mkdir()
        ctx = Context(self.env(), self.root)
        roots.establish(ctx, inner)
        (inner / ".infra-agent").rmdir()
        with self.assertRaises(Refused):
            roots.establish(Context(self.env(host="hostB"), self.root), self.root)
        with patch.object(roots, "_device", return_value=-1), self.assertRaises(Refused):
            roots.establish(ctx, self.root)
        roots.establish(ctx, self.root)

    def test_orphaned_reservation_expires_only_on_owner_after_process_identity_changes(self):
        ctx = Context(self.env(), self.root)
        inner = self.root / "child"
        inner.mkdir()
        pending = jobs.this_process(ctx)
        table = self.state / "roots/roots.json"
        table.parent.mkdir()
        store.write(table, [{"host": ctx.host, "root": str(inner), "device": inner.stat().st_dev,
                             "pending": pending}])
        with self.assertRaises(Refused):
            roots.establish(ctx, self.root)
        pending["started"] = "reused"
        store.write(table, [{"host": ctx.host, "root": str(inner), "device": inner.stat().st_dev,
                             "pending": pending}])
        with self.assertRaises(Refused):
            roots.establish(Context(self.env(host="hostB"), self.root), self.root)
        roots.establish(ctx, self.root)

    def test_shared_path_warning_uses_real_directory_boundaries(self):
        share = self.tmp / "share"
        share.mkdir()
        alias = self.tmp / "alias"
        alias.symlink_to(share, target_is_directory=True)
        catalog = json.loads(self.catalog.read_text())
        catalog["sharedPaths"] = [str(alias)]
        self.catalog.write_text(json.dumps(catalog))
        root = share / "project"
        root.mkdir()
        self.assertIn("~/.infra", self.ok("run", cwd=root).stderr)
        self.assertNotIn("~/.infra", self.ok("run", "--role", "reviewer", cwd=root, state=alias / "state").stderr)
        sibling = self.tmp / "share-more"
        sibling.mkdir()
        self.assertNotIn("~/.infra", self.ok("run", cwd=sibling).stderr)
