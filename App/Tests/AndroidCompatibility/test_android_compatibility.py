"""Packaging and Android policy regressions; run in a container with unittest.

ELF/ZIP inputs below are synthetic metadata fixtures, not runnable Android apps.
"""
import importlib.util
import struct
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

APP = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("artifact", APP / "scripts/verify-android-artifact.py")
artifact = importlib.util.module_from_spec(spec)
spec.loader.exec_module(artifact)
ANDROID = "{http://schemas.android.com/apk/res/android}"


def elf(needed=(), alignment=16384, machine=183):
    data = bytearray(1024)
    data[:16] = b"\x7fELF\x02\x01\x01" + bytes(9)
    struct.pack_into("<HHIQQQIHHHHHH", data, 16, 3, machine, 1, 0, 64, 0, 0, 64, 56, 2, 0, 0, 0)
    strings = b"\0"
    entries = []
    for name in needed:
        entries.append((1, len(strings)))
        strings += name.encode() + b"\0"
    entries += [(5, 768), (10, len(strings)), (0, 0)]
    data[768:768 + len(strings)] = strings
    for i, entry in enumerate(entries):
        struct.pack_into("<qQ", data, 256 + i * 16, *entry)
    struct.pack_into("<IIQQQQQQ", data, 64, 1, 5, 0, 0, 0, len(data), len(data), alignment)
    struct.pack_into("<IIQQQQQQ", data, 120, 2, 6, 256, 256, 256, len(entries) * 16, len(entries) * 16, 8)
    return bytes(data)


class ArtifactTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.libs = {
            "libDontUnplugThat.so": elf(["libFoundation.so", "libswiftCore.so", "libSwiftJNI.so"]),
            "libFoundation.so": elf(["libswiftCore.so", "libc.so"]),
            "libswiftCore.so": elf(["libc.so", "libdl.so"]),
            "libSwiftJNI.so": elf(["libc.so"]),
        }

    def archive(self, suffix=".apk", aligned=True, extra_abi=False, compressed=False):
        path = Path(self.directory.name) / ("fixture" + suffix)
        prefix = "base/lib/" if suffix == ".aab" else "lib/"
        entries = {prefix + "arm64-v8a/" + name: data for name, data in self.libs.items()}
        if extra_abi:
            entries[prefix + "x86_64/libandroidx.graphics.path.so"] = elf(machine=62)
        with zipfile.ZipFile(path, "w") as archive:
            for name, data in entries.items():
                info = zipfile.ZipInfo(name)
                info.compress_type = zipfile.ZIP_DEFLATED if compressed else zipfile.ZIP_STORED
                if aligned:
                    padding = -(archive.fp.tell() + 30 + len(name.encode())) % 16384
                    if padding < 4:
                        padding += 16384
                    info.extra = struct.pack("<HH", 0xCAFE, padding - 4) + bytes(padding - 4)
                archive.writestr(info, data)
        return path

    def test_complete_aligned_apk(self):
        self.assertEqual(artifact.verify(self.archive()), 4)

    def test_aab_checks_elf_not_zip_offsets(self):
        self.assertEqual(artifact.verify(self.archive(".aab", aligned=False)), 4)

    def test_compressed_apk_does_not_require_zip_alignment(self):
        self.assertEqual(artifact.verify(self.archive(aligned=False, compressed=True)), 4)

    def test_dependency_only_abi_rejected(self):
        with self.assertRaisesRegex(ValueError, "unsupported packaged ABI"):
            artifact.verify(self.archive(extra_abi=True))

    def test_missing_app_rejected(self):
        del self.libs["libDontUnplugThat.so"]
        with self.assertRaisesRegex(ValueError, "missing app/runtime"):
            artifact.verify(self.archive())

    def test_transitive_runtime_dependency_rejected(self):
        self.libs["libFoundation.so"] = elf(["lib_FoundationICU.so"])
        with self.assertRaisesRegex(ValueError, "unpackaged dependencies.*lib_FoundationICU"):
            artifact.verify(self.archive())

    def test_wrong_elf_architecture_rejected(self):
        self.libs["libDontUnplugThat.so"] = elf(machine=62)
        with self.assertRaisesRegex(ValueError, "ARM64 ELF"):
            artifact.verify(self.archive())

    def test_4kb_elf_rejected_in_apk_and_aab(self):
        self.libs["libswiftCore.so"] = elf(alignment=4096)
        for suffix in (".apk", ".aab"):
            with self.subTest(suffix=suffix), self.assertRaisesRegex(ValueError, "LOAD segment"):
                artifact.verify(self.archive(suffix))

    def test_misaligned_uncompressed_apk_rejected(self):
        with self.assertRaisesRegex(ValueError, "ZIP aligned"):
            artifact.verify(self.archive(aligned=False))

    def test_truncated_elf_rejected(self):
        self.libs["libDontUnplugThat.so"] = elf()[:80]
        with self.assertRaisesRegex(ValueError, "program headers"):
            artifact.verify(self.archive())


class AndroidPolicyTests(unittest.TestCase):
    def setUp(self):
        self.manifest = ET.parse(APP / "Android/app/src/main/AndroidManifest.xml").getroot()

    def test_callback_reuses_waiting_activity_and_matches_dependency_probe(self):
        activity = self.manifest.find("application/activity")
        self.assertEqual(activity.get(ANDROID + "launchMode"), "singleTask")
        data = activity.find("intent-filter/data")
        self.assertEqual(data.get(ANDROID + "scheme"), "dontunplugthat")
        self.assertEqual(data.get(ANDROID + "host"), "auth")
        for key in ("path", "pathPrefix", "pathPattern"):
            self.assertIsNone(data.get(ANDROID + key), "Skip probes scheme://auth without a path")

    def test_cloud_backup_and_oem_transfer_exclude_all_private_storage(self):
        app = self.manifest.find("application")
        self.assertEqual(app.get(ANDROID + "allowBackup"), "false")
        self.assertEqual(app.get(ANDROID + "fullBackupContent"), "@xml/backup_rules")
        self.assertEqual(app.get(ANDROID + "dataExtractionRules"), "@xml/data_extraction_rules")
        resources = APP / "Android/app/src/main/res/xml"
        policies = [ET.parse(resources / "backup_rules.xml").getroot()]
        policies.extend(ET.parse(resources / "data_extraction_rules.xml").getroot())
        self.assertEqual(len(policies), 3)
        for policy in policies:
            with self.subTest(policy=policy.tag):
                excluded = {(e.get("domain"), e.get("path")) for e in policy.findall("exclude")}
                for domain in ("root", "file", "database", "sharedpref", "external",
                               "device_root", "device_file", "device_database", "device_sharedpref"):
                    self.assertIn((domain, "."), excluded)


if __name__ == "__main__":
    unittest.main()
