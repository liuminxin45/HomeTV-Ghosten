import json
import os
from pathlib import Path
import socket
import tempfile
import unittest
from unittest.mock import patch

import youtube_gateway as yt


class GatewayTests(unittest.TestCase):
    def setUp(self):
        self.state = {"mode": "rule", "mixed-port": 7890, "allow-lan": False}
        self.rules = [{"type":"DomainSuffix", "payload":"youtube.com", "proxy":"chosen"}]
        self.groups = {"chosen":{"type":"Selector","now":"a"}, "a":{"type":"Trojan"}}

    def route(self):
        return yt.route('www.youtube.com', self.state, self.rules, self.groups, set())

    def test_tv_burst_is_bounded_and_slots_are_released(self):
        import contextlib
        controller = yt.Clash()
        self.assertEqual(yt.TV_TUNNELS, 16)
        with patch.object(controller, "check", return_value=("a",)), \
             patch.object(controller, "confirm"), \
             patch.object(yt.http.client, "HTTPConnection") as client:
            with contextlib.ExitStack() as stack:
                for i in range(yt.TV_TUNNELS):
                    stack.enter_context(controller.connect("www.youtube.com"))
                with self.assertRaises(yt.Unavailable) as full, controller.connect("www.youtube.com"):
                    self.fail("unbounded")
                self.assertEqual(full.exception.stage, 1)
                self.assertEqual(client.call_count, yt.TV_TUNNELS)
            with controller.connect("www.youtube.com"):
                self.assertEqual(client.call_count, yt.TV_TUNNELS + 1)

    def test_setup_errors_have_distinct_anonymous_stages(self):
        c = yt.Clash()
        for stage in (2, 3, 4, 5):
            bad = RuntimeError("private-test-value")
            with patch.object(c, 'check', side_effect=[bad if stage == 2 else ('a',), ('b',)]), \
                 patch.object(c, 'confirm', side_effect=bad if stage == 4 else None), \
                 patch.object(yt.http.client, 'HTTPConnection') as client:
                if stage == 3:
                    client.return_value.connect.side_effect = bad
                with self.assertRaises(yt.Unavailable) as failure, c.connect("www.youtube.com"):
                    self.fail("accepted")
                self.assertEqual(failure.exception.stage, stage)
                self.assertNotIn('private',str(failure.exception))

    def test_success_measures_only_acceptance(self):
        from unittest.mock import MagicMock
        from email.message import Message
        from types import SimpleNamespace
        handler = MagicMock(command="GET", path="/v1/video/youtube", headers=Message())
        for k, v in [('X-Video-Host','youtube.googleapis.com'), ('X-Grant-Ref','fixture'),
                     ('Connection','upgrade'), ('Upgrade','ghosten-youtube/1')]:
            handler.headers[k] = v
        engine = SimpleNamespace(settings={'metadata':True}, grant='fixture')
        with patch.object(yt.clash,'connect') as conn, patch.object(yt,'bridge') as relay, \
             patch('trial_pc.log.http') as log:
            conn.return_value.__enter__.return_value = (object(), ('a',))
            yt.upgrade(handler,engine)
            self.assertEqual(log.call_args.args[:3], ('video','tunnel',101))
            self.assertEqual(log.call_args.kwargs,dict(scene=1))
            relay.assert_called_once()
            self.assertTrue(handler.close_connection)
            self.assertEqual([yt.scene(h) for h in ('i.ytimg.com','x.googlevideo.com','www.youtube.com')],[3,2,4])

    def test_no_other_destination(self):
        for name in ('youtube.com','www.youtube.com','youtube.googleapis.com','i.ytimg.com',
                     'rr---sn-a.googlevideo.com','oauth2.googleapis.com'):
            self.assertTrue(yt.allowed(name))
        for name in ('localhost','10.0.0.1','[::1]','1.2.3.4:443','internal.com','youtube.com.local',
                     'evilgooglevideo.com','youtube.com@localhost','www.youtube.com:8080',
                     'www.youtube.com.\n','-.googlevideo.com','www.youtube.com\r\nX: y','a..ytimg.com'):
            self.assertFalse(yt.allowed(name))

    def test_rules_must_prove_a_real_proxy_before_connect(self):
        self.assertEqual(self.route(),('a','chosen'))
        for change in ({'mode':'direct'}, {'mode':'global'}, {'mixed-port':7891}, {'allow-lan':True}):
            with patch.dict(self.state,change):
                with self.assertRaises(yt.Unavailable):
                    self.route()
        for chosen in ('DIRECT','PASS','REJECT','chosen'):
            with patch.dict(self.groups['chosen'],now=chosen):
                with self.assertRaises(yt.Unavailable):
                    self.route()
        for kind in ('Direct','Fallback','URLTest','LoadBalance'):
            with patch.dict(self.groups['chosen'],type=kind):
                with self.assertRaises(yt.Unavailable):
                    self.route()
        for kind in ('Match','IPCIDR','GeoIP','ProcessName','Script'):
            self.rules.insert(0,{'type':kind,'payload':'10.0.0.0/8','proxy':'DIRECT'})
            with self.assertRaises(yt.Unavailable):
                self.route()
            self.rules.pop(0)

    def test_reject_before_any_network_io(self):
        controller=yt.Clash()
        with patch.object(controller,'check',side_effect=yt.Unavailable), patch.object(yt.http.client,'HTTPConnection') as call:
            with self.assertRaises(yt.Unavailable),controller.connect('www.youtube.com'):
                self.fail('connected')
            call.assert_not_called()

    def test_does_not_trust_connect_response_or_other_sessions(self):
        controller=yt.Clash()
        row={'metadata':{'sourceIP':'127.0.0.1','sourcePort':61133,'destinationPort':443,'host':'www.youtube.com'},'chains':['DIRECT']}
        with patch.object(controller,'_query',return_value={'connections':[row]}):
            with self.assertRaises(yt.Unavailable):
                controller.confirm('www.youtube.com',61133,('a','chosen'))
            row['chains']=['a','chosen']
            controller.confirm('www.youtube.com',61133,('a','chosen'))
            with patch.object(yt.time,'monotonic',side_effect=[0,6]), self.assertRaises(yt.Unavailable):
                controller.confirm('www.youtube.com',61132,('a','chosen'))

    def test_active_revocation_or_route_change_prevents_forwarding(self):
        for valid in (False, True):
            left, peer=socket.socketpair()
            right, endpoint=socket.socketpair()
            with left, peer, right, endpoint, patch.object(yt.clash,'check',return_value=('DIRECT',)):
                peer.sendall(b'pending')
                with self.assertRaises(yt.Unavailable):
                    yt.bridge(left,right,'www.youtube.com',('a','chosen'),lambda:valid)
                endpoint.setblocking(False)
                with self.assertRaises(BlockingIOError):
                    endpoint.recv(64)

    def test_reject_web_credentials_and_missing_config(self):
        for row in ({},None,{'type':'service_account'}, {'web':{}},{'installed':{'client_id':None}},
                    {'installed':{'client_id':'unknown','client_secret':'test'}}):
            with self.assertRaises(yt.Unavailable):
                yt.validate_client(row)
        with tempfile.TemporaryDirectory() as temp:
            self.assertEqual(yt.client_setup(temp),{'configured':False})

    @unittest.skipUnless(os.name=='nt','Windows DPAPI')
    def test_import_protects_only_the_installed_client_and_invalid_replacement_preserves_it(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp)/'test.json'
            root = Path(temp)/'private'
            row = {'client_id':'fixture-client.apps.googleusercontent.com','client_secret':'test-fixture-value'}
            source.write_text(json.dumps({'installed':row,'irrelevant':'discard me'}))
            yt.import_client(source,root)
            self.assertNotIn(b'test-fixture-value',(root/'youtube-client.dpapi').read_bytes())
            source.write_text('{"web":{}}')
            with self.assertRaises(yt.Unavailable):
                yt.import_client(source,root)
            self.assertEqual(yt.client_setup(root)['clientId'],row['client_id'])
            self.assertNotIn('irrelevant',yt.client_setup(root))
