"""Exercise the literal scanner and a failing policy run in a clean fixture."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from check_glyphs import scalars


class GlyphCheckTests(unittest.TestCase):
    def test_lexer(self):
        cases = [
            ('// "羽"\n"中"', [0x4E2D]),
            ('/* /* "x" */ "羽" */ "δ"', [0x3B4]),
            (r'"\\u{4e2d}\u{4567}"', [0x4567]),
            ('"x \\(foo("嵌")) y"', [ord('嵌')]),
            (r'#"☐ \#u{4e2d}"#', [ord('☐'), 0x4E2D]),
            ('"""🐝\nñ"""', [ord('🐝'), ord('ñ')]),
        ]
        for source, expected in cases:
            with self.subTest(source=source):
                self.assertEqual(list(scalars(source)), expected)

    def test_unreviewed_source(self):
        with tempfile.TemporaryDirectory() as path:
            root = Path(path)
            (root / 'Sources').mkdir()
            scripts = root / 'Scripts'
            scripts.mkdir()
            check = scripts / 'check_glyphs.py'
            shutil.copy(Path(__file__).with_name(check.name), check)
            (scripts / 'reviewed_glyphs.tsv').write_text('# Empty table\n')
            (root / 'Sources' / 'Probe.swift').write_text('let a = "🐝"')
            result = subprocess.run([sys.executable, str(check)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn('U+1F41D', result.stderr)


if __name__ == "__main__":
    unittest.main()
