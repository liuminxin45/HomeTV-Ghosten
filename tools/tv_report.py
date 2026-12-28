"""Write the per-scene Markdown table from unmodified tv_frames JSON dumps."""
import argparse
import json
from pathlib import Path


def percentile(values):
    return sorted(values)[(95 * len(values) + 99) // 100 - 1] if values else None


def metric(value):
    return "—" if value is None else f"{value:.2f}"


def rows(source):
    doc = json.loads(Path(source).read_text("utf8"))
    labels = {"home": "首页", "repeat": "首页复测", "drawer": "边栏开合", "navigation": "边栏换页",
              "search": "搜索", "burst_home": "首页连按", "first": "电影墙", "warm": "电影墙复测",
              "burst": "电影墙连按", "wall": "电影墙", "enter": "详情进入", "back": "详情返回"}
    for key, obj in doc.items():
        if not isinstance(obj, dict) or "present_ns" not in obj:
            continue
        samples = obj["present_ns"]
        if key.startswith("details"):
            modes = [(("首次" if key.endswith("first") else "复测") + label, [i])
                     for i, label in enumerate(["详情进入", "详情返回"])]
        else:
            modes = [(labels.get(key, key), list(range(len(samples))))]
        for label, indices in modes:
            period = obj["period"]
            spans = [[b - a for a, b in zip(samples[i], samples[i][1:])] for i in indices]
            ns = [n for seq in spans for n in seq]
            rates = [1e9 * len(seq) / sum(seq) for seq in spans if seq]
            fps = min(60, 1e9 / period, 1e9 * len(ns) / sum(ns)) if ns else None
            first = [obj["first_present_delay_ms"][i] for i in indices if "first_present_delay_ms" in obj]
            first = [v for v in first if v is not None]
            before = sum((obj["before_input_frames"][i] or 0) for i in indices if "before_input_frames" in obj)
            ms = [n / 1e6 for n in ns]
            yield [label, len(spans), sum(not s for s in spans), len(ns), metric(fps), metric(min(rates, default=None)),
                   metric(percentile(ms)), metric(max(ms, default=None)), sum(v > 16.67 for v in ms),
                   sum(v > 1.5 * period for v in ns), before, metric(percentile(first))]


def key_table(doc):
    """Append every presentation gap and preserve empty captures for review."""
    entries = []
    names = {"19": "上", "20": "下", "21": "左", "22": "右", "23": "确认", "4": "返回"}
    groups = [("", doc)] if isinstance(doc, dict) else [
        (str(r.get("mask", "?")) + " / ", r) for r in doc if isinstance(r,dict)]
    for prefix, data in groups:
        for name, row in data.items():
            if not isinstance(row,dict) or "present_ns" not in row:
                continue
            labels = [names.get(k, k if k.isdigit() else "?") for k in row.get("keys", "").split()]
            burst = "burst_delay_ms" in row or "per_burst_fps" in row
            for n, stamps in enumerate(row["present_ns"]):
                label = "".join(labels) if burst else labels[n] if n < len(labels) else "?"
                spans = [(b-a)/1e6 for a,b in zip(stamps, stamps[1:])]
                delays = row.get("first_present_delay_ms", [])
                before = row.get("before_input_frames", [])
                prior = before[n] if n < len(before) else None
                slow = "，".join(f"#{i} {v:.3f}" for i,v in enumerate(spans,1) if v > 33.33)
                notes = []
                if not spans:
                    notes.append("缺间隔")
                if prior:
                    notes.append(f"输入前 {prior} 帧")
                if slow:
                    notes.append("待归因")
                if any(v <= 0 for v in spans):
                    notes.append("时序异常")
                if spans and percentile(spans) > 16.67:
                    notes.append("P95 超标")
                entries.append([prefix+name, n+1, label or "?", len(spans),
                                metric(delays[n] if n < len(delays) else None), metric(percentile(spans)),
                                slow or "—", "，".join(notes) or "—"])
    if not entries:
        return ""
    head = ["", "### 逐键与连续键组", "",
            "保留输入前帧与空段。连按以整组计时。长帧编号从组内第一个间隔起算，需与构帧及图片就绪记录对照才能归因。",
            "", "| 场景 | 序号 | 键序 | 间隔数 | 首帧 ms | P95 ms | 超过 33.33 ms 的间隔 | 复核 |",
            "| --- | ---: | --- | ---: | ---: | ---: | --- | --- |"]
    return "\n".join(head+["| " + " | ".join(map(str, row)) + " |" for row in entries])


def report(source):
    lines = ["| 场景 | 键或组 | 缺间隔 | 间隔 | FPS | 最慢键或组 | P95 ms | 最大 ms | >16.67 ms | >1.5 周期 | 输入前帧 | 系统首帧 P95 ms |",
             "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    for row in rows(source):
        lines.append("| " + " | ".join(map(str, row)) + " |")
    return "\n".join(lines) + "\n" + key_table(json.loads(Path(source).read_text("utf8")))


def effects(source):
    data = json.loads(Path(source).read_text("utf8"))
    labels = {31: "仅焦点", 47: "焦点与标题", 15: "完整效果", 0: "关闭四项",
              14: "关闭景深", 13: "关闭高光", 11: "关闭玻璃", 7: "关闭换图渐变"}
    table = [
        "| 模式 | 首页 FPS | 首页缺间隔 | 边栏 FPS | 输入至光栅 P95 | 构建 P95 | 光栅 P95 | 图片就绪 P95 |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for record in data:
        mask = record['mask']
        phase = record['phases']
        home = record['home']
        missing = sum(len(s) < 2 for s in home['present_ns'])
        cells = [f"{labels.get(mask, '未知')} ({mask})", metric(home['summary']['raw_fps']),
                 str(missing), metric(record['drawer']['summary']['raw_fps'])]
        for key in ['toRaster', 'build', 'raster', 'image']:
            cells.append(metric(phase[key][1] if phase.get(key) else None))
        table.append('| ' + ' | '.join(cells) + ' |')
    return '\n'.join(table) + '\n' + key_table(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", type=Path, nargs="+")
    parser.add_argument("--effects", action="store_true", help="Read tv_compare dumps (times in milliseconds)")
    args = parser.parse_args()
    for file in args.files:
        print(f"\n### {file.stem}\n\n{effects(file) if args.effects else report(file)}")
