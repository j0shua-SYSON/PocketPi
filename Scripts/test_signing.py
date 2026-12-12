from datetime import datetime, timedelta, timezone
import contextlib
import io
import plistlib
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from zipfile import ZipFile

from check_signing import check_identity, inspect, profile_allows


class SigningIdentityTests(unittest.TestCase):
    def setUp(self):
        self.bundle = "com.example.PocketPi"
        self.app_id = "LEGACY1234." + self.bundle
        self.signed = {"application-identifier": self.app_id, "com.apple.developer.team-identifier": "TEAM000001"}
        self.profile = {
            "Entitlements": dict(self.signed),
            "TeamIdentifier": ["TEAM000001"],
            "Platform": ["iOS"],
            "ExpirationDate": datetime.now(timezone.utc) + timedelta(days=1),
            "ProvisionedDevices": ["test-device"],
        }

    def test_explicit_and_final_wildcard_with_legacy_prefix(self):
        for pattern in [self.app_id, "LEGACY1234.*", "LEGACY1234.com.example.*", "LEGACY1234.com.example.Pocket*"]:
            with self.subTest(pattern=pattern):
                self.profile["Entitlements"]["application-identifier"] = pattern
                self.assertIn("Ad hoc", check_identity(self.bundle, self.profile, self.signed))

    def test_rejects_wrong_bundle_and_invalid_wildcards(self):
        for pattern in ["LEGACY1234.com.other.*", "LEGACY1234.com.*.PocketPi", "LEGACY1234.com.?xample.PocketPi", self.app_id + "*"]:
            with self.subTest(pattern=pattern):
                self.assertFalse(profile_allows(pattern, self.app_id))
        self.profile["Entitlements"]["application-identifier"] = "LEGACY1234.com.other.*"
        with self.assertRaisesRegex(ValueError, "bundle ID"):
            check_identity(self.bundle, self.profile, None)

    def test_rejects_signed_prefix_team_and_debug_mismatches(self):
        for key, value, error in [
            ("application-identifier", "TEAM000001." + self.bundle, "App ID"),
            ("com.apple.developer.team-identifier", "OTHERTEAM1", "Team ID"),
            ("get-task-allow", True, "debugging"),
        ]:
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, error):
                check_identity(self.bundle, self.profile, {**self.signed, key: value})

    def test_missing_signed_team(self):
        unsigned_team = dict(self.signed)
        unsigned_team.pop("com.apple.developer.team-identifier", None)
        with self.assertRaisesRegex(ValueError, "Missing signed Team"):
            check_identity(self.bundle, self.profile, unsigned_team)

    def test_share_group_must_match_profile_and_signature(self):
        key = "com.apple.security.application-groups"
        group = "group.com.j0shua.PocketPi"
        with self.assertRaisesRegex(ValueError, "profile must authorize"):
            check_identity(self.bundle, self.profile, self.signed, [group])
        self.profile["Entitlements"][key] = [group]
        with self.assertRaisesRegex(ValueError, "signed App Groups"):
            check_identity(self.bundle, self.profile, self.signed, [group])
        self.signed[key] = [group]
        self.assertIn("Ad hoc", check_identity(self.bundle, self.profile, self.signed, [group]))

    def test_signed_archive_validates_each_extension_identity(self):
        root = Path(__file__).resolve().parents[1] / "work" / "tmp"
        root.mkdir(parents=True, exist_ok=True)
        with TemporaryDirectory(dir=root) as directory:
            ipa = Path(directory) / "fixture.ipa"

            def write_fixture(share_id):
                with ZipFile(ipa, "w") as archive:
                    for suffix, point in [("", None), (".Share", "com.apple.share-services"), (".Status", "com.apple.widgetkit-extension")]:
                        path = "Payload/PocketPi.app"
                        if suffix:
                            path += "/PlugIns/" + suffix[1:] + ".appex"
                        identifier = share_id if suffix == ".Share" else self.bundle + suffix
                        info = {"CFBundleIdentifier": identifier, "CFBundleExecutable": "binary"}
                        if point:
                            info["NSExtension"] = {"NSExtensionPointIdentifier": point}
                        archive.writestr(path + "/Info.plist", plistlib.dumps(info))
                        archive.writestr(path + "/binary", b"fixture")
                        archive.writestr(path + "/embedded.mobileprovision", identifier.encode())

            separate = False
            def profile(payload, folder):
                entitlements = {"application-identifier": "LEGACY1234." + payload.decode(),
                                "com.apple.security.application-groups": ["group.com.j0shua.PocketPi"]}
                team = "OTHER" if separate and payload.endswith(b".Share") else "TEAM"
                return {**self.profile, "Entitlements": entitlements, "TeamIdentifier":[team]}

            with patch("check_signing.decode_profile", side_effect=profile), patch("check_signing.sys.platform", "win32"), contextlib.redirect_stdout(io.StringIO()):
                write_fixture(self.bundle + ".Share")
                self.assertEqual(inspect(ipa), 2)
                separate = True
                with self.assertRaisesRegex(ValueError, "different Team IDs"):
                    inspect(ipa)
                separate = False
                write_fixture(self.bundle + ".Wrong")
                with self.assertRaisesRegex(ValueError, "extension bundle ID"):
                    inspect(ipa)

    def test_profile_types_and_expiration(self):
        self.profile["Entitlements"]["get-task-allow"] = True
        self.assertIn("Development", check_identity(self.bundle, self.profile, None))
        del self.profile["ProvisionedDevices"]
        with self.assertRaisesRegex(ValueError, "direct installation"):
            check_identity(self.bundle, self.profile, None)
        self.profile["ProvisionsAllDevices"] = True
        self.assertIn("enterprise", check_identity(self.bundle, self.profile, None))
        self.profile["ExpirationDate"] = datetime(2020, 1, 1)
        with self.assertRaisesRegex(ValueError, "expired"):
            check_identity(self.bundle, self.profile, None)


if __name__ == "__main__":
    unittest.main()
