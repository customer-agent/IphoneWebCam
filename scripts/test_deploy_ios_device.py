import json
import tempfile
import unittest
from pathlib import Path

from deploy_ios_device import receiver_configuration


class ReceiverConfigurationTests(unittest.TestCase):
    def load(self, value):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'connection.json'
            path.write_text(json.dumps(value))
            return receiver_configuration(path)

    def test_only_connection_fields_are_transferred_and_whitespace_is_trimmed(self):
        result = self.load({'server_url': ' http://192.168.1.10:8080 ',
                            'token': '  ' + 'a' * 32 + '\n', 'storage': '/private/host/path'})
        self.assertEqual(result, {'server_url': 'http://192.168.1.10:8080', 'token': 'a' * 32})

    def test_invalid_credentials_fail_without_echoing_secret(self):
        secret = 'private-short-token'
        with self.assertRaises(ValueError) as raised:
            self.load({'server_url': 'http://192.168.1.10:8080', 'token': secret})
        self.assertNotIn(secret, str(raised.exception))

    def test_missing_or_non_string_fields_are_rejected(self):
        for value in [[], {}, {'server_url': 12, 'token': 'a' * 32},
                      {'server_url': 'http://192.168.1.10', 'token': ['a'] * 32}]:
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.load(value)


if __name__ == '__main__':
    unittest.main()
