import hashlib
import importlib.util
import pathlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

MODULE = pathlib.Path(__file__).resolve().parents[1] / "tools" / "verify.py"
spec = importlib.util.spec_from_file_location("verify", MODULE)
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)


class PackageTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.name = "linux-image-1.2.3+_test_amd64.deb"
        self.package = self.root / self.name
        self.package.write_bytes(b"fixture, not an executable Debian package")
        self.digest = hashlib.sha256(self.package.read_bytes()).hexdigest()
        (self.root / "SHA256SUMS").write_text(self.digest + "  " + self.name + "\n")

    def metadata(self, cmd, **kwargs):
        if cmd[0] == "dpkg":
            return "amd64\n"
        return "Package: linux-image-1.2.3+\nVersion: 1.2.3-test\nArchitecture: amd64\n"

    def test_valid_package(self):
        with patch.object(subprocess, "check_output", side_effect=self.metadata):
            self.assertEqual(verify.verify("1.2.3+", self.root)[0]["file"], self.name)

    def test_tampered_package_rejected_before_metadata(self):
        self.package.write_bytes(b"tampered")
        with patch.object(subprocess, "check_output", side_effect=self.metadata), self.assertRaisesRegex(ValueError, "SHA256"):
            verify.verify("1.2.3+", self.root)

    def test_old_extra_package_rejected(self):
        (self.root / "old.deb").write_bytes(b"old")
        with self.assertRaisesRegex(ValueError, "不一致"):
            verify.verify("1.2.3+", self.root)

    def test_duplicate_manifest_entry_rejected(self):
        manifest = self.root / "SHA256SUMS"
        manifest.write_text(manifest.read_text() * 2)
        with self.assertRaisesRegex(ValueError, "重复"):
            verify.verify("1.2.3+", self.root)

    def test_unsafe_release_rejected(self):
        with self.assertRaisesRegex(ValueError, "无效"):
            verify.verify("1.2.3+;reboot", self.root)

    def test_path_traversal_rejected(self):
        (self.root / "SHA256SUMS").write_text(self.digest + "  ../evil.deb\n")
        with self.assertRaisesRegex(ValueError, "非法"):
            verify.verify("1.2.3+", self.root)

    def test_symlink_rejected(self):
        content = self.root / "content"
        self.package.rename(content)
        self.package.symlink_to(content)
        with patch.object(subprocess, "check_output", side_effect=self.metadata), self.assertRaisesRegex(ValueError, "符号链接"):
            verify.verify("1.2.3+", self.root)

    def test_wrong_architecture_rejected(self):
        def metadata(cmd, **kwargs):
            return "arm64\n" if cmd[0] == "dpkg" else self.metadata(cmd)
        with patch.object(subprocess, "check_output", side_effect=metadata), self.assertRaisesRegex(ValueError, "架构"):
            verify.verify("1.2.3+", self.root)

    def test_mislabeled_release_rejected(self):
        with patch.object(subprocess, "check_output", side_effect=self.metadata), self.assertRaisesRegex(ValueError, "release"):
            verify.verify("9.9.9+", self.root)

    def test_headers_without_image_rejected(self):
        def metadata(cmd, **kwargs):
            return self.metadata(cmd).replace("linux-image-", "linux-headers-")
        with patch.object(subprocess, "check_output", side_effect=metadata), self.assertRaisesRegex(ValueError, "必须包含"):
            verify.verify("1.2.3+", self.root)


class GrubTests(unittest.TestCase):
    CONFIG = """menuentry 'Debian GNU/Linux' --class debian $menuentry_id_option 'gnulinux-simple-uuid' {
 linux /boot/vmlinuz-9.9.9+ root=UUID=uuid
}
submenu 'Advanced options for Debian GNU/Linux' $menuentry_id_option 'gnulinux-advanced-uuid' {
 menuentry 'Debian GNU/Linux, with Linux 1.2.3+' --class debian $menuentry_id_option 'gnulinux-1.2.3+-advanced-uuid' {
  linux /boot/vmlinuz-1.2.3+ root=UUID=uuid
 }
 menuentry 'Debian GNU/Linux, with Linux 1.2.3+ (recovery mode)' $menuentry_id_option 'gnulinux-1.2.3+-recovery-uuid' {
  linux /boot/vmlinuz-1.2.3+ root=UUID=uuid single
 }
}
"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.file = pathlib.Path(self.tmp.name) / "grub.cfg"
        self.file.write_text(self.CONFIG)

    def test_uses_exact_normal_entry_not_first_or_recovery(self):
        self.assertEqual(verify.grub_entry("1.2.3+", self.file), "gnulinux-advanced-uuid>gnulinux-1.2.3+-advanced-uuid")

    def test_missing_release_rejected(self):
        with self.assertRaises(ValueError):
            verify.grub_entry("8.8.8+", self.file)

    def test_duplicate_normal_entries_rejected(self):
        self.file.write_text(self.CONFIG + self.CONFIG)
        with self.assertRaises(ValueError):
            verify.grub_entry("1.2.3+", self.file)


if __name__ == "__main__":
    unittest.main()
