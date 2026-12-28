"""Simplified Chinese editorial metadata, keyed by release, never by user input.

The public TVmaze descriptions have been adapted into short Chinese summaries
for the TV. Source for each key: https://www.tvmaze.com/shows/<ID>, CC BY-SA.
A display translation is not a claim about an official distribution title.
"""
import re
from urllib.parse import urlencode

# source id, original premiere year and original title must all match.
_EDITS = {
    86175: (2025, "Pluribus", "同乐者", "世界突然被一种共同的幸福感笼罩。偏偏是最不快乐的那个人，得想办法让人类重新拥有自己的选择。"),
    78665: (2025, "Dexter: Resurrection", "嗜血法医：杀魔复生", "德克斯特从昏迷中醒来，动身前往纽约寻找儿子哈里森。迈阿密的老同事追踪而至，他原本想弥补的过去又找上了门。"),
    84539: (2026, "Dutton Ranch", "达顿牧场", "贝丝和瑞普终于在自己的牧场安顿下来。为了守住这片好不容易得来的土地，两人不得不再次并肩面对危险。"),
    67154: (2025, "The Last Frontier", "最后的边境", "一架押运囚犯的飞机在阿拉斯加小镇附近坠毁。追捕逃犯的联邦执法官逐渐发现，这场空难可能另有隐情。"),
    85170: (2025, "Revenged Love", "逆爱", "被女友甩了以后，吴所畏决定接近她的新男友池骋。原本只想出口气，他却发现自己动了真心。"),
    75026: (2025, "MobLand", "黑帮领地", "伦敦两大家族的矛盾不断升级。身处权力中心的哈里负责收拾残局，也必须决定自己究竟忠于谁。"),
    84610: (2025, "Knife Edge: Chasing Michelin Stars", "刀锋之上：追逐米其林星", "厨师们为一颗米其林星全力以赴。镜头走进后厨，也跟随匿名评审，记录星级揭晓前的期待和压力。"),
    59344: (2022, "Tulsa King", "塔尔萨之王", "服刑二十五年后，纽约黑帮老将德怀特被派往陌生的塔尔萨。他从零开始招募帮手，试图重建自己的势力。"),
    60929: (2022, "Forræder", "叛徒：挪威版", "二十名选手住进一座别墅。他们要合作完成任务，还得从同伴中找出隐藏的叛徒。"),
    69998: (2023, "Cang Yuan Tu", "沧元图", "孟川幼年立誓为母亲报仇。从镜湖道院出发，他在一次次试炼中磨炼刀法，走上守护人族的道路。"),
    63452: (2022, "Жизнь по вызову", "应召生涯", "亚历山大经营着一家服务上流社会的中介公司，专替客户解决难题。那些被严密保守的秘密，也让他和团队随时面临危机。"),
    38052: (2023, "Silo", "末日地堡", "外面的世界据说早已不适宜生存，数千人世代住在地下。接连发生的离奇死亡，让一名工程师开始追问地堡的真相。"),
    72128: (2023, "The Amazing Digital Circus", "神奇数字马戏团", "几个人被困在光怪陆离的数字马戏团，换上了奇怪的新身体。要找到出口，他们得先应付一场又一场荒诞的冒险。"),
    44933: (2022, "Severance", "人生切割术", "马克和同事接受了一项手术，把工作和生活的记忆彻底分开。当两个世界出现交集，他们开始怀疑公司的真正目的。"),
    41375: (2022, "Pachinko", "弹子球游戏", "一个朝鲜移民家庭的四代人辗转异乡。他们在时代变迁中努力谋生，也一再面对关于归属与身份的选择。"),
    61315: (2024, "Dark Matter", "人生复本", "一名物理学家意外进入另一种人生。为了回到熟悉的家人身边，他必须穿过一个个由不同选择造就的世界。"),
    69956: (2023, "Frieren: Beyond Journey's End", "葬送的芙莉莲", "十年冒险结束，勇者一行击败了魔王。对寿命漫长的精灵芙莉莲来说，理解这些同行的人却要花上更久。"),
    57325: (2023, "Funny Woman", "妙女郎", "布莱克浦的选美冠军芭芭拉来到伦敦寻找自己的舞台，阴差阳错地闯进了电视喜剧圈。"),
    51042: (2022, "Batwheels", "蝙蝠车队", "一群拥有独立意识的超级英雄座驾组成小队，在哥谭市展开冒险，学会互相信任、一起解决难题。"),
    58535: (2023, "Last King of the Cross", "十字区的最后国王", "约翰和山姆从街头起步，逐渐在悉尼站稳脚跟。两兄弟一同走向权力中心，彼此的距离却越来越远。"),
    78720: (2024, "Dating Naked UK", "坦诚相见：英国篇", "单身嘉宾参加一场特别的约会实验。随着新成员接连到来，刚刚建立的感情也迎来考验。"),
    1559: (2015, "See No Evil", "监控破案录", "调查人员逐帧分析监控录像，从寻常的街头画面里寻找破案的关键线索。"),
    1581: (2015, "Gangland Undercover", "卧底黑帮", "查尔斯·法尔科深入三个摩托车帮派做卧底。为了取得信任，他始终在身份暴露的边缘周旋。"),
    1603: (2001, "Samurai Jack", "武士杰克", "一名古代武士被宿敌送到遥远的未来。为了回到自己的时代，杰克踏上寻找时空通道的旅程。"),
    1606: (1980, "Yes Minister", "是，大臣", "英国新任大臣吉姆·哈克满怀改革热情，却总在常务次官汉弗莱爵士滴水不漏的回答里碰壁。"),
    1611: (1994, "Spider-Man", "蜘蛛侠", "刚上大学的彼得·帕克一边应付学业和生活，一边以蜘蛛侠的身份保护纽约。"),
    1615: (2013, "Steven Universe", "宇宙小子", "史蒂文是守护者团队里最年幼的成员。他和宝石战士们一起冒险，逐渐了解自己的身世与力量。"),
    1632: (1998, "C.S. Forester's Horatio Hornblower", "霍恩布洛尔船长", "拿破仑战争时期，年轻的霍恩布洛尔在海上经历战火与风浪，从初出茅庐的见习军官成长为指挥官。"),
    1641: (2000, "Black Books", "布莱克书店", "伦敦一家二手书店的老板伯纳德最讨厌的事就是接待客人。他和店员曼尼、好友弗兰把小店过成了一场闹剧。"),
    1654: (2011, "Human Planet", "人类星球", "从冰原到沙漠，从海洋到城市，这部八集纪录片走访世界各地，观察人们如何适应截然不同的自然环境。"),
}


def chinese(value):
    return isinstance(value, str) and bool(re.search(r"[\u3400-\u9fff]", value))


def localized(row):
    return (chinese(row.get("title")) or str(row.get("title", "")).isdecimal()) and chinese(row.get("text"))


def original(row):
    return row.get("original") or row.get("title")


def same_release(a, b):
    return all(a.get(k) == b.get(k) for k in ("id", "year", "kind")) and original(a) == original(b)


def localize(row, previous=None):
    """No I/O for known releases. Preserve richer art and original search keys."""
    key = row.get("id", "")
    if (key, row.get("kind"), row.get("title"), row.get("year")) == ("cn.1.gKXlaRH4R0P6Sh", "film", "狂怒之阿登战役", 2014):
        if not chinese(row.get("text")):
            row.update(text="1944 年冬，阿登战役打响。一支美军坦克小队被困在敌后，必须在严寒和包围中寻找出路。", locale="zh-CN")
        return row
    if row.get("kind") != "series" or not re.fullmatch(r"maze\.[0-9]{1,10}", key):
        return row
    entry = _EDITS.get(int(key[5:]))
    if entry and (row["year"], original(row)) == entry[:2]:
        row.update(title=entry[2], original=entry[1], text=entry[3], locale="zh-CN", translation="editorial")
    elif previous and localized(previous) and same_release(row, previous):
        row.update(title=previous["title"], original=original(row), text=previous["text"],
                   locale="zh-CN", translation=previous.get("translation", "catalog"))
    return row


def supplement(row, token, read, clean):
    """Optional exact-ID translation for new arrivals; reject ambiguous matches."""
    imdb = row.get("imdb") or ""
    if not token or not re.fullmatch(r"tt[0-9]{5,12}", imdb) or row.get("kind") != "series" or localized(row):
        return
    params = urlencode({"external_source": "imdb_id", "language": "zh-CN"})
    payload = read("https://api.themoviedb.org/3/find/" + imdb + "?" + params,
                   headers={"Authorization": "Bearer " + token})
    rows = [i for i in payload.get("tv_results", []) if i.get("media_type", "tv") == "tv" and not i.get("adult")
            and str(i.get("first_air_date"))[:4] == str(row["year"]) and i.get("original_name") == original(row)]
    if len(rows) != 1:
        return
    title, summary = clean(rows[0].get("name")), clean(rows[0].get("overview"), 950)
    if chinese(title) and chinese(summary):
        row.update(title=title, original=original(row), text=summary, locale="zh-CN", translation="tmdb")
