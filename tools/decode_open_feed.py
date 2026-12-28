"""Decode the first 2 s of each public film route, with no media written to disk.

Generate docs/living/v130/feed-probe.json with tools/probe_open_feed.dart first.
Run python tools/decode_open_feed.py > docs/living/v130/feed-decode.json
"""
import concurrent.futures
import json
import subprocess
import sys
from pathlib import Path

REPORT = Path(__file__).resolve().parents[1] / 'docs/living/v130/feed-probe.json'
OFFICIAL = (
    'https://images-assets.nasa.gov/video/',
    'https://video.blender.org/object-storage/web_videos/',
    'https://storage.googleapis.com/cpe-sample-media/content/',
)
UA = 'AndroidXMedia3/1.6.1 (Linux;Android 14)'


def decode(item):
    url = item['url']
    if not url.startswith(OFFICIAL) or not url.endswith(('.m3u8', '.mp4')):
        raise ValueError('Expected an official film URL')
    cmd = [
        'ffmpeg', '-nostdin', '-hide_banner', '-loglevel', 'error', '-xerror',
        '-rw_timeout', '12000000', '-user_agent', UA,
        '-protocol_whitelist', 'https,tls,tcp,httpproxy', '-threads', '2', '-i', url,
        '-map', '0:v:0', '-map', '0:a:0?', '-t', '2', '-progress', 'pipe:1',
        '-f', 'null', '-',
    ]
    result = {'title': item['title'], 'url': url}
    try:
        proc = subprocess.run(cmd, capture_output=True, timeout=40, check=False)
        frames = [int(s[6:]) for s in proc.stdout.splitlines() if s.startswith(b'frame=')]
        result['frames'] = max(frames, default=0)
        if proc.returncode or proc.stderr or not result['frames']:
            result['error'] = proc.stderr.decode('utf-8', errors='replace')[:280] or 'no decoded frames'
    except subprocess.TimeoutExpired:
        result['error'] = 'timeout'
    return result


def main():
    report = Path(sys.argv[1]) if len(sys.argv) == 2 else REPORT
    data = json.loads(report.read_text('utf-8-sig'))
    items = [item for source in data for item in source['checks']]
    if not items or not all(source['checks'] for source in data):
        raise ValueError('Incomplete catalogue probe')
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as workers:
        results = list(workers.map(decode, items))
    sys.stdout.buffer.write((json.dumps(results, ensure_ascii=False, indent=2) + '\n').encode())
    return int(any('error' in r for r in results))


if __name__ == '__main__':
    sys.exit(main())
