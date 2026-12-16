from .support import Case


class Nesting(Case):
    def test_a_root_inside_another_root_is_refused(self):
        self.start_job()
        inner = self.root / "services" / "api"
        inner.mkdir(parents=True)
        self.git("init", "-q", repo=inner)
        err = self.refused("run", cwd=inner)

        self.assertIn(str(self.root), err)
        self.assertFalse((inner / ".infra-agent").exists())

    def test_a_root_containing_another_root_is_refused(self):
        inner = self.root / "services" / "api"
        inner.mkdir(parents=True)
        self.git("init", "-q", repo=inner)
        self.start_job(cwd=inner)
        err = self.refused("run", host="hostB")

        self.assertIn(str(inner), err)
        self.assertFalse((self.root / ".infra-agent").exists())
