"""Synthetic-only public artifact privacy checks; no signing, credentials or network."""
import json
import os
import plistlib
from pathlib import Path
import tempfile
import struct
from unittest.mock import patch
import unittest
import zipfile

from testflight_artifact import ArtifactError, audit_artifact, allowed_identities, scan_bytes, PUBLIC_DEVELOPER, PUBLIC_HACS_URL, prepared_signature, BUNDLE, PATTERNS, load_private_terms, private_terms_path


class PublicArtifactTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.terms = Path(self.tmp.name) / 'synthetic-terms.json'
        self.terms.write_text(json.dumps({'version': 1, 'rules': [{'id': 'names', 'pattern': r'quuxfixture|zorbaxfixture', 'flags': 'gi'}]}))
        environment = patch.dict(os.environ, {'FLIGHTDAY_PRIVATE_TERMS': str(self.terms)})
        environment.start()
        self.addCleanup(environment.stop)
        self.app = Path(self.tmp.name) / 'FlightDay.app'
        self.app.mkdir()
        self.info = {'CFBundleIdentifier': 'com.collincraig.omarchywall', 'CFBundleVersion': '123', 'CFBundleSupportedPlatforms': ['iPhoneOS']}
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info))

    def audit(self):
        return audit_artifact(self.app, 'ios', '123')

    def test_runtime_terms_loaded_and_detected(self):
        self.assertEqual(1, len(load_private_terms()))
        for text in ('QUUXFIXTURE', 'zorbaxfixture'):
            with self.assertRaises(ArtifactError):
                scan_bytes(text.encode())

    def test_gate_missing_terms_fails_closed(self):
        self.terms.unlink()
        with self.assertRaisesRegex(ArtifactError, 'Private terms configuration'):
            self.audit()

    def test_gate_unreadable_terms_fails_closed(self):
        with patch('testflight_artifact.Path.read_text', side_effect=PermissionError()):
            with self.assertRaisesRegex(ArtifactError, 'Private terms configuration'):
                self.audit()

    def test_gate_empty_or_invalid_terms_fails_closed(self):
        for content in ('', '{}', '{"version":1,"rules":[]}', '{"version":2,"rules":[]}',
                        '{"version":1,"rules":[{"pattern":"["}]}'):
            self.terms.write_text(content)
            with self.assertRaisesRegex(ArtifactError, 'Private terms configuration'):
                self.audit()

    def test_public_tests_use_only_explicit_fixture(self):
        self.assertEqual(self.terms, private_terms_path())
        self.audit()

    def test_clean_app_records_exact_identity(self):
        result = self.audit()
        self.assertIn({'file': 'Info.plist', 'section': 'plist keys/values', 'string': self.info['CFBundleIdentifier']}, result['allowed_matches'])

    def test_binary_plist_inspected(self):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info, fmt=plistlib.FMT_BINARY))
        self.audit()

    def test_public_default_urls_must_be_empty_in_every_bundle(self):
        for value in ('https://example.com', 'http://localhost:8123', ' ', False):
            with self.subTest(value=value):
                nested = self.app / 'PlugIns/Widget.appex'
                nested.mkdir(parents=True, exist_ok=True)
                (nested / 'Info.plist').write_bytes(plistlib.dumps({'FlightDayDefaultFutureURL': value}))
                with self.assertRaises(ArtifactError):
                    self.audit()
        (nested / 'Info.plist').write_bytes(plistlib.dumps({'FlightDayDefaultHAURL': '', 'FlightDayDefaultHubURL': ''}))
        self.audit()

    def test_whole_token_identities_only(self):
        allowed = allowed_identities('TESTTEAM01')
        scan_bytes(('TESTTEAM01.group.' + BUNDLE + '\0').encode(), allowed=allowed)
        scan_bytes(b'com.collincraig.omarchywall.control.lights\0', allowed=allowed)
        for value in [('other.' + BUNDLE).encode(), (BUNDLE + '.private').encode(), (BUNDLE + '.widgets.private').encode()]:
            with self.assertRaises(ArtifactError):
                scan_bytes(value, allowed=allowed)

    def test_household_markers_all_encodings(self):
        for marker in (*PATTERNS, 'quuxfixture', 'zorbaxfixture'):
            for encoding in ['utf-8', 'utf-16-le', 'utf-16-be']:
                with self.subTest(marker=marker, encoding=encoding), self.assertRaises(ArtifactError):
                    scan_bytes(marker.encode(encoding))

    def test_nested_resource_bundle_is_scanned(self):
        bundle = self.app / 'FlightDayCore_FlightDayCore.bundle'
        bundle.mkdir()
        (bundle / 'zorbaxfixture.private.json').write_text('{}')
        with self.assertRaises(ArtifactError):
            self.audit()

    def test_forbidden_file_content_is_scanned(self):
        (self.app / 'opaque').write_bytes(b'\0zorbaxfixture\0')
        with self.assertRaises(ArtifactError):
            self.audit()

    def test_wrong_build_is_rejected(self):
        with self.assertRaises(ArtifactError):
            audit_artifact(self.app, 'ios', '124')

    def test_wrong_platform_is_rejected(self):
        with self.assertRaises(ArtifactError):
            audit_artifact(self.app, 'tvos', '123')

    def test_escaping_symlink_is_rejected(self):
        (self.app / 'escaped').symlink_to('/tmp')
        with self.assertRaises(ArtifactError):
            self.audit()

    def test_ipa_is_decompressed_and_scanned(self):
        ipa = Path(self.tmp.name) / 'app.ipa'
        with zipfile.ZipFile(ipa, 'w', zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('Payload/FlightDay.app/Info.plist', plistlib.dumps(self.info))
            archive.writestr('Payload/FlightDay.app/FlightDayCore.bundle/config', 'zorbaxfixture')
        with self.assertRaises(ArtifactError):
            audit_artifact(ipa, 'ios', '123')

    def test_public_hacs_url_exact_only(self):
        scan_bytes(PUBLIC_HACS_URL.encode())
        for altered in [PUBLIC_HACS_URL + '&extra=1', 'prefix' + PUBLIC_HACS_URL, PUBLIC_HACS_URL.replace('flightday-ha', 'other')]:
            with self.assertRaises(ArtifactError):
                scan_bytes(altered.encode())

    def test_developer_name_blocked_in_resources(self):
        (self.app / 'text').write_text(PUBLIC_DEVELOPER)
        with self.assertRaises(ArtifactError):
            self.audit()

    def test_profile_exception_does_not_apply_to_other_files(self):
        (self.app / 'metadata').write_text('XC ' + BUNDLE.replace('.', ' '))
        with self.assertRaises(ArtifactError):
            self.audit()

    def executable(self, payload=b'safe\0', extra=b''):
        leaf = b'\x30\x0e\x0c\x0c' + PUBLIC_DEVELOPER.encode()
        signature = leaf + extra
        header = struct.pack('<IIIIIIII', 0xfeedfacf, 0x100000c, 0, 2, 1, 16, 0, 0)
        command = struct.pack('<IIII', 0x1d, 16, 48+len(payload), len(signature))
        (self.app / 'binary').write_bytes(header + command + payload + signature)
        return leaf

    def test_name_only_in_validated_certificate_subject(self):
        leaf = self.executable()
        with patch('testflight_artifact.validated_certificate', return_value=(leaf, {PUBLIC_DEVELOPER})):
            result = self.audit()
        self.assertIn({'file': 'binary', 'section': 'LC_CODE_SIGNATURE CMS certificate subject', 'string': PUBLIC_DEVELOPER}, result['allowed_matches'])

    def test_name_in_payload_still_blocked(self):
        leaf = self.executable(PUBLIC_DEVELOPER.encode()+b'\0')
        with patch('testflight_artifact.validated_certificate', return_value=(leaf, {PUBLIC_DEVELOPER})), self.assertRaises(ArtifactError):
            self.audit()

    def test_signature_must_validate(self):
        self.executable()
        with patch('testflight_artifact.validated_certificate', side_effect=ArtifactError('invalid signature')), self.assertRaises(ArtifactError):
            self.audit()

    def test_other_private_markers_block_in_signature(self):
        for marker in (*PATTERNS, 'quuxfixture', 'zorbaxfixture'):
            leaf = self.executable(extra=b'\0'+marker.encode()+b'\0')
            with patch('testflight_artifact.validated_certificate', return_value=(leaf, {PUBLIC_DEVELOPER})), self.assertRaises(ArtifactError):
                self.audit()

    def test_device_service_exact_only(self):
        allowed = allowed_identities('TESTTEAM01')
        scan_bytes(b'com.collincraig.omarchywall.device', allowed=allowed)
        for altered in [(BUNDLE + '.device.extra').encode(), ('other.' + BUNDLE + '.device').encode()]:
            with self.assertRaises(ArtifactError):
                scan_bytes(altered, allowed=allowed)

    def test_empty_private_local_entries_block(self):
        for name in ['config.private.json', 'config.local.json']:
            file = self.app / name
            file.write_text('{}')
            with self.assertRaises(ArtifactError):
                self.audit()
            file.unlink()

    def test_healthkit_purpose_metadata_checked_on_artifact(self):
        self.info['NSHealthShareUsageDescription'] = 'Reads sleep data.'
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info))
        with self.assertRaises(ArtifactError):
            self.audit()
        self.info['NSHealthUpdateUsageDescription'] = 'Does not write Health data.'
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info))
        self.audit()

    def test_missing_artifact_is_rejected(self):
        with self.assertRaises(ArtifactError):
            audit_artifact(self.app / 'missing', 'ios', '123')


if __name__ == '__main__':
    unittest.main()
