"""Read-only numerical illustrations for the V3.1 whole-title FIFO rule.

No filesystem operations, requests, user identifiers or removal functions.
Production tests live in tools/living_cache/test_rolling.py.
"""
from dataclasses import dataclass
from typing import Tuple


@dataclass(frozen=True)
class Episode:
    title: int  # Synthetic group number, 0 = no verified grouping.
    added: int  # Sequence of addition, independent of "today" or play count.
    size: int   # GiB in this illustrative model only.
    protected: bool = False


@dataclass(frozen=True)
class Plan:
    action: str
    shortage: int = 0
    titles: Tuple[int, ...] = ()


def preview(episodes, *, incoming=0, remaining=0, staged=0, free=7093,
            priority=True, verified=True, busy=False, cap=4080, floor=2644):
    """All existing bytes not in episodes must be counted in staged or as protected rows."""
    if not verified or min(free, staged, remaining, cap, floor) < 0 or any(e.size < 0 for e in episodes):
        return Plan("inspect")
    if not remaining:
        return Plan("idle")
    if busy:
        return Plan("yield")
    cap = min(cap, 4080 if priority else 3584)
    if staged + remaining > cap:
        return Plan("online")
    used = staged + sum(e.size for e in episodes)
    need = max(0, used + remaining - cap, floor + (0 if priority else 128) + remaining - free)
    if not need:
        return Plan("admit")
    if not incoming:
        return Plan("wait", need)
    groups, protected = {}, {0, incoming}
    for episode in episodes:
        clock, size = groups.get(episode.title, (0, 0))
        groups[episode.title] = max(clock, episode.added), size + episode.size
        if episode.protected:
            protected.add(episode.title)
    selected, released = [], 0
    for _, title, size in sorted((a, k, b) for k, (a, b) in groups.items() if k not in protected and b):
        selected.append(title)
        released += size
        if released >= need:
            return Plan("recheck", need, tuple(selected))
    return Plan("wait", need)


if __name__ == "__main__":
    library = [Episode(1, 1, 5), Episode(1, 2, 6), Episode(2, 3, 7), Episode(3, 4, 4060, True)]
    for n in (0, 10, 15, 21):
        print(n, preview(library, incoming=4, remaining=n))
