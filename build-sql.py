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

# ---- 差分版：いま変わった部分だけ（全部は20,000字を超えるので、すでに前のSQLを流した人はこちらを貼る） ----
import re as _re
names = ['kb_buy_land','kb_buy_land_undo','_kb_need_rail','kb_act','kb_act_view','_kb_grow','_kb_fill','_kb_share','_kb_unswallow','_kb_pio','kb_sell','kb_land_mask','_kb_gold','_kb_castle','kb_buy','kb_war_join','kb_war_submit','_kb_d2','_kb_rb','_kb_bn','_kb_ce','_kb_fz','_kb_au','_kb_lg','_kb_wf','_kb_ex','kb_top','kb_world','kb_me','kb_save','kb_invite','kb_accept','kb_decline','kb_war_declare','kb_link','kb_leave','_kb_nn']
chunks = ["set statement_timeout = '15min';", "alter table kb_players add column if not exists last_seen timestamptz;alter table kb_players add column if not exists ex int not null default 0;alter table kb_players add column if not exists spent int not null default 0;alter table kb_players add column if not exists gift int not null default 0;alter table kb_players add column if not exists gift_gold int not null default 0;alter table kb_players add column if not exists bank int not null default 0;alter table kb_players add column if not exists pio int not null default 0;alter table kb_players add column if not exists bought int not null default 0;alter table kb_players add column if not exists wl int not null default 0;"]
chunks.append(_re.search(r"create table if not exists kb_buildings\(.*?\);", m).group(0))
chunks.append(_re.search(r"alter table kb_buildings add column if not exists slot int;.*?alter table kb_land add column if not exists isle bigint;", m, _re.S).group(0))
chunks.append(_re.search(r"create table if not exists kb_log\(.*?\);", m).group(0))
chunks.append(_re.search(r"create table if not exists kb_msgs ?\(.*?\);", m).group(0))
chunks.append(_re.search(r"create table if not exists kb_act ?\(.*?\);", m).group(0))
chunks.append(_re.search(r"create table if not exists kb_landbuys ?\(.*?\);", m).group(0))
chunks.append("alter table kb_landbuys add column if not exists cells int[];alter table kb_land add column if not exists g int;")
chunks.append("drop function if exists _kb_grow(bigint,int);drop function if exists _kb_d2(int,int);drop function if exists kb_save(text,text,int,int,bigint,jsonb,int,int);")
chunks.append("drop function if exists kb_decline(text,text,bigint);drop function if exists kb_invite(text,text,text);drop function if exists kb_accept(text,text,bigint);drop function if exists kb_war_declare(text,text,bigint,text);drop function if exists kb_me(text,text);drop function if exists kb_world();drop function if exists kb_link(text,text);")
for nm in names:
    mm = _re.search(r"create or replace function " + _re.escape(nm) + r"\(.*?(?=;\ncreate|;\ndo |\Z)", m, _re.S)
    assert mm, nm
    if nm == 'kb_top': chunks.append("drop function if exists kb_top(int,text);")
    chunks.append(mm.group(0).rstrip(';\n') + ';')
# 1回だけ：国の領域をすべて作り直す（戦争でできた飛び地を消す）。kb_meta に印を残し、2回目以降は何もしない
chunks.append("create table if not exists kb_meta(k text primary key);")
chunks.append("do $$declare n bigint;begin if not exists(select 1 from kb_meta where k='rebuild2')then delete from kb_cells c using kb_nations k where c.nation_id=k.id and c.i<>k.cap;for n in select id from kb_nations order by id loop perform _kb_rb(n);end loop;insert into kb_meta values('rebuild2');end if;end $$;")
chunks.append(_re.search(r"do \$\$declare r regprocedure;t text;.*", m, _re.S).group(0).strip())
d = '\n'.join(chunks) + '\n'
open('supabase-update.sql', 'w', encoding='utf-8').write(d)
print('update', len(d))
