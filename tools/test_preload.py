#!/usr/bin/env python3
import unittest
from droidless_preload import count_matches, verify_counts

class PreloadTest(unittest.TestCase):
    def test_literal_prefix(self):
        self.assertEqual(count_matches('# comment\nandroid.print.\n',
                                       'android.print.A\nandroid.printservice.B\n'), 1)

    def test_unmatched_policy(self):
        with self.assertRaises(ValueError):
            count_matches('android.print.', 'android.printservice.B')

    def test_two_pid_samples_and_reject_ambiguity(self):
        line = '12-31 17:29:20.333   {}   {} I droidless_zygote_preload_skipped: Droidless preload: skipped={}\n'
        a, b = line.format(123, 123, 212), line.format(126, 126, 212)
        verify_counts(a+b, [123, 126], 212)
        for bad in (a, a+a, a+b.replace('212','211'), a+b.replace('126','127'), ''):
            with self.assertRaises(ValueError):
                verify_counts(bad, [123, 126], 212)

if __name__ == '__main__':
    unittest.main()
