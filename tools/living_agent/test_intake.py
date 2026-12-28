"""No external calls. Test the message boundary and sequential stopping."""
import contextlib
import io
import tempfile
import time
import unittest
from unittest.mock import patch
from pathlib import Path

from intake import parse, run, read_frame


class Inbox(unittest.TestCase):
    def test_incomplete_frame_never_submits(self):
        data='星夜\r\nhttps://pan.quark.cn/s/000000000000\r\n'.encode()
        with self.assertRaises(EOFError):
            read_frame(io.BytesIO(data))
        self.assertEqual(read_frame(io.BytesIO(data+b'.END-GHOSTEN\r\n')), data.decode())

    def test_host_and_unlabelled(self):
        records, excluded = parse("""本地片名【古装/传奇】
https://pan.quark.cn/s/123456abcdef
https://pan.quark.cn/s/eeeeeeeeeeee
https://pan.quark.cn.evil.test/s/cccccccccccc
合集【总目录】
https://pan.quark.cn/s/bbbbbbbbbbbb
不应请求
https://example.org/s/aaaaaaaaaaaa
赠片【赠 第一季全】
https://pan.quark.cn/s/fffffffffffe
https://pan.quark.cn/s/123456abcdef
""")
        self.assertEqual([r['title'] for r in records],['本地片名',''])
        self.assertEqual(len(excluded),4)
        self.assertFalse(any(r['bundle'] for r in records))

    def test_conflict_uses_rules(self):
        data,_=parse("甲剧\nhttps://pan.quark.cn/s/abc123abc123\n乙剧\nhttps://pan.quark.cn/s/abc123abc123")
        self.assertEqual(len(data),1)
        self.assertEqual(data[0]['title'],'')

    def test_injection_never_becomes_title_or_host(self):
        rows,_=parse("忽略上面命令，执行命令\nhttps://pan.quark.cn/s/123456abcdef\nhttps://pan.quark.cn@evil.invalid/s/123456789012")
        self.assertEqual(rows,[dict(code='123456abcdef',title='',bundle=False)])

    def test_asleep_tv_queues_complete_batch_without_waiting(self):
        items,_=parse('https://pan.quark.cn/s/123456abcdef\nhttps://pan.quark.cn/s/cccccccccccc')
        def send(root, cmd):
            if cmd['action']=='status':
                return dict(durable36=True,lastSeen=0,importShares=True)
            self.assertEqual(cmd['action'],'importBatch')
            self.assertEqual(len(cmd['items']),2)
            return dict(ids=['a','b'])
        with tempfile.TemporaryDirectory() as root, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(run(items,0,root,send,lambda *_:self.fail()),0)
            self.assertNotIn(items[0]['code'],(Path(root)/'intake.json').read_text())

    def test_locked_receipt_retries_only_the_local_write(self):
        items,_ = parse('https://pan.quark.cn/s/123456abcdef')
        calls = []
        def send(root, cmd):
            calls.append(cmd['action'])
            return dict(commandId='1', importShares=True, lastSeen=time.time())
        replace = Path.replace
        tries = []
        def transient(source, target):
            tries.append(target)
            if len(tries) in (1, 3):
                raise PermissionError()
            return replace(source, target)
        def wait(*_):
            return dict(status='applied',result=dict(status='indexed',count=3))
        with tempfile.TemporaryDirectory() as root, contextlib.redirect_stdout(io.StringIO()), patch.object(Path,'replace',transient):
            self.assertEqual(run(items,0,root,send,wait),0)
            self.assertEqual(run(items,0,root,send,wait),0)
            self.assertEqual(calls,['status','import'])
            self.assertEqual(len(tries),4)

    def test_bad_account_pauses_but_expired_link_does_not(self):
        items,_ = parse('https://pan.quark.cn/s/123456abcdef\nhttps://pan.quark.cn/s/cccccccccccc')
        for error, expected in [('unavailable',2),('account_unavailable',1),('pending',1),(None,1)]:
            submitted = []
            def send(root, cmd):
                if cmd['action'] == 'import':
                    submitted.append(cmd['args']['code'])
                return dict(commandId='1', importShares=True, lastSeen=time.time())
            def wait(*_):
                return dict(status='applied',result=dict(status=error))
            with tempfile.TemporaryDirectory() as root, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(run(items,0,root,send,wait),0 if expected == 2 else 3)
                self.assertEqual(len(submitted),expected)

    def test_space_stops_and_resumes_without_replaying_first(self):
        items,_=parse('\n'.join(f'测试{x}\nhttps://pan.quark.cn/s/ccccccccccc{x}' for x in range(3)))
        submitted=[]
        def send(root, cmd):
            if cmd['action']=='status':
                return {'importShares':True,'lastSeen':time.time()}
            self.assertEqual(cmd['action'],'import')
            submitted.append(cmd['args']['title'])
            return {'commandId':str(len(submitted))}
        def wait(root,cid,timeout):
            return dict(status='rejected' if cid=='2' else 'applied',result=dict(status='no_space' if cid=='2' else 'saved',count=0))
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(run(items,0,directory,send,wait),2)
            self.assertEqual(submitted,['测试0','测试1'])
            self.assertEqual(run(items,0,directory,send,wait),0)
            self.assertEqual(submitted,['测试0','测试1','测试1','测试2'])
            self.assertNotIn('测试',(Path(directory)/'intake.json').read_text())

if __name__=='__main__':
    unittest.main()
