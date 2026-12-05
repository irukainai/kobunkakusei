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
m = m.replace('$$ ', '$$').replace(';create', ';\ncreate').replace(';do ', ';\ndo ')
open('supabase-setup.sql', 'w', encoding='utf-8').write(m + '\n')
print(len(m))
