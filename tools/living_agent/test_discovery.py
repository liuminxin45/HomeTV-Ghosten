import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import discovery as d

class DiscoverTest(unittest.TestCase):
    def test_clean_data_and_ratings(self):
        self.assertEqual(d.clean('http://example.org/private'), '')
        self.assertEqual(d.photo('https://static.tvmaze.com@other.site/x.jpg'),'')
        self.assertTrue(d.photo('//p1.qhimg.com/1234.jpg').startswith('https://'))
        self.assertGreater(d.weight(8,9000),d.weight(10,2))
        self.assertIsNone(d.card('test','预告片',2011,'film','剧情','这里','//p1.qhimg.com/1234.jpg',None))
    def test_drama_ranking_is_not_a_rating_and_details_require_identity(self):
        row=dict(id='b2', title='节目', pubdate='2024', cdncover='//p1.qhimg.com/1234.jpg', comment='简介',score=10)
        for identity,expected in [('b1',None),('b2','大陆')]:
            details=dict(ent_id=identity,title='节目',pubdate='2024',area=['大陆'])
            with patch.object(d,'read',side_effect=[{'data':{'movies':[row]}},{'data':details}]):
                card,=d.china(2,1)
                self.assertNotIn('score', card)
                self.assertNotIn('label', card)
                self.assertEqual(card.get('area'),expected)

    def test_premiere_not_latest_broadcast_sets_the_year(self):
        today = d.datetime(2026, 2, 15).date()
        def episode(key, stamp, score=7.8):
            return {'_embedded': {'show': {'name': '剧名', 'id': key, 'premiered': stamp,
                'summary': '剧情', 'rating': {'average': score}, 'image': {'original':'//p1.qhimg.com/1234.jpg'}}}}
        rows = [episode(1, '2011-01-01'), episode(2, '2026-02-16'), episode(3, '2025-03-19'),
                episode(3, '2025-03-19'), episode(4, '2025-01-01', 7.4)]
        with patch.object(d,'read',return_value=rows):
            result = list(filter(None, d.streamed(today, today)))
        self.assertEqual([(r['id'],r['year'],r['premiere']) for r in result],[('maze.3',2025,'2025-03-19')])

    def test_recent_chart_never_invents_a_rating_or_reclassifies_a_rerun(self):
        row = dict(id='m2',title='片名',pubdate='2026-02-08',score=9.7,comment='简介',
                   cdncover='//p1.qhimg.com/1234.jpg')
        with patch.object(d,'read',return_value={'data':{'movies':[row,dict(row,id='m3',pubdate='1999')]}}):
            film, = d.china(1,1,2026)
        self.assertEqual(film['chartRank'],1)
        self.assertNotIn('score',film)
        self.assertNotIn('label',film)

    def test_recent_film_requires_confirmed_subject_year_and_medium(self):
        today = d.datetime(2026, 2, 15).date()
        source = {'subjects':[dict(id='123',title='片名',rate='8.4')]}
        facts = dict(id='123',title='片名 (2025)',is_tv=False,release_year='2025',rate='8.1',subtype='Movie')
        film = dict(en_id='t1',titleTxt='片名',year='2025',cat_id=1,
                    cover='//p1.qhimg.com/1234.jpg',description='简介')
        for changes, found in [({},True),({'year':'1998'},False),({'cat_id':2},False),({'titleTxt':'片名2'},False)]:
            results = {'data':{'longData':{'rows':[dict(film,**changes)]}}}
            with patch.object(d,'read',side_effect=[source,{'subject':facts},results]):
                items = list(d.rated_films(today,lambda:True))
            self.assertEqual(bool(items),found)
            if items:
                self.assertEqual((items[0]['score'],items[0]['label']),('8.1','豆瓣'))
        with patch.object(d,'read',side_effect=[source,{'subject':dict(facts,id='888')}] ) as fn:
            self.assertEqual(list(d.rated_films(today,lambda:True)),[])
            self.assertEqual(fn.call_count,2)

    def test_localized_release_preserves_the_original_and_rejects_reused_keys(self):
        entry = dict(id='maze.86175', title='Pluribus', kind='series', year=2025, text='x'*500)
        result = d.zh.localize(dict(entry))
        self.assertEqual(result['original'],entry['title'])
        self.assertTrue(d.zh.localized(result))
        for changed in (dict(year=2026),dict(kind='film'),dict(title='Elsewhere'),dict(id='maze.01')):
            row = d.zh.localize(dict(entry,**changed),result)
            self.assertFalse(d.zh.localized(row))
        self.assertEqual(d.zh.localize(dict(result)),result)

    def test_translation_uses_exact_external_id_and_one_verified_release(self):
        entry = dict(id='maze.400',title='Show',kind='series',year=2025,text='The show',imdb='tt1234567')
        ok = dict(name='剧名',overview='本剧讲述了一个故事。',first_air_date='2025-01-12',original_name='Show')
        for matches in ([ok,ok],[dict(ok,first_air_date='2026')],[dict(ok,adult=True)], [dict(ok,overview='http://invalid')],[ok]):
            row = dict(entry)
            d.zh.supplement(row,'test',lambda *a,**k: {'tv_results':matches},d.clean)
            self.assertEqual(d.zh.localized(row),matches==[ok])
        self.assertEqual(d.zh.localize(dict(entry), row)['title'],'剧名')

    def test_lost_upstream_does_not_destroy_snapshot(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)/'explore34.json'
            before={'v':1,'day':'2026-01-01','items':[{'id':'known'}]}
            p.write_bytes(d.encode(before))
            with patch.object(d,'read',side_effect=TimeoutError()):
                self.assertEqual(d.refresh(tmp),before)
                self.assertEqual(json.loads(p.read_bytes()),before)
    def test_target_is_an_identifier_not_a_request_url(self):
        with self.assertRaises(Exception):
            d.OpenJobs().submit("https://www.example.org/abc.webm")
    def test_relay_cannot_serve_a_changed_file_or_bogus_range(self):
        import public_edition as ed
        import hashlib
        self.assertEqual(ed.extent('bytes=0-9',20),(0,10))
        self.assertEqual(ed.extent('bytes=-5',20),(15,20))
        self.assertEqual(ed.extent('bytes=9-',20),(9,20))
        for r in ('bytes=1-0', 'bytes=-', 'bytes=20-', 'bytes=5-6,9-10'):
            with self.assertRaises(Exception):
                ed.extent(r,20)
        with tempfile.TemporaryDirectory() as root, patch.object(ed,'SIZE',4), patch.object(ed,'SHA', hashlib.sha256(b'good').hexdigest()):
            target = Path(root)/ed.STAGED
            target.write_bytes(b'good')
            self.assertTrue(ed.confirmed(root)['relay'])
            target.unlink()
            target.write_bytes(b'evil')
            with self.assertRaises(Exception):
                ed.confirmed(root)
    def test_media_requires_disjoint_video_samples(self):
        class Reply:
            status=206
            def __init__(self, pos, size=1600000):
                from email.message import Message
                self.headers=Message()
                self.headers['Content-Range']=f'bytes {pos}-{pos+65535}/{size}'
                self.headers['Content-Type']='video/webm'
                self.data=(b'\x1aE\xdf\xa3V_VP9'+bytes(range(256))*256)[:65536]
            def read(self,n): return self.data
            def __enter__(self):return self
            def __exit__(self,*a):pass
        with patch.object(d.urllib.request,'build_opener') as get:
            outputs=[Reply(0),Reply(800000)]
            get.return_value.open.side_effect=outputs
            with self.assertRaises(ValueError): d.inspect_open('commons.moon1902')
            outputs[1].data=outputs[1].data[::-1]
            get.return_value.open.side_effect=outputs
            self.assertEqual(d.inspect_open('commons.moon1902')['bytes'],1600000)
            outputs[0].data=b'<html>'+bytes(65530)
            get.return_value.open.side_effect=outputs
            with self.assertRaises(ValueError):d.inspect_open('commons.moon1902')
