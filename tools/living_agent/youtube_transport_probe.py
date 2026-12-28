"""Run the Dart network path against disposable TV credentials on loopback."""
import argparse
import os
from pathlib import Path
import sys
import shutil
import socket
import subprocess
import tempfile
from types import SimpleNamespace
import agent
import pairing


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device-auth', action='store_true',
                        help='Request a real device code and poll once without displaying the code or signing in.')
    device_auth = parser.parse_args().device_auth
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)/'device'
        with socket.socket() as s:
            s.bind(('127.0.0.1',0))
            port = s.getsockname()[1]
        pair = pairing.pair(root,'127.0.0.1', port)
        if device_auth:
            from youtube_gateway import client_setup
            if not client_setup(pairing.DEFAULT_ROOT)['configured']:
                parser.error('The local television client is not configured.')
            # Keep the disposable service isolated. Copy only the DPAPI ciphertext.
            filename = 'youtube-client.dpapi'
            shutil.copyfile(pairing.DEFAULT_ROOT / filename, root / filename, follow_symlinks=False)
        settings = pairing.load(root)
        settings['metadata']=True
        service=agent.Listener(SimpleNamespace(root=root,settings=settings,grant=pair['grantRef']),
                               ('127.0.0.1',port),'127.0.0.1/32')
        try:
            tmp=root/'probe.json'
            tmp.write_bytes(pairing.encode(pair))
            env=dict(os.environ,GHOSTEN_TEST_YOUTUBE_PAIR=str(tmp),GHOSTEN_PROBE_PYTHON=sys.executable,
                     GHOSTEN_PROBE_SCRIPT=str(Path(__file__).resolve().with_name('youtube_probe.py')))
            env['GHOSTEN_PROBE_DEVICE_AUTH'] = '1' if device_auth else '0'
            return subprocess.run([shutil.which('flutter'),'test','--flavor','living','--no-pub','-r','expanded',
                                  'test/youtube_network_probe.dart'],env=env,timeout=200).returncode
        finally:
            service.close()


if __name__ == '__main__':
    raise SystemExit(run())

