"""Reproducible read-only coverage benchmark. Never persist provider links.
Only adjudicated evidence is counted. A missing provider or an empty test
matrix is not a comparison between providers.
"""
import json
import os
from collections import Counter
from pathlib import Path
from source311 import Anynab

# Fixed public test subjects. Distinct episodes of the same show count as
# different *targets*, never as two newly discovered works.
GROUPS = {
    "recent": "聪明镇 隐瞒之事 现在就出发 唐朝诡事录之长安 广州风云 新聊斋 心诉 云初令 火场追凶 疾风劲草 风生水起 此刻的生活 古乐风华录 无声的回响 两京十五日 谷雨 尚公主 小城良方 兰香如故 早春晴朗",
    "classic": "甄嬛传 琅琊榜 金粉世家 武林外传 大明王朝1566 三国演义 红楼梦 水浒传 西游记 大宅门 父母爱情 家有儿女 士兵突击 潜伏 亮剑 仙剑奇侠传 神雕侠侣 天龙八部 还珠格格 康熙王朝",
    "overseas": "绝命毒师 风骚律师 龙之家族 权力的游戏 生活大爆炸 老友记 怪奇物语 神探夏洛克 真探 黑镜 纸牌屋 摩登家庭 西部世界 曼达洛人 继承之战 毒枭 王冠 唐顿庄园 黑暗荣耀 鱿鱼游戏",
    "movie": "星际穿越 盗梦空间 流浪地球 无间道 霸王别姬 这个杀手不太冷 阿甘正传 教父 楚门的世界 让子弹飞 寻梦环游记 千与千寻 疯狂动物城 三傻大闹宝莱坞 泰坦尼克号 龙猫 我不是药神 肖申克的救赎 寄生虫 海上钢琴师",
    "shows": "凡人修仙传 斗罗大陆 一人之下 大理寺日志 中国奇谭 雾山五行 进击的巨人 名侦探柯南 海贼王 鬼灭之刃 灌篮高手 葬送的芙莉莲 夏目友人帐 灵笼 刺客伍六七 伍六七之玄武国篇 令人心动的offer 向往的生活 极限挑战 奔跑吧",
}


def matrix():
    groups = {}
    for label, line in GROUPS.items():
        for name in line.split():
            slot = (0,0) if label == "movie" else (1,1)
            groups[(name,*slot)] = label
    import re
    source = Path(__file__).resolve().parents[2] / "lib/pages_tv/living/short_drama.dart"
    entries = re.findall(r"DramaEdition\('([^']+)', (\d+), (\d+),",source.read_text("utf8"))
    for name,_,n in entries[:10]:
        for episode in (1,int(n)):
            groups[name,1,episode] = "short"
    if sorted(Counter(groups.values()).values()) != [20]*6:
        raise ValueError("fixture drift")
    return groups


def evaluate(samples):
    targets = list(matrix().values())
    stable = {k:set() for k in "ABC"}
    if len(samples) != 3:
        return dict(status="unmeasured")
    for wave in samples:
        if not isinstance(wave,list) or len(wave)!=120:
            raise ValueError("partial matrix")
        for target in wave:
            if (set(target)!={"A","B","C","wrong"} or any(type(v) is not bool for v in target.values())):
                raise ValueError("only exact verification flags are accepted")
            if target["wrong"]:
                return dict(status="wrong-episode",eligible=False)
    for name in stable:
        stable[name]={n for n in range(120) if sum(r[n][name] for r in samples)>=2}
    gained=stable["C"]-stable["A"]
    lost=stable["A"]-stable["C"]
    return dict(stable={k:len(v) for k,v in stable.items()},gained=len(gained),lost=len(lost),
                by_group=dict(Counter(targets[i] for i in gained)),eligible=len(gained)-len(lost)>=6)


if __name__ == "__main__":
    root=Path(os.environ["LOCALAPPDATA"])/"GhostenTV/living-agent-v1"
    print(json.dumps(dict(targets=len(matrix()),cohorts=dict(Counter(matrix().values())),
          pansou=(root/"pansou.exe").is_file(),anynab=bool(Anynab(root).config()),
          coverage=evaluate([])),ensure_ascii=False))
