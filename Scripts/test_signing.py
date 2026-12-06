from datetime import datetime, timedelta, timezone
import unittest

from check_signing import check_identity, profile_allows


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
