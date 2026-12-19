"""Scores what was heard against the captions the editor corrected. Usage: score.py <lab.jsonl with captions> <label=heard.jsonl> …
Counts only clips whose captions are quoted speech lying inside the clip. Per run: words wrong (edit distance over the
caption's words), clips needing no edit, first and last word right; then the same when the best stretch of everything
heard is taken ("all": the limit set by mishearing alone, with the cut points given)."""
import json, re, sys
SPELL = {"dog": "dawg", "little": "lil"}
def norm(t):
    t = t.lower().replace('’', "'")
    t = re.sub(r"[^a-z0-9' ]+", " ", t)
    return [w.strip("'") for w in t.split() if w.strip("'")]
def ed(a, b):
    d = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        p = d[0]; d[0] = i
        for j, y in enumerate(b, 1):
            c = d[j]; d[j] = min(d[j] + 1, d[j - 1] + 1, p + (x != y)); p = c
    return d[-1]
def words(seq, spell): 
    out = [x for w in seq for x in norm(w[3])]
    return [SPELL.get(x, x) for x in out] if spell else out
def truth_rows(path):
    use = {}
    for l in open(path):
        r = json.loads(l); caps = sorted(r['captions'], key=lambda c: c['start'])
        if not caps or not all(c['text'].strip().startswith('"') for c in caps): continue
        if any(c['start'] < -0.05 or c['start'] + c['seconds'] > r['seconds'] + 0.12 for c in caps): continue
        t = norm(' '.join(c['text'] for c in caps))
        if t: use[r['start']] = (r, t)
    return use
def oracle(a, truth):
    best = len(truth); n = len(a)
    for i in range(n + 1):
        for j in range(i, min(n, i + len(truth) + 6) + 1):
            best = min(best, ed(a[i:j], truth))
    return best
if __name__ == '__main__':
    use = truth_rows(sys.argv[1])
    print(len(use), 'clips,', sum(len(t) for _, t in use.values()), 'words')
    for arg in sys.argv[2:]:
        label, path = arg.split('=', 1)
        heard = {}
        for l in open(path):
            if l.strip(): r = json.loads(l); heard[r['start']] = r
        for spell in (False, True):
            errs = total = exact = first = last = n = oerr = quiet = 0
            for start, (r, truth) in use.items():
                h = heard.get(start, {})
                pred = words(h.get('final', []), spell)
                tr = [SPELL.get(x, x) for x in truth] if spell else truth
                errs += ed(pred, tr); total += len(tr); exact += pred == tr; n += 1
                first += bool(pred) and pred[0] == tr[0]; last += bool(pred) and pred[-1] == tr[-1]
                oerr += oracle(words(h.get('all', []), spell), tr)
            print(f"{label + (' +spellings' if spell else ''):34} wrong words {100*errs/total:5.1f}%  no edit {100*exact/n:5.1f}%  first {100*first/n:5.1f}%  last {100*last/n:5.1f}%  | mishearing alone {100*oerr/total:5.1f}%")
