import io
import tarfile
import tempfile
import unittest
from pathlib import Path

from prepare_native_dependencies import extract_source


class DependencyArchiveTests(unittest.TestCase):
    def test_safe_source_is_extracted(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            archive = root / "source.tar.gz"
            with tarfile.open(archive, "w:gz") as output:
                item = tarfile.TarInfo("source/lib/client.c")
                item.size = 4
                output.addfile(item, io.BytesIO(b"code"))
            extract_source(archive, root / "out")
            self.assertEqual((root / "out/source/lib/client.c").read_bytes(), b"code")

    def test_traversal_and_links_are_rejected_before_extracting(self):
        for name, kind, target in [("../outside", tarfile.REGTYPE, ""),
                                   ("/outside", tarfile.REGTYPE, ""),
                                   ("source/link", tarfile.SYMTYPE, "../../outside"),
                                   ("source/link", tarfile.LNKTYPE, "../../outside")]:
            with self.subTest(name=name, kind=kind), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                archive = root / "source.tar.gz"
                with tarfile.open(archive, "w:gz") as output:
                    good = tarfile.TarInfo("source/valid.c")
                    output.addfile(good, io.BytesIO())
                    item = tarfile.TarInfo(name)
                    item.type, item.linkname = kind, target
                    output.addfile(item, io.BytesIO())
                with self.assertRaises(ValueError):
                    extract_source(archive, root / "out")
                self.assertFalse((root / "out/source/valid.c").exists())


if __name__ == "__main__":
    unittest.main()
