"""Offline release guard tests. No ASC credentials, networking or MacBook heavy job."""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from types import SimpleNamespace

spec = importlib.util.spec_from_file_location('external', Path(__file__).with_name('testflight-external.py'))
e = importlib.util.module_from_spec(spec)
spec.loader.exec_module(e)


class ReleaseGuards(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        (root / 'scripts').mkdir()
        (root / 'scripts/testflight-external.en-US.json').write_text((e.ROOT / 'scripts/testflight-external.en-US.json').read_text())
        (root / 'CHANGELOG.md').write_text('## [123] - 2026-11-14\n\n### Added\n- A real change.\n\n## [122]\n- Older.\n')
        self.build = {'id': 'build', 'attributes': {'processingState': 'VALID', 'usesNonExemptEncryption': False, 'expired': False}}
        self.group = {'id': 'group', 'attributes': {'name': 'Public beta', 'isInternalGroup': False, 'publicLinkEnabled': True, 'publicLinkLimitEnabled': True, 'publicLinkLimit': 1000, 'publicLink': 'https://testflight.apple.com/join/sample'}}
        self.submissions = []
        self.calls = []
        self.addCleanup(patch.stopall)
        patch.object(e, 'ROOT', root).start()
        patch.object(e, 'privacy_status', return_value=200).start()
        patch.object(e, 'audit_artifact', return_value={'sha256': 'safe-test-hash'}).start()
        patch.object(e, 'audit_private_paths').start()
        patch.dict(os.environ, {v: 'MASKED_TEST_VALUE' for v in e.CONTACT.values()}).start()
        patch.object(e.asc, 'call', side_effect=self.fake).start()

    def fake(self, method, path, data=None):
        self.calls.append((method, path, data))
        if method != 'GET':
            if path == '/v1/betaAppReviewSubmissions':
                self.submissions = [{'attributes': {'betaReviewState': 'WAITING_FOR_REVIEW'}}]
            return 201, {'data': {}}
        if path == f'/v1/apps/{e.APP}':
            value = {'attributes': {'bundleId': 'com.collincraig.omarchywall'}}
        elif path.endswith('/betaAppReviewDetail'):
            value = {'id': 'review', 'attributes': {}}
        elif path.startswith('/v1/builds?'):
            value = [self.build]
        elif path.endswith('/preReleaseVersion'):
            value = {'attributes': {'platform': 'IOS'}}
        elif '/betaAppReviewSubmissions?' in path:
            value = self.submissions
        elif path.endswith('/betaGroups?limit=200'):
            value = [self.group]
        elif path == '/v1/betaGroups/group':
            value = self.group
        elif path.endswith('/builds?limit=200'):
            value = [self.build]
        else:
            value = []
        return 200, {'data': value}

    def run_main(self, *args):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            e.main(['--platform', 'ios', '--build', '123', '--artifact', 'test.app', *args])
        self.assertNotIn('MASKED_TEST_VALUE', out.getvalue())
        return out.getvalue()

    def test_default_dry_run_get_only(self):
        self.assertIn('CHANGELOG entry: yes', self.run_main())
        self.assertTrue(all(c[0] == 'GET' for c in self.calls))

    def test_house_manifest_refuses_before_any_asc_call(self):
        (e.ROOT / 'scripts/testflight-builds.json').write_text('{"schema":1,"builds":{"123":{"track":"house","internal_only":true}}}')
        with self.assertRaises(e.Stop):
            self.run_main('--execute', '--authorization', 'SUBMIT iOS')
        self.assertEqual([], self.calls)

    def test_artifact_uses_configured_team_without_extra_contact_process(self):
        team = "TESTTEAM01"
        with patch.dict(e.asc.CONFIG, {'APPLE_DEVELOPMENT_TEAM': team}), patch.object(e, 'audit_artifact', return_value={'sha256': 'safe-test-hash'}) as audit:
            self.run_main()
        audit.assert_called_once_with('test.app', 'ios', '123', team_id=team)

    def test_authorization_required_before_reads(self):
        with self.assertRaises(e.Stop):
            self.run_main('--execute', '--authorization', 'SUBMIT tvOS')
        self.assertEqual([], self.calls)

    def assert_blocked(self):
        with self.assertRaises(e.Stop):
            self.run_main('--execute', '--authorization', 'SUBMIT iOS')
        self.assertTrue(all(c[0] == 'GET' for c in self.calls))

    def test_privacy_404_blocks_all_writes(self):
        with patch.object(e, 'privacy_status', return_value=404):
            self.assert_blocked()

    def test_missing_contact_blocks_all_writes(self):
        with patch.dict(os.environ, {'FD_REVIEW_PHONE': ''}):
            self.assert_blocked()

    def test_processing_build_blocks_all_writes(self):
        self.build['attributes']['processingState'] = 'PROCESSING'
        self.assert_blocked()

    def test_unknown_encryption_blocks_all_writes(self):
        self.build['attributes']['usesNonExemptEncryption'] = None
        self.assert_blocked()

    def test_missing_changelog_blocks_all_writes(self):
        (e.ROOT / 'CHANGELOG.md').write_text('## [Unreleased]\n- Something.\n')
        self.assert_blocked()

    def test_submission_not_duplicated_on_rerun(self):
        self.run_main('--execute', '--authorization', 'SUBMIT iOS')
        self.run_main('--execute', '--authorization', 'SUBMIT iOS')
        self.assertEqual(1, sum(m == 'POST' and p == '/v1/betaAppReviewSubmissions' for m, p, d in self.calls))
        self.assertFalse(any(m == 'POST' and p == '/v1/betaGroups' for m, p, d in self.calls))

    def test_expired_build_blocks_all_writes(self):
        self.build['attributes']['expired'] = True
        self.assert_blocked()

    def test_internal_only_build_blocks_all_writes(self):
        self.build['attributes']['buildAudienceType'] = 'INTERNAL_ONLY'
        self.assert_blocked()

    def test_rejected_submission_blocks_all_writes(self):
        self.submissions = [{'attributes': {'betaReviewState': 'REJECTED'}}]
        self.assert_blocked()

    def test_wrong_platform_blocks_all_writes(self):
        with self.assertRaises(e.Stop):
            with contextlib.redirect_stdout(io.StringIO()):
                e.main(['--platform', 'tvos', '--build', '123', '--execute', '--authorization', 'SUBMIT tvOS'])
        self.assertTrue(all(c[0] == 'GET' for c in self.calls))

    def test_artifact_failure_blocks_all_writes(self):
        with patch.object(e, 'audit_artifact', side_effect=e.ArtifactError('private marker')):
            self.assert_blocked()

    def test_old_private_build_always_refused(self):
        with self.assertRaises(e.Stop):
            e.main(['--platform', 'ios', '--build', '202611141723', '--execute', '--authorization', 'SUBMIT iOS'])
        self.assertEqual([], self.calls)

    def test_private_path_guard_blocks_all_writes(self):
        with patch.object(e, 'audit_private_paths', side_effect=e.Stop('path guard failed')):
            self.assert_blocked()

    def test_dry_client_refuses_mutation(self):
        with self.assertRaises(e.Stop):
            e.API().call('POST', '/v1/betaGroups', {})
        self.assertEqual([], self.calls)

    def test_pagination_refuses_foreign_host(self):
        with self.assertRaises(e.Stop):
            e.API().call('GET', 'https://example.com/steal')
        self.assertEqual([], self.calls)


class WebsiteArtifactGuard(unittest.TestCase):
    def test_load_gate_prevents_scan(self):
        with patch.object(e.os, 'getloadavg', return_value=(20, 0, 0)), patch.object(e.subprocess, 'run') as run:
            with self.assertRaises(e.Stop):
                e.audit_private_paths('test.ipa')
            run.assert_not_called()

    def test_denial_and_config_errors_refuse_submission(self):
        for code in (1, 2):
            with self.subTest(code=code), patch.object(e.os, 'getloadavg', return_value=(1, 0, 0)), patch.object(e.subprocess, 'run', return_value=SimpleNamespace(returncode=code)):
                with self.assertRaises(e.Stop):
                    e.audit_private_paths('test.ipa')

    def test_success_uses_reports_and_excludes_contact_environment(self):
        with patch.dict(os.environ, {'FD_REVIEW_PHONE': 'MASKED_TEST_VALUE'}), patch.object(e.os, 'getloadavg', return_value=(1, 0, 0)), patch.object(e.subprocess, 'run', return_value=SimpleNamespace(returncode=0)) as run, contextlib.redirect_stdout(io.StringIO()) as out:
            e.audit_private_paths('test.ipa')
        self.assertEqual(['nice', '-n', '19', 'node'], run.call_args.args[0][:4])
        self.assertIn('--report', run.call_args.args[0])
        self.assertIn('--json', run.call_args.args[0])
        self.assertNotIn('FD_REVIEW_PHONE', run.call_args.kwargs['env'])
        self.assertNotIn('MASKED_TEST_VALUE', out.getvalue())

    def test_missing_runtime_refuses_submission(self):
        with patch.object(e.os, 'getloadavg', return_value=(1, 0, 0)), patch.object(e.subprocess, 'run', side_effect=FileNotFoundError):
            with self.assertRaises(e.Stop):
                e.audit_private_paths('test.ipa')


if __name__ == '__main__':
    unittest.main()
