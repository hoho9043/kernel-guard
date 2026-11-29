"""Installer integration tests use isolated prefixes and mocked HTTPS downloads."""
import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = pathlib.Path(self.temp.name)
        self.prefix = self.base / "prefix"
        self.bin = self.base / "bin"
        self.bin.mkdir()
        # Permit the same isolated tests on macOS; no package manager or GRUB is invoked.
        self.mock("uname", '#!/bin/bash\nprintf "Linux\\n"\n')
        self.mock("apt-get", '#!/bin/bash\necho "APT MUST NOT RUN" >&2\nexit 99\n')
        self.mock("curl", '''#!/bin/bash
set -eu
url= out=
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out=$2; shift 2 ;;
    https://*) url=$1; shift ;;
    *) shift ;;
  esac
done
case "$url" in
  */tools/verify.py) cp "$MOCK_SOURCE/tools/verify.py" "$out" ;;
  */kernel-guard.sh) cp "$MOCK_SOURCE/kernel-guard.sh" "$out" ;;
  *) exit 90 ;;
esac
if [ "${MOCK_TAMPER:-}" = 1 ]; then printf 'tamper' >> "$out"; fi
''')
        self.env = dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ["PATH"], MOCK_SOURCE=str(ROOT))

    def mock(self, name, text):
        p = self.bin / name
        p.write_text(text)
        p.chmod(0o755)

    def run_install(self, **env):
        return subprocess.run(
            ["bash", str(ROOT / "install.sh"), "--prefix", str(self.prefix), "--skip-deps"],
            env=dict(self.env, **env), capture_output=True, text=True,
        )

    def test_successful_isolated_install(self):
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        result = subprocess.run([str(self.prefix / "bin/kernel-guard"), "--help"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("menu", result.stdout)
        self.assertNotIn("APT MUST NOT RUN", r.stderr)

    def test_tamper_does_not_create_launcher(self):
        r = self.run_install(MOCK_TAMPER="1")
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse((self.prefix / "bin/kernel-guard").exists())

    def test_existing_unrelated_command_preserved(self):
        command = self.prefix / "bin/kernel-guard"
        command.parent.mkdir(parents=True)
        command.write_text("existing command\n")
        r = self.run_install()
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(command.read_text(), "existing command\n")

    def test_reinstall_preserves_previous_launcher(self):
        self.assertEqual(self.run_install().returncode, 0)
        previous = (self.prefix / "bin/kernel-guard").read_text()
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        backups = list((self.prefix / "lib/kernel-guard/releases").glob("*/previous-launcher"))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), previous)


if __name__ == "__main__":
    unittest.main()
