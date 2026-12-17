import json
import os
import subprocess
import sys

from .support import Case


class StateMove(Case):
    def migrate(self, **kw):
        p = subprocess.run([sys.executable, "-m", "agentctl.migrate"], cwd=self.tmp,
                           env=self.env(**kw), capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p

    def test_moves_only_own_registrations_and_repins_their_catalogs(self):
        old = self.state
        (old / "jobs").mkdir()
        for job, host in (("j000a", "hostA"), ("j000b", "hostB")):
            (old / "jobs" / f"{job}.json").write_text(json.dumps({"job": job, "host": host}))
            links = old / "gcroots" / job
            links.mkdir(parents=True)
            (links / self.catalog.name).symlink_to(self.catalog)
        self.migrate()
        self.migrate()
        local = old / "host/hostA"
        self.assertTrue((local / "jobs/j000a.json").is_file())
        self.assertEqual(os.readlink(local / "gcroots/j000a" / self.catalog.name), str(self.catalog))
        self.assertFalse((old / "gcroots/j000a").exists())
        self.assertFalse((old / "jobs/j000a.json").exists())
        self.assertTrue((old / "jobs/j000b.json").is_file())
        self.assertTrue((old / "gcroots/j000b" / self.catalog.name).is_symlink())
        self.assertFalse((old / "host/hostB").exists())

    def test_old_account_is_available_to_both_hosts_without_overwriting_an_existing_login(self):
        shared = self.tmp / "shared/accounts"
        args = {"extra": {"INFRA_AGENT_SHARED_ACCOUNTS": str(shared)}}
        for host in ["hostA", "hostB"]:
            state = self.tmp / host
            old = state / "accounts/own"
            old.mkdir(parents=True)
            (old / "auth.json").write_text(host)
            self.migrate(host=host, state=state, **args)
        self.assertEqual((shared / "own/auth.json").read_text(), "hostA")
        self.assertEqual((self.tmp / "hostB/accounts/own/auth.json").read_text(), "hostB")
