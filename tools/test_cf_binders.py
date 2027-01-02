import unittest

from list_cf_binders import parse_names


class CensusTest(unittest.TestCase):
    def test_full_census(self):
        self.assertEqual(parse_names('Found 2 services:\nactivity\nfoo.IFoo/default\n'),
                         ['activity', 'foo.IFoo/default'])

    def test_reject_bad_counts_noise_and_duplicates(self):
        for raw in ['', 'Found 0 services:', 'Found 2 services:\nactivity',
                    'Found 2 services:\nactivity\nactivity', 'Found 1 services:\nphone',
                    'unrelated log\nFound 1 services:\nactivity']:
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                parse_names(raw)


if __name__ == '__main__':
    unittest.main()
