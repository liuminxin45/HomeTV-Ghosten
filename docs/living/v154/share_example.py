"""Python 3.10+ 离线设计样例。只演算一级目录差异，不模拟客户端、不联网、不调用 AI。

输入是预先授权的目录、独立观察编号和合成分页。生产端仍须核对每页的授权、
父目录、次序及总数。本例用单调递增的分钟数表示时间，不读取设备或真实文件。
"""

from dataclasses import dataclass, field

ROOT = "来自：分享"
PAGE = 100


@dataclass(frozen=True)
class Row:
    fid: str
    name: str
    folder: bool = True


@dataclass
class Index:
    # 一个账号绑定槽对应一个经确认的一级入口。包内仅保留本地视频引用。
    slot: str
    root_id: str
    refs: dict[str, tuple[str, ...]] = field(default_factory=dict)
    missing: dict[str, int] = field(default_factory=dict)
    last_round: int = 0

    def check(self, source, round_id, minute, pages, total, load_new):
        """返回（入口页数，新包数，本地识别数，疑难数，回收包数）。无效观察返回 None。"""
        if source != (self.slot, self.root_id, ROOT) or self.root_id in ("", "0"):
            return None
        if round_id <= self.last_round or total is None or total < 0 or not pages:
            return None
        # 先检查未过滤的原始行。可信空清单必须有明确的总数 0 和一个空页。
        if len(pages) != max(1, (total + PAGE - 1) // PAGE):
            return None
        if any(len(page) != min(PAGE, total - i * PAGE) for i, page in enumerate(pages)):
            return None
        rows = [row for page in pages for row in page]
        if any(not r.name or not r.fid for r in rows) or len({r.fid for r in rows}) != total:
            return None

        current = {r.fid for r in rows if r.folder}
        added = current - self.refs.keys()
        parsed = uncertain = removed = 0
        for fid in sorted(added):
            videos = tuple(load_new(self.slot, fid))  # 合成的一次性导入结果
            self.refs[fid] = videos
            parsed += len(videos)
            uncertain += sum("待辨" in name for name in videos)  # 仅统计预设标记
        for fid in current:
            self.missing.pop(fid, None)
        for fid in self.refs.keys() - current:
            if minute - self.missing.setdefault(fid, minute) >= 10:
                del self.refs[fid], self.missing[fid]
                removed += 1
        self.last_round = round_id
        return len(pages), len(added), parsed, uncertain, removed


def main():
    a = Index("A", "root-a")
    root = ("A", "root-a", ROOT)
    old = [Row(str(i), f"旧包{i}") for i in range(1, 101)]
    a.refs = {r.fid: tuple(f"{r.fid}-{j}.mp4" for j in range(100)) for r in old}
    assert sum(map(len, a.refs.values())) == 10_000
    fresh = Row("new", "新剧")
    listing = [old, [fresh, Row("loose", "散放视频.mp4", False)]]
    files = [f"S01E{i:02}.mkv" for i in range(1, 12)] + ["待辨.mkv"]
    calls = []

    def load(slot, fid):
        calls.append((slot, fid))
        assert (slot, fid) == ("A", "new")
        return files

    # 名称精确匹配，拒绝另一个账号、同名异根、半角冒号和相似目录。
    for bad in [("B", "root-a", ROOT), ("A", "other", ROOT),
                ("A", "root-a", "来自:分享"), ("A", "root-a", "分享")]:
        assert a.check(bad, 1, 0, listing, 102, load) is None
    assert not calls
    first = a.check(root, 1, 0, listing, 102, load)
    assert first == (2, 1, 12, 1, 0)
    same = a.check(root, 2, 1, listing, 102, load)
    assert same == (2, 0, 0, 0, 0)
    files.pop()
    listing[1][0] = Row("new", "新剧改名")
    assert a.check(root, 3, 2, listing, 102, load) == same
    assert len(a.refs["new"]) == 12 and "loose" not in a.refs

    # 先消失再重现。第二次消失时重新计时，异常、重放和过早复核均不能回收。
    a.check(root, 4, 3, [old], 100, load)
    assert a.missing == {"new": 3}
    a.check(root, 5, 9, listing, 102, load)
    assert not a.missing
    a.check(root, 6, 10, [old], 100, load)
    a.check(root, 7, 19, [old], 100, load)
    assert a.check(root, 7, 20, [old], 100, load) is None
    for pages, total in [([], 0), ([[]], None), ([[]], 100), ([old], 101), ([old, [old[0]]], 101)]:
        assert a.check(root, 8, 20, pages, total, load) is None
    assert a.missing == {"new": 10} and "new" in a.refs
    assert a.check(root, 9, 20, [old], 100, load) == (1, 0, 0, 0, 1)
    assert len(a.refs) == 100 and "new" not in a.refs
    assert calls == [("A", "new")]
    # 真实空清单也必须经过两次确认。账号 B 的同名引用与 A 隔离。
    b = Index("B", "root-b", {"1": ("B.mkv",)})
    b.check(("B", "root-b", ROOT), 1, 0, [[]], 0, load)
    assert "1" in b.refs
    b.check(("B", "root-b", ROOT), 2, 10, [[]], 0, load)
    assert not b.refs and "1" in a.refs
    print("基线 100 个旧目录 / 10000 部视频。只读新增包 1 次，识别 12 集，疑难 1 项，AI 请求 0 次。")
    print("下一轮一级 2 页，旧目录读取 0 次，识别 0 次。改名不进入，单集删除不可见。")
    print("重现取消待清理，异常清单不计票。再次消失满 10 分钟后独立复核，回收 1 个包的本地引用。")
    print("范围、分页、空清单、账号隔离断言全部通过。")


if __name__ == "__main__":
    main()
