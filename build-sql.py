# supabase-source.sql（読みやすい版）から、1回で貼れる短い supabase-setup.sql を作る
import re
s = open('supabase-source.sql', encoding='utf-8').read()
out = []
for line in s.split('\n'):
    t = line.strip()
    if not t or t.startswith('--'): continue
    out.append(re.sub(r'\s+--.*$', '', t))
m = '\n'.join(out).replace('public.', '')
parts = m.split("'")                       # 奇数番目は文字列なのでそのまま
for i in range(0, len(parts), 2):
    c = parts[i]
    c = re.sub(r'\s*(,|=|\(|\)|;|\+|\*|/|\|\||<|>)\s*', r'\1', c)
    c = re.sub(r'\s+', ' ', c)
    parts[i] = c
m = "'".join(parts)
for a, b in [('_kb_ensure_nation','_kb_en'),('_kb_war_expire','_kb_ex'),('_kb_war_finish','_kb_wf'),('_kb_war_view','_kb_wv'),('_kb_rebalance','_kb_rb'),('_kb_new_nation','_kb_nn'),('_kb_war_tick','_kb_wt'),('_kb_bonus','_kb_bn'),('_kb_auth','_kb_au'),('_kb_prof','_kb_pf'),('_kb_forced','_kb_fz')]:
    m = m.replace(a, b)   # 内部用の関数名は短くする（貼り付け上限のため）
m = m.replace('$$ ', '$$').replace(';create', ';\ncreate').replace(';do ', ';\ndo ')
open('supabase-setup.sql', 'w', encoding='utf-8').write(m + '\n')
print(len(m))
