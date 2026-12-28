"""The allowlist shared by PC CLI, MCP and TV. No generic shell or file actions."""
from __future__ import annotations

import re

from provider import safe_label


class Fault(Exception):
    def __init__(self, http: int, code: str):
        super().__init__(code)
        self.http = http
        self.code = code


def ensure(cond, status=422, code='invalid-request'):
    if not cond:
        raise Fault(status, code)


READS = {'library.summary', 'changes.list', 'issues.list', 'works.list',
         'work.inspect', 'episodes.gaps', 'variants.list'}
WRITES = {'share.listChanges', 'job.retry', 'name.propose', 'favorite.set',
          'follow.set', 'watched.set', 'continue.hide', 'changes.undo'}
IMPORT = 'share.import'
ID = re.compile(r'[A-Za-z0-9_-]{1,96}')
REF = re.compile(r'[fwb]_[A-Za-z0-9_-]{1,86}')
REV = re.compile(r'r_[A-Za-z0-9_-]{1,86}')
COUNTS = {'files', 'works', 'pending', 'review', 'failed', 'applied', 'unknown', 'queued', 'unavailable',
          'manual', 'local', 'provided', 'extra', 'privateWorks', 'posters', 'details', 'backdrops', 'landscapes', 'logos', 'missingArt'}


def integer(n, lo=0, hi=10000000):
    return type(n) is int and lo <= n <= hi


def text(value, maximum):
    ensure(type(value) is str and 0 < len(value) <= maximum)
    safe_label(value)


def command_args(op, target, revision, args):
    ensure(type(op) is str and type(args) is dict)
    ensure(op in READS | WRITES | {IMPORT})
    wanted = op not in ('library.summary', 'changes.list', 'issues.list', 'works.list', 'share.listChanges', 'changes.undo', IMPORT)
    if wanted:
        ensure(type(target) is str and REF.fullmatch(target))
    else:
        ensure(target is None)
    if op in WRITES and wanted:
        ensure(type(revision) is str and REV.fullmatch(revision))
    else:
        ensure(revision is None)
    if op in ('library.summary', 'share.listChanges', 'job.retry'):
        ensure(not args)
    elif op in READS:
        ensure(set(args) <= {'offset'} and integer(args.get('offset', 0)))
    elif op == 'changes.undo':
        ensure(set(args) == {'batchId'} and type(args['batchId']) is str and ID.fullmatch(args['batchId']))
    elif op == 'name.propose':
        ensure(set(args) <= {'title', 'season', 'episode'})
        text(args.get('title'), 96)
        ensure(integer(args.get('season', 1), 1, 999) and integer(args.get('episode', 1), 1, 9999))
    elif op == IMPORT:
        ensure(set(args) <= {'title', 'bundle', 'account', 'code', 'passcode'})
        # The title is only a hint. A bare official link carries an empty hint.
        title = args.get('title')
        if title != '':
            text(title, 96)
            ensure('合集' not in title and '总目录' not in title)
        ensure(args.get('bundle') is False and integer(args.get('account', 0), 0, 100))
        ensure(type(args.get('code')) is str and re.fullmatch('[a-zA-Z0-9]{12}', args['code']))
        if 'passcode' in args:
            ensure(type(args['passcode']) is str and re.fullmatch('[a-zA-Z0-9]{4,8}', args['passcode']))
    else:
        ensure(set(args) == {'value'} and type(args['value']) is bool)


def clean_result(op, obj, titles):
    """Default-deny extra fields, credentials and unsupported free text, including in MCP."""
    ensure(type(obj) is dict)
    result = {}
    if op == IMPORT:
        allowed = ('saved', 'indexed', 'duplicate', 'unavailable', 'pending', 'failed', 'ambiguous', 'no_space', 'account_unavailable')
        if obj.get('status') in allowed:
            result['status'] = obj['status']
        if integer(obj.get('count')):
            result['count'] = obj['count']
        return result
    for key in COUNTS | {'offset', 'total', 'count', 'changed', 'conflicts'}:
        if integer(obj.get(key)):
            result[key] = obj[key]
    if op == 'library.summary' and titles and type(obj.get('exclusions')) is dict:
        result['exclusions'] = {k: n for k, n in obj['exclusions'].items()
                                if k in ('leaf_extra', 'leaf_zero', 'leaf_multi', 'folder_extra',
                                         'folder_zero', 'other', 'numbered', 'dash', 'separator', 'end',
                                         'unclassified', 'long', 'short', 'repeat', 'backward', 'forward',
                                         'bare', 'explicit', 'letters', 'punctuation', 'multiple') and integer(n)}
    if op == 'library.summary' and 'accounts' in obj:
        rows = obj['accounts']
        ensure(type(rows) is list and len(rows) <= 101)
        accounts = []
        for row in rows:
            ensure(type(row) is dict and integer(row.get('slot'), 0, 100))
            ensure(integer(row.get('files')) and integer(row.get('folders')))
            ensure(type(row.get('expired')) is bool)
            ensure(row.get('state') in ('ready', 'pending', 'expired', 'retry', 'missing'))
            accounts.append({k: row[k] for k in ('slot', 'files', 'folders', 'expired', 'state')})
        result['accounts'] = accounts
    if op in WRITES and type(obj.get('batchId')) is str and ID.fullmatch(obj['batchId']):
        result['batchId'] = obj['batchId']
    if op not in READS or op == 'library.summary' or 'items' not in obj:
        return result
    rows = obj['items']
    ensure(type(rows) is list and len(rows) <= 50)
    result['items'] = []
    for row in rows:
        ensure(type(row) is dict)
        clean = {}
        for key, pattern in [('ref', REF), ('rev', REV)]:
            ensure(type(row.get(key)) is str and pattern.fullmatch(row[key]))
            clean[key] = row[key]
        for key in ('season', 'episode', 'episodes', 'variants', 'missing'):
            value = row.get(key)
            if integer(value) or (type(value) is list and len(value) <= 1000 and all(map(integer, value))):
                clean[key] = value
        if op == 'changes.list':
            batch = row.get('batchId')
            ensure(type(batch) is str and re.fullmatch(r'b_[a-zA-Z0-9_-]{1,86}', batch))
            clean['batchId'] = batch
        if titles:
            if op in ('work.inspect', 'works.list'):
                for key in ('hasPoster', 'hasBackdrop', 'hasDetails', 'direct', 'hasLandscape', 'hasLogo', 'hasCast', 'hasStills', 'onShelf'):
                    if type(row.get(key)) is bool:
                        clean[key] = row[key]
                for key in ('recorded','matchedStills','episodeTotal','episodeUpdated','retrySeconds','candidateCount'):
                    if integer(row.get(key)):
                        clean[key] = row[key]
                if row.get('shelfReason') in ('segment', 'label', 'unidentified'):
                    clean['shelfReason'] = row['shelfReason']
                if row.get('artState') in ('hidden','pinned','public','catalog','waiting','blocked','retry','missing',
                                           'ambiguous','incomplete','matched','local','partial'):
                    clean['artState'] = row['artState']
            for key in ('favorite', 'follow', 'watched', 'hidden'):
                if type(row.get(key)) is bool:
                    clean[key] = row[key]
            for key in ('title', 'nameHint', 'suggestion', 'status'):
                if row.get(key):
                    text(row[key], 160)
                    clean[key] = row[key]
        result['items'].append(clean)
    return result
