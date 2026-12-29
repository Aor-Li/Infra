from concurrent.futures import ThreadPoolExecutor
from itertools import count
from unittest.mock import patch

from agentctl import jobs
from agentctl.context import Context
from .support import Case


class JobIds(Case):
    def test_reserved_ids_survive_loss_of_local_records_and_skip_existing_materials(self):
        old = "a" * 24
        (self.root / ".infra-agent/jobs" / ("j" + old)).mkdir(parents=True)
        ctx = Context(self.env(), self.root)
        with patch.object(jobs.secrets, "token_hex", side_effect=[old, "b"*24, "b"*24, "c"*24]):
            first = jobs.new_id(ctx, self.root)
            second = jobs.new_id(ctx, self.tmp)
        self.assertEqual([first, second], ["j" + "b"*24, "j" + "c"*24])

    def test_concurrent_hosts_drawing_the_same_first_candidate_get_distinct_ids(self):
        numbers = count()
        def draw(size):
            value = max(0, next(numbers) - 1)
            return value.to_bytes(size, "big").hex()
        def reserve(host):
            return jobs.new_id(Context(self.env(host=host), self.root), self.root)
        with patch.object(jobs.secrets, "token_hex", side_effect=draw), ThreadPoolExecutor(2) as pool:
            ids = list(pool.map(reserve, ["hostA", "hostB"]))
        self.assertNotEqual(*ids)
        self.assertTrue(all(len(job) > 5 for job in ids))

    def test_independent_state_dirs_cannot_register_the_same_root_materials(self):
        from agentctl import cli
        from argparse import Namespace
        from threading import Event
        first = Event()
        release = Event()
        create = jobs.create
        numbers = count()
        def draw(size):
            return max(0, next(numbers) - 1).to_bytes(size, "big").hex()
        def delayed(ctx, **kwargs):
            job = create(ctx, **kwargs)
            if ctx.host == "A":
                first.set()
                self.assertTrue(release.wait(5))
            return job
        args = Namespace(account=None, harness=None, bare=False, role="reviewer", force=False, continue_from=None, rest=[])
        def start(host):
            ctx = Context(self.env(host=host, state=self.tmp / host), self.root)
            cli.cmd_run(ctx, args)
        with patch.object(jobs.secrets, "token_hex", side_effect=draw), patch.object(jobs, "create", delayed), \
                patch.object(cli, "exec_main"), ThreadPoolExecutor(2) as pool:
            a = pool.submit(start, "A")
            self.assertTrue(first.wait(5))
            b = pool.submit(start, "B")
            try:
                b.result(timeout=0.3)
            except TimeoutError:
                pass
            finally:
                release.set()
            a.result()
            b.result()
        self.assertEqual(len(list((self.root / ".infra-agent/jobs").iterdir())), 2)
