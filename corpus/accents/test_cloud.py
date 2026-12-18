import argparse
import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import cloud


class CloudTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / 'corpus/accents/data'
        self.out = self.root / 'cloud/results.json'
        self.calls = []
        self.log = io.StringIO()

    def fixture(self, path, source=None, dataset=None):
        path.mkdir(parents=True, exist_ok=True)
        (path / 'manifest.json').write_text(json.dumps(dict(dataset=path.name,
            speakers={'s': {'dataset': dataset or path.name}}, clips=[dict(id='a', speaker='s',
                file='a.wav', text='test', source=source or f'dataset:{path.name}')])))
        (path / 'a.wav').write_bytes(cloud.wav_bytes(bytes(32000)))
        return path

    def measure(self, folders, responses=(), budget=10):
        def transport(host, *_):
            self.calls.append(host)
            response = next(replies)
            if isinstance(response, Exception):
                raise response
            return (*response, 0.1)
        replies = iter(responses)
        with contextlib.redirect_stdout(self.log), contextlib.redirect_stderr(self.log):
            cloud.run(folders, ['openai:gpt-transcribe'], self.out, budget, True, root=self.root,
                      transport=transport, key_reader=lambda _: 'fake-secret', score=lambda pairs: [{} for _ in pairs], pause=lambda _: None)
        saved = self.out.read_text()
        self.assertNotIn('fake-secret', saved + self.log.getvalue())
        return json.loads(saved)['openai:gpt-transcribe']['sets']

    def test_guard(self):
        good = self.fixture(self.root / 'vctk')
        for path, kwargs in [(self.root / 'l2arctic', {}), (self.root / 'received', {}),
                             (self.root.parent / 'sdqa', {}), (self.root / 'globe', {'source': 'human'}),
                             (self.root / 'sdqa', {'dataset': 'vctk'})]:
            with self.subTest(path=path), self.assertRaisesRegex(ValueError, path.name):
                self.measure([good, self.fixture(path, **kwargs)])
        self.assertEqual(self.calls, [])

    def test_budget_retry_and_secret(self):
        folder = self.fixture(self.root / 'vctk')
        rows = self.measure([folder], [(200, {'text': 'fake-secret', 'usage': dict(type='duration', seconds=40)})], .0026)
        self.assertEqual((len(self.calls), len(rows['silence'])), (1, 9))
        self.assertEqual({row['failure'] for row in rows['silence'].values()}, {'budget'})
        for responses, reason in [([(503, {}), (503, {})], 'HTTP 503'), ([(400, {})], 'HTTP 400'),
                                  ([ValueError('fake-secret')], 'ValueError')]:
            self.out.unlink()
            self.calls.clear()
            rows = self.measure([folder], responses + [(400, {})] * 9)
            self.assertEqual(rows['vctk']['a']['failure'], reason)
            self.assertEqual(len(self.calls), len(responses) + 9)

    def test_dead_model_keeps_rankings_and_interactions_need_completion(self):
        folder = self.fixture(self.root / 'vctk')
        row = dict(werNormalizedUnbiased=0, refWordsNormalized=1, subNormalizedUnbiased=0,
                   delNormalizedUnbiased=0, insNormalizedUnbiased=0)
        (folder / 'results.json').write_text(json.dumps(dict(clips={m: {'a': row} for m in cloud.LOCAL})))
        self.out.parent.mkdir(parents=True)
        self.out.write_text(json.dumps({'openai:gpt-transcribe': {'sets': {'vctk': {'a': {'failure': 'HTTP 401'}}}}}))
        args = argparse.Namespace(folders=[folder], out=self.out, json=self.root / 'report.json', allow_missing=True)
        with mock.patch.object(cloud, 'DATA', self.root), contextlib.redirect_stdout(self.log):
            cloud.report(args)
        rankings = json.loads(args.json.read_text())['rankings']['vctk']
        self.assertEqual({r[0]: r[2] for r in rankings}, {m: 1 for m in cloud.LOCAL})
        with self.assertRaises(ValueError):
            cloud.transcript('gemini:gemini-transcribe-1', {'status': 'failed'})
        self.assertEqual(cloud.transcript('gemini:gemini-transcribe-1', {'status': 'completed'}), '')


if __name__ == '__main__':
    unittest.main()
