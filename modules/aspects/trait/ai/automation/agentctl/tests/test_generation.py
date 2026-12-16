from unittest.mock import patch
import shutil

from agentctl import generation, store
from .support import Case


class Generation(Case):
    def test_only_a_fully_initialized_generation_becomes_current(self):
        base = self.root / ".infra-agent"
        base.mkdir()
        original = generation.first(self.root, "hostA")
        self.assertEqual(generation.first(self.root, "hostB"), original)
        job = {"root": self.root, "generation": original}
        with store.locked(base, "lock"):
            with patch.object(store, "write", side_effect=OSError), self.assertRaises(OSError):
                generation.replace(self.root, "hostB")
            with generation.locked(job):
                self.assertTrue((generation.meta(job) / "jobs").is_dir())
            new = generation.replace(self.root, "hostB")
        self.assertNotEqual(original, new["generation"])
        self.assertTrue(generation.meta(job).is_dir())
        with self.assertRaisesRegex(generation.Refused, "失效"), generation.locked(job):
            self.fail("旧代应被拒绝")

    def test_updates_never_rebuild_a_removed_generation_directory(self):
        directory = self.tmp / "meta" / "obsolete"
        directory.mkdir(parents=True)
        shutil.rmtree(directory)
        with self.assertRaises(FileNotFoundError):
            store.write(directory / "file", {})
        with self.assertRaises(FileNotFoundError):
            store.append(directory / "journal", {})
        with self.assertRaises(FileNotFoundError), store.locked(directory):
            self.fail("不应取得已删除代的锁")
        self.assertFalse(directory.exists())
