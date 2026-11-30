import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(__file__))
import support  # noqa: E402

USERS = {'U1': 'Maria', 'U2': 'Ivan', 'ME': 'Nikolay'}


def fake_slack(calls):
    def call(tok, method, **params):
        calls.append((method, params))
        if method == 'auth.test':
            return dict(ok=True, user_id='ME', url='https://payhawk.slack.com/')
        if method == 'users.conversations':
            return dict(ok=True, channels=[dict(id='C9', name='support-portal')])
        if method == 'users.info':
            return dict(ok=True, user=dict(name=params['user'], profile=dict(display_name=USERS[params['user']])))
        if method == 'conversations.history':
            return dict(ok=True, messages=[
                dict(ts='200.000100', user='U1', text='Export fails for <@U2> &amp; me, see <https://x.io/a|logs>',
                     reply_count=1, latest_reply='201.0'),
                dict(ts='150.0', user='U2', subtype='channel_join', text='joined'),
                dict(ts='100.0', user='ME', text='hi', files=[dict(name='shot.png')]),
            ])
        if method == 'conversations.replies':
            return dict(ok=True, messages=[dict(ts='200.000100', user='U1', text='parent'), dict(ts='201.0', user='ME', text='looking')])
        raise AssertionError(method)
    return call


class SupportCollectorTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        patches = [mock.patch.object(support, 'CACHE', os.path.join(self.dir, 'cache.json')),
                   mock.patch.object(support, 'token', lambda: 'xoxp-test')]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)

    def collect(self, calls):
        with mock.patch.object(support, 'call', fake_slack(calls)):
            return support.collect('#support-portal')

    def test_reads_messages_threads_and_names(self):
        state = self.collect([])
        self.assertEqual(state['channel'], dict(id='C9', name='support-portal'))
        first, mine = state['messages']
        self.assertEqual(first['name'], 'Maria')
        self.assertEqual(first['text'], 'Export fails for @Ivan & me, see logs (https://x.io/a)')
        self.assertEqual(first['url'], 'https://payhawk.slack.com/archives/C9/p200000100')
        self.assertEqual([(r['name'], r['mine']) for r in first['replies']], [('Nikolay', True)])
        self.assertIn('thread_ts=200.000100', first['replies'][0]['url'])
        self.assertTrue(mine['mine'])
        self.assertEqual(mine['files'], ['shot.png'])

    def test_unchanged_thread_and_channel_come_from_the_cache(self):
        self.collect([])
        calls = []
        self.collect(calls)
        methods = [m for m, _ in calls]
        self.assertNotIn('conversations.replies', methods)
        self.assertNotIn('users.conversations', methods)
        self.assertNotIn('users.info', methods)

    def test_channel_id_from_a_link_or_id(self):
        self.assertEqual(support.channel_id('https://payhawk.slack.com/archives/C0123ABC/p1'), 'C0123ABC')
        self.assertEqual(support.channel_id('C0123ABC'), 'C0123ABC')
        self.assertIsNone(support.channel_id('support-portal'))


if __name__ == '__main__':
    unittest.main()
