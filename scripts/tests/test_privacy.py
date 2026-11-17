"""Regression checks for the iOS permission and privacy allow-list."""
import plistlib
import runpy
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERIFY = runpy.run_path(str(ROOT / 'scripts/verify-privacy.py'))['verify_bundle']


class IosPrivacyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.bundle = Path(self.temp.name)
        source = ROOT / 'CalendarAlarm'
        self.info = plistlib.loads((source / 'Info.plist').read_bytes())
        self.privacy = plistlib.loads((source / 'PrivacyInfo.xcprivacy').read_bytes())

    def verify(self):
        (self.bundle / 'Info.plist').write_bytes(plistlib.dumps(self.info))
        (self.bundle / 'PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps(self.privacy))
        VERIFY(self.bundle)

    def test_calendar_reader_and_local_preferences_are_allowed(self):
        self.verify()

    def test_unrelated_permission_is_rejected(self):
        self.info['NSMicrophoneUsageDescription'] = 'Unexpected permission'
        with self.assertRaises(SystemExit):
            self.verify()

    def test_missing_calendar_explanation_is_rejected(self):
        self.info.pop('NSCalendarsFullAccessUsageDescription')
        with self.assertRaises(SystemExit):
            self.verify()

    def test_missing_alarm_explanation_is_rejected(self):
        self.info.pop('NSAlarmKitUsageDescription')
        with self.assertRaises(SystemExit):
            self.verify()

    def test_empty_alarm_explanation_is_rejected(self):
        self.info['NSAlarmKitUsageDescription'] = ' '
        with self.assertRaises(SystemExit):
            self.verify()

    def test_background_mode_is_rejected(self):
        self.info['UIBackgroundModes'] = ['audio']
        with self.assertRaises(SystemExit):
            self.verify()

    def test_additional_background_mode_is_rejected(self):
        self.info['UIBackgroundModes'].append('processing')
        with self.assertRaises(SystemExit):
            self.verify()

    def test_unrelated_background_task_is_rejected(self):
        self.info['BGTaskSchedulerPermittedIdentifiers'].append('unexpected.task')
        with self.assertRaises(SystemExit):
            self.verify()

    def test_missing_refresh_configuration_is_rejected(self):
        self.info.pop('UIBackgroundModes')
        with self.assertRaises(SystemExit):
            self.verify()

    def test_tracking_is_rejected(self):
        self.privacy['NSPrivacyTracking'] = True
        with self.assertRaises(SystemExit):
            self.verify()

    def test_wrong_storage_reason_is_rejected(self):
        self.privacy['NSPrivacyAccessedAPITypes'] = []
        with self.assertRaises(SystemExit):
            self.verify()


if __name__ == '__main__':
    unittest.main()
