"""Scores bigger Hugging Face models on the same requests, for compare.py. One candidate per run:

    bigger.py <work> <clinc.json> requests.txt embed   <name> <model folder>          sentence vectors, as they come
    bigger.py <work> <clinc.json> requests.txt tuned   <name> <model folder> <seed>   the whole model fine-tuned on the "train" part
    bigger.py <work> <clinc.json> requests.txt gliclass <name> <folder with tokenizer.json>     only prepares the input of gliclass.swift
"""
import json
import sys
import time

import numpy as np

work, _, _, kind, name, folder = sys.argv[1:7]
base = json.load(open(f"{work}/apple.json"))
normal = base["normal"]
rows = [line.split("\t") for line in open(f"{work}/rows.tsv").read().split("\n")]
split, label, source = (np.array([r[i] for r in rows]) for i in range(3))
assert len(rows) == len(normal)
CLASSES = ["newTab", "nextTab", "previousTab", "scrollDown", "scrollUp", "scrollTop", "scrollBottom", "zoomIn", "zoomOut", "none"]


def save(**found):
    json.dump({"normal": normal, "instant": base["instant"], **found}, open(f"{work}/{name}.json", "w"))


def clock(run):
    """One request at a time, as the app would."""
    some, times = normal[:20] + normal[-300:], []
    for i, text in enumerate(some):
        start = time.perf_counter()
        run(text)
        if i >= 20:
            times.append((time.perf_counter() - start) * 1000)
    json.dump({"loadMs": 0, "p50": float(np.median(times)), "p95": float(np.percentile(times, 95)), "memoryMB": 0}, open(f"{work}/{name}-time.json", "w"))


if kind == "gliclass":
    from tokenizers import Tokenizer

    # Written once, before seeing scores. gliclass.swift runs the model on these tokens.
    OPTIONS = ["open a new empty browser tab", "go to the next tab", "go to the previous tab", "scroll the page down", "scroll the page up", "scroll to the very top of the page",
               "scroll to the very bottom of the page", "zoom in the whole page", "zoom out the whole page", "something else"]
    PROMPT = "Which command does the user want? "
    tokenizer = Tokenizer.from_file(f"{folder}/tokenizer.json")
    tokenizer.no_padding()
    marker, lead = tokenizer.token_to_id("<<LABEL>>"), "".join("<<LABEL>>" + o for o in OPTIONS) + "<<SEP>>" + PROMPT
    ids = [x.ids for x in tokenizer.encode_batch([lead + t for t in normal])]
    assert all(i.count(marker) == len(OPTIONS) for i in ids)
    print("tokens: median", int(np.median([len(i) for i in ids])), "longest", max(map(len, ids)), "limit 128")
    json.dump({"ids": ids, "marker": marker, "options": len(OPTIONS), "normal": normal, "instant": base["instant"]}, open(f"{work}/{name}-ids.json", "w"))
    sys.exit()

import torch
from transformers import AutoModel, AutoTokenizer

device = "mps"
tokenizer = AutoTokenizer.from_pretrained(folder)
encoder = AutoModel.from_pretrained(folder, use_safetensors=True).to(device)


def pooled(texts):
    batch = tokenizer(texts, padding=True, truncation=True, max_length=64, return_tensors="pt").to(encoder.device)
    hidden = encoder(**batch).last_hidden_state
    if "bge" in folder:
        return hidden[:, 0]
    mask = batch["attention_mask"].unsqueeze(-1)
    return (hidden * mask).sum(1) / mask.sum(1)


def over_all(make):
    with torch.no_grad():
        return torch.cat([make(normal[i : i + 256]).float().cpu() for i in range(0, len(normal), 256)]).numpy()


if kind == "embed":
    encoder.eval()
    save(vectors=over_all(pooled).round(5).tolist())
    encoder.to("cpu")
    with torch.no_grad():
        clock(pooled)
else:
    seed = int(sys.argv[7])
    torch.manual_seed(seed)
    pick = np.random.default_rng(seed)
    head = torch.nn.Linear(encoder.config.hidden_size, len(CLASSES)).to(device)
    mine, far = np.flatnonzero((split == "train") & (source == "own")), np.flatnonzero((split == "train") & (source == "clinc"))
    steps = 400
    optimiser = torch.optim.AdamW([{"params": encoder.parameters(), "lr": 5e-5}, {"params": head.parameters(), "lr": 1e-3}], weight_decay=0.01)
    plan = torch.optim.lr_scheduler.LambdaLR(optimiser, lambda s: min((s + 1) / 40, (steps - s) / steps))
    encoder.train()
    for _ in range(steps):
        chosen = np.concatenate([pick.choice(mine, 24), pick.choice(far, 8)])
        wanted = torch.tensor([CLASSES.index(label[i]) for i in chosen], device=device)
        loss = torch.nn.functional.cross_entropy(head(pooled([normal[i] for i in chosen])), wanted, label_smoothing=0.05)
        optimiser.zero_grad()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(encoder.parameters(), 1.0)
        optimiser.step()
        plan.step()
    encoder.eval()
    save(scores=over_all(lambda t: torch.softmax(head(pooled(t)), -1)).round(6).tolist())
print(name, "done")
