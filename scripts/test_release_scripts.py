#!/usr/bin/env python3
"""Unit tests for Android release and manifest verification scripts."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from scripts import publish_update, release_android  # noqa: E402


class PublishUpdateTests(unittest.TestCase):
    def test_parse_badging_extracts_identity_fields(self) -> None:
        sample = (
            "package: name='in.anisparvez.media_server_client' "
            "versionCode='161' versionName='1.4.15-sec.1' platformBuildVersionName='16'\n"
            "minSdkVersion:'24'\n"
            "targetSdkVersion:'36'\n"
        )
        parsed = publish_update.parse_badging(sample)
        self.assertEqual(
            parsed,
            {
                "packageId": "in.anisparvez.media_server_client",
                "versionCode": "161",
                "versionName": "1.4.15-sec.1",
                "minSdk": "24",
                "targetSdk": "36",
            },
        )


class ReleaseAndroidTests(unittest.TestCase):
    def test_next_version_code_increments_registry_baseline(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            reg_path = Path(tmpdir) / "version_registry.json"
            reg_path.write_text(
                json.dumps(
                    {
                        "lastVersionCode": 160,
                        "channels": {
                            "production": {"versionCode": 160},
                            "developer": {"versionCode": 159},
                        },
                    }
                ),
                encoding="utf-8",
            )
            with mock.patch.object(
                release_android, "probe_connected_device_max_version_code", return_value=0
            ):
                self.assertEqual(release_android.next_version_code(reg_path, None), 161)
                with self.assertRaises(SystemExit):
                    release_android.next_version_code(reg_path, 160)

    def test_build_apk_passes_obfuscate_and_split_debug_info(self) -> None:
        captured: list[list[str]] = []

        def fake_run(cmd: list[str], cwd: str | None = None):
            captured.append(cmd)
            return mock.Mock(returncode=0)

        expected_apk = release_android.FLUTTER_CLIENT_DIR / release_android.APK_RELATIVE_PATH
        with (
            mock.patch.object(release_android.subprocess, "run", side_effect=fake_run),
            mock.patch.object(Path, "is_file", return_value=True),
        ):
            apk = release_android.build_apk("flutter", "1.4.15-sec.1", 161)

        self.assertEqual(apk, expected_apk)
        self.assertEqual(len(captured), 1)
        cmd = captured[0]
        self.assertIn("--release", cmd)
        self.assertIn("--obfuscate", cmd)
        self.assertTrue(
            any(arg.startswith("--split-debug-info=") for arg in cmd),
            f"Expected --split-debug-info in {cmd}",
        )
        self.assertIn("--build-name=1.4.15-sec.1", cmd)
        self.assertIn("--build-number=161", cmd)


if __name__ == "__main__":
    unittest.main()
