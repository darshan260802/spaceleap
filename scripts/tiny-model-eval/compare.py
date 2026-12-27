"""Scores every way of recognising simple requests. See run.sh.

Cut-offs are chosen on "tune" plus CLINC150 "val", then applied once to "test" plus CLINC150 "test".
"""
import json
import os
import sys

import numpy as np
from sklearn.linear_model import LogisticRegression

work, clinc_path, requests_path = sys.argv[1:4]
ACTIONS = ["newTab", "nextTab", "previousTab", "scrollDown", "scrollUp", "scrollTop", "scrollBottom", "zoomIn", "zoomOut"]
INSTANT = {
    "key cmd+t": "newTab", "key ctrl+tab": "nextTab", "key ctrl+shift+tab": "previousTab", "scroll down 12": "scrollDown", "scroll down 5": "scrollDown",
    "scroll up 12": "scrollUp", "scroll up 5": "scrollUp", "key cmd+up": "scrollTop", "key cmd+down": "scrollBottom", "key cmd++": "zoomIn", "key cmd+-": "zoomOut",
}

# ---- requests


def load():
    rows, part = [], None
    for line in open(requests_path):
        line = line.strip()
        if line.startswith("## "):
            part = tuple(line[3:].split())
        elif line and not line.startswith("#"):
            rows.append((part[0], part[1], line, "own"))
    clinc = json.load(open(clinc_path))
    for split, names in {"train": ["train", "oos_train"], "tune": ["val", "oos_val"], "test": ["test", "oos_test"]}.items():
        found = [text for name in names for text, _ in clinc[name]]
        # Every fifth is plenty for training. Tuning and testing use them all.
        rows += [(split, "none", text, "clinc") for text in (found[::5] if split == "train" else found)]
    return rows


rows = load()
if sys.argv[4] == "texts":
    open(f"{work}/texts.txt", "w").write("\n".join(r[2] for r in rows))
    open(f"{work}/rows.tsv", "w").write("\n".join("\t".join([r[0], r[1], r[3]]) for r in rows))
    sys.exit()

data = {name: json.load(open(f"{work}/{name}.json")) for name in sys.argv[4].split(",")}
normal, instant = next(iter(data.values()))["normal"], [INSTANT.get(x, "none") for x in next(iter(data.values()))["instant"]]
split = np.array([r[0] for r in rows])
label = np.array([r[1] for r in rows])
own = np.array([r[3] == "own" for r in rows])

# ---- rules that need no model

NEGATIVE = {"don't", "dont", "not", "never", "no", "stop", "without"}
QUESTION = {"what", "what's", "which", "who", "why", "how", "is", "where", "when", "does", "do", "are"}
JOIN = {"and", "then", "until", "after", "before"}


def guarded(text):
    """Requests the matcher must leave alone whatever it scores."""
    words = text.split()
    return not words or len(words) > 9 or bool(set(words) & (NEGATIVE | {"then", "until"})) or "and" in words or words[0] in QUESTION


FILLER = set("a an the me my this that it for to of on in up out please can could we you i want need let let's have get give one some more bit little further again just page here now over "
             "go move take bring show see jump switch change back very right all way whole straight there browser site".split())
# Every word must be known. One unknown word ("comments", "sidebar") hands the request to the model.
RULES = [
    ("newTab", {"tab"}, {"new", "another", "fresh", "blank", "empty", "extra", "clean"}, {"open", "make", "start", "add", "create", "launch", "brand"}),
    ("nextTab", {"tab"}, {"next", "right", "following"}, {"flip", "hop", "slide", "skip", "along"}),
    ("previousTab", {"tab"}, {"previous", "left", "preceding", "prior"}, {"flip", "hop", "slide", "skip", "return"}),
    ("scrollTop", {"top"}, {"top"}, {"scroll", "head", "return", "scrolling"}),
    ("scrollBottom", {"bottom"}, {"bottom"}, {"scroll", "head", "down", "scrolling"}),
    ("zoomIn", {"zoom"}, {"in", "increase"}, {"closer"}),
    ("zoomOut", {"zoom"}, {"out", "decrease", "reduce"}, set()),
    ("scrollDown", {"scroll", "scrolling"}, {"down", "lower"}, {"keep", "carry", "continue"}),
    ("scrollUp", {"scroll", "scrolling"}, {"up", "higher"}, {"keep", "carry", "continue"}),
]


def word_rules(text):
    words = set(text.split())
    fits = [name for name, topic, sign, extra in RULES if words & topic and words & sign and words <= topic | sign | extra | FILLER]
    return fits[0] if len(fits) == 1 else "none"


examples = {normal[i]: label[i] for i in np.flatnonzero((split == "train") & own) if label[i] != "none"}
known = np.array([instant[i] if instant[i] != "none" else examples.get(normal[i], "none") for i in range(len(rows))])
ruled = np.array([known[i] if known[i] != "none" or guarded(normal[i]) else word_rules(normal[i]) for i in range(len(rows))])
blocked = np.array([guarded(t) for t in normal])

# ---- embeddings


def nearest(vectors):
    """Best example per action, and how far it leads the runner-up (examples of "none" compete too)."""
    unit = vectors / np.maximum(np.linalg.norm(vectors, axis=1, keepdims=True), 1e-9)
    train = (split == "train") & own
    scores = np.stack([(unit @ unit[train & (label == name)].T).max(axis=1) for name in ACTIONS + ["none"]], axis=1)
    return scores


def trained(vectors):
    """A small classifier on top of the vectors, trained with thousands of unrelated requests."""
    unit = vectors / np.maximum(np.linalg.norm(vectors, axis=1, keepdims=True), 1e-9)
    train = split == "train"
    weight = np.where(own, 20.0, 1.0)
    model = LogisticRegression(C=30, max_iter=3000).fit(unit[train], label[train], sample_weight=weight[train])
    return model.predict_proba(unit)[:, [list(model.classes_).index(n) for n in ACTIONS + ["none"]]]


def decide(scores, cut, lead):
    order = np.sort(scores, axis=1)
    pick = scores.argmax(axis=1)
    sure = (order[:, -1] >= cut) & (order[:, -1] - order[:, -2] >= lead) & (pick < len(ACTIONS)) & ~blocked
    return np.where(sure, np.array(ACTIONS + ["none"])[pick], "none")


def merged(found):
    return np.where(known != "none", known, found)


def code(names):
    return np.array([(ACTIONS + ["none"]).index(n) for n in names])


def parts(scores, part):
    """For one part: the pick, its score and lead, and what is known without a model."""
    order = np.sort(scores[part], axis=1)
    return scores[part].argmax(axis=1), order[:, -1], order[:, -1] - order[:, -2]


NONE = len(ACTIONS)


def tune(scores):
    """The most coverage with no wrong accept on the tuning part."""
    part, best = split == "tune", (-1, 9.0, 9.0)
    pick, top, gap = parts(scores, part)
    truth, sure = code(label[part]), code(known[part])
    open_ = (pick != NONE) & ~blocked[part] & (sure == NONE)
    good, bad = open_ & (pick == truth), open_ & (pick != truth)
    for cut in np.linspace(0.3, 0.99, 70):
        for lead in np.linspace(0, 0.95, 96):
            passed = (top >= cut) & (gap >= lead)
            # On a tie, the stricter cut-off wins.
            if not (bad & passed).any():
                best = max(best, ((good & passed).sum(), cut, lead))
    return best[1], best[2]


def ceiling(scores):
    """Coverage of the test at equal error, with the cut-off picked by looking at the answers. Compares models fairly, but no real
    cut-off would do this well."""
    part = split == "test"
    pick, top, gap = parts(scores, part)
    truth = code(label[part])
    open_ = (pick != NONE) & ~blocked[part]
    result = []
    for allowed in (0, 2, 5, 10):
        counts = [0]
        for value in (top, gap):
            for cut in np.unique(value[open_]):
                passed = open_ & (value >= cut)
                if (passed & (pick != truth)).sum() <= allowed:
                    counts.append((passed & (pick == truth)).sum())
        result.append(max(counts))
    return result


def report(name, found, note=""):
    part = split == "test"
    wanted, hard, far = part & (label != "none"), part & (label == "none") & own, part & ~own
    right = (found == label) & wanted
    swapped = (found != label) & (found != "none") & wanted
    print(f"{name:34} {right.sum():3}/{wanted.sum()} {right.sum() / wanted.sum():5.0%}   swapped {swapped.sum():2}   hard {((found != 'none') & hard).sum():2}/{hard.sum()}   "
          f"CLINC {((found != 'none') & far).sum():2}/{far.sum()}   {note}")
    return [f"{normal[i]} -> {found[i]} (is {label[i]})" for i in np.flatnonzero(swapped | ((found != "none") & (hard | far)))]


overlap = {normal[i] for i in np.flatnonzero((split != "test") & own)} & {normal[i] for i in np.flatnonzero((split == "test") & own)}
print("requests in both test and train/tune:", sorted(overlap) or "none")
print("right = simple requests recognised. swapped = wrong simple action. hard, CLINC = should have gone to the model.\n")
wrong, ceilings = {}, {}
wrong["today"] = report("Today's exact phrases", np.array(instant))
wrong["phrases"] = report("+ more exact phrases", known)
wrong["rules"] = report("+ word rules (no model)", ruled)
for name, d in data.items():
    ways = {}
    if "vectors" in d:
        vectors = np.array(d["vectors"])
        ways = {"nearest": nearest(vectors), "trained": trained(vectors)}
    # Models that answer by themselves.
    if "scores" in d:
        ways["own answer"] = np.array(d["scores"])
    for kind, scores in ways.items():
        cut, lead = tune(scores)
        ceilings[f"{name}, {kind}"] = ceiling(scores)
        found = merged(decide(scores, cut, lead))
        wrong[f"{name} {kind}"] = report(f"{name}, {kind}", found, f"cut {cut:.2f} lead {lead:.2f}")
        both = np.where(ruled != "none", ruled, found)
        wrong[f"rules + {name} {kind}"] = report("   with word rules first", both)

print("\nBest possible coverage of the 108 when 0 / 2 / 5 / 10 wrong accepts are allowed:")
for name, found in ceilings.items():
    print(f"  {name:22}", " / ".join(f"{x:3}" for x in found))
print("\nWrong accepts:")
for name, items in wrong.items():
    print(f"  {name}: {len(items)}")
    for item in items[:14]:
        print("     ", item)
print("\nCost on this Mac (release build):")
for name in data:
    if not os.path.exists(f"{work}/{name}-time.json"):
        continue
    d = json.load(open(f"{work}/{name}-time.json"))
    print(f"  {name:11} load {d['loadMs']:7.1f} ms   p50 {d['p50']:.3f} ms   p95 {d['p95']:.3f} ms   memory +{d['memoryMB']:.0f} MB")
part = np.flatnonzero((split == "test") & (label != "none") & (ruled == "none"))
print("\nMissed by word rules:", "; ".join(normal[i] for i in part))
