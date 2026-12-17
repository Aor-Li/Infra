"""第 5b 片的交错验收。只在指定子进程加载探针，用两条管道精确暂停和放行。"""
import os
import select
import subprocess
import textwrap
from contextlib import contextmanager

from .support import Case, PKG_PARENT


class PausedProcess(Case):
    @contextmanager
    def paused(self, args, probe, *, cwd=None, body="", **who):
        ready_r, ready_w = os.pipe()
        go_r, go_w = os.pipe()
        env = self.env(**who)
        hooks = self.tmp / "probe"
        hooks.mkdir(exist_ok=True)
        (hooks / "sitecustomize.py").write_text(textwrap.dedent(f"""
            import os
            import sys
            def pause():
                os.write({ready_w}, b'1')
                assert os.read({go_r}, 1)
        """) + textwrap.dedent(probe))
        env["PYTHONPATH"] = os.pathsep.join((str(hooks), str(PKG_PARENT)))
        with subprocess.Popen(self.command(args, who), cwd=cwd or self.root, env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, pass_fds=(ready_w, go_r)) as proc:
            os.close(ready_w)
            os.close(go_r)
            try:
                proc.stdin.write(body)
                proc.stdin.close()
                proc.stdin = None
                self.assertTrue(select.select([ready_r], [], [], 5)[0], "没有到达暂停点")
                self.assertEqual(os.read(ready_r, 1), b"1", "到达暂停点前已退出")
                yield proc
            finally:
                if proc.poll() is None:
                    try:
                        os.write(go_w, b"1")
                    except BrokenPipeError:
                        pass
                os.close(go_w)
                os.close(ready_r)
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
