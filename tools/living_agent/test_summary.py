"""Read-only, count-only diagnostics for multiple accounts and reversible name changes."""
import unittest

from operations import clean_result, command_args, Fault


class Summary(unittest.TestCase):
    def test_exclusion_buckets_are_private_numeric_and_closed(self):
        inp = {'exclusions': {'leaf_multi': 2, 'leaf_extra': True, 'secret': 11, 'folder_extra': 'secret'}}
        self.assertEqual(clean_result('library.summary', inp, True), {'exclusions': {'leaf_multi': 2}})
        self.assertEqual(clean_result('library.summary', inp, False), {})

    def test_art_roles_are_independent_counts(self):
        art = dict(privateWorks=9, landscapes=3, posters=4, logos=1, missingArt=2)
        self.assertEqual(clean_result("library.summary", dict(art, urls=["private"]), True), art)
        self.assertEqual(clean_result("library.summary", dict(art, logos=True), True),
                         {k:v for k, v in art.items() if k != "logos"})

    def test_counts_do_not_reveal_accounts(self):
        row = dict(slot=0, files=10, folders=2, expired=False, state="ready")
        next_row = dict(row, slot=1, state="expired", expired=True)
        data = {"accounts": [dict(row, name="private", secret="never"), next_row],
                "provided": 9, "posters": 8, "backdrops": 7, "details": 9, "extra": 1}
        clean = clean_result("library.summary", data, False)
        self.assertEqual(clean, dict(data, accounts=[row, next_row]))
        self.assertEqual(clean_result("library.summary", {"files": 5}, False), {"files": 5})
        for field in [dict(slot=-1),dict(files=True),dict(state="unknown"),dict(expired="no")]:
            with self.assertRaises(Fault):
                clean_result("library.summary", {"accounts": [dict(row, **field)]}, False)

    def test_art_status_never_releases_paths_or_unapproved_titles(self):
        row = dict(ref='w_a', rev='r_one', hasPoster=True, hasDetails=False, recorded=11,
                   episodeTotal=24, episodeUpdated=11, retrySeconds=75, artState='retry', shelfReason='segment',
                   address='https://example.invalid/secret', title='测试')
        data = {'items':[row]}
        for op in ('work.inspect','works.list'):
            self.assertEqual(clean_result(op, data, False)['items'], [dict(ref='w_a', rev='r_one')])
            result = clean_result(op, data, True)['items'][0]
            self.assertEqual(result['episodeTotal'],24)
            self.assertEqual(result['artState'],'retry')
            self.assertEqual(result['shelfReason'],'segment')
            self.assertNotIn('address',result)
        row['shelfReason']='raw-user-text'
        self.assertNotIn('shelfReason',clean_result('works.list', data, True)['items'][0])
        row['artState']='raw-user-text'
        self.assertNotIn('artState',clean_result('works.list', data, True)['items'][0])

    def test_batch_ids_only_returned_in_change_list(self):
        command_args("changes.list", None, None, {"offset": 0})
        item = {"ref":"f_a", "rev":"r_1", "batchId":"b_undo", "title":"测试影片"}
        self.assertEqual(clean_result("changes.list", {"items":[item]}, False)["items"][0],
                         {"ref":"f_a", "rev":"r_1", "batchId":"b_undo"})
        self.assertNotIn("batchId",clean_result("works.list", {"items":[item]}, True)["items"][0])
        with self.assertRaises(Fault):
            clean_result("changes.list", {"items":[dict(item,batchId="https://invalid")]}, False)
