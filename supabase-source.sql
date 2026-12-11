-- 古文単語 御前問答：ランキング用の設定（政経と同じ Supabase に追加する）
-- Supabase の SQL Editor に丸ごと貼って Run するだけ。政経のテーブルには触りません（名前はすべて kb_ で始まります）。
-- 何度実行しても大丈夫です。

create table if not exists public.kb_players (
  id            text primary key,              -- 名前から作った識別子（クライアントで計算）
  name          text   not null,
  ph            text   not null,               -- 合言葉のハッシュ（外には出さない）
  rank          int    not null default 0,
  correct_total int    not null default 0,
  score         bigint not null default 0,     -- rank * 1000000 + 総正解数
  rank_at       bigint not null default 0,     -- その位に着いた時刻(ms)。同点のとき早い方が上
  data          jsonb  not null default '{}'::jsonb,  -- ★・スロット・出会った貴族
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  nation_id     bigint,
  solved        int not null default 0,      -- 正解した総数（貴族戦・練習・戦争すべて）
  mastered      int not null default 0,      -- 定着している単語の数
  best_rank     int not null default 0       -- いままでに退けた貴族の数の最高（打ち首で下がらない）
);

-- 表を直接読み書きされないようにする（ポリシーを作らない＝anon は何もできない）
alter table public.kb_players add column if not exists last_seen timestamptz;
alter table public.kb_players add column if not exists ex int not null default 0;   -- 問題演習をクリアした貴族の数（1つにつき5マス）   -- 最後にアプリを開いていた時刻（オンライン表示用）

-- プレイヤーの記録をまとめて返す
create or replace function public._kb_prof(r public.kb_players) returns jsonb
language sql immutable as $$
  select jsonb_build_object('name',r.name,'rank',r.rank,'bestRank',r.best_rank,'correctTotal',r.correct_total,'rankAt',r.rank_at) || r.data;
$$;

-- ログイン（なければ登録）。status: created / ok / bad
create or replace function public.kb_login(
  p_id text, p_name text, p_ph text, p_rank int, p_rank_at bigint, p_data jsonb
) returns jsonb
language plpgsql as $$
declare r public.kb_players; k int := least(greatest(coalesce(p_rank,0),0),99);
begin
  if p_id !~ '^p[0-9a-f]{32}$' or p_ph !~ '^[0-9a-f]{64}$' or char_length(coalesce(p_name,'')) not between 1 and 12 then return '{"status":"bad"}'; end if;
  select * into r from kb_players where id = p_id;
  if found then
    if r.ph <> p_ph then return '{"status":"bad"}'; end if;
    return _kb_prof(r) || '{"status":"ok"}';
  end if;
  insert into kb_players(id,name,ph,rank,best_rank,score,rank_at,data)
  values (p_id, p_name, p_ph, k, k, k*1000000,
          coalesce(p_rank_at,0), case when pg_column_size(p_data) < 100000 then coalesce(p_data,'{}'::jsonb) else '{}'::jsonb end)
  returning * into r;
  return _kb_prof(r) || '{"status":"created"}';
end $$;

-- 自動ログイン用：合言葉が合えば記録を返す
create or replace function public.kb_get(p_id text, p_ph text) returns jsonb
language sql as $$
  select _kb_prof(r) from kb_players r where id = p_id and ph = p_ph;
$$;

-- ====================================================================
--  天下取り（地図・同盟・戦争）
-- ====================================================================
-- 地図は 横760×縦291 のマス目（世界地図のかたち。worldmap-1 で作る）。マス番号 i = y*760 + x。（最初の陸地は、もとの 190×126 の地図）

create table if not exists public.kb_land (i int primary key);     -- 陸地のマス

create table if not exists public.kb_nations (
  id bigserial primary key, name text not null, cap int, delta int not null default 0,
  created_at timestamptz not null default now()
);
create table if not exists public.kb_cells (
  i int primary key references public.kb_land(i),
  nation_id bigint not null references public.kb_nations(id) on delete cascade
);
create index if not exists kb_cells_nation on public.kb_cells(nation_id);
create table if not exists public.kb_invites (
  id bigserial primary key,
  from_nation bigint not null references public.kb_nations(id) on delete cascade,
  from_pname text not null,
  to_id text not null references public.kb_players(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (from_nation, to_id)
);
create table if not exists public.kb_wars (
  id bigserial primary key,
  mode text not null,                    -- live（リアルタイム）/ async（非同期）
  att_nation bigint not null, def_nation bigint not null,
  att_name text not null, def_name text not null,
  att_player text not null, att_pname text not null, def_player text, def_pname text,
  seed int not null, pool_max int not null default 0,
  status text not null,                  -- lobby / att_play / open / live / done / cancelled / expired
  cur int not null default 0, q_start timestamptz,
  pa int not null default 0, pb int not null default 0,
  ans jsonb not null default '[]'::jsonb,
  winner text, loot int not null default 0,
  created_at timestamptz not null default now(), finished_at timestamptz
);
-- （地図・領地計算の一回限りの移行は、適用済みのため外した）
insert into public.kb_land(i)
select y*190 + x from generate_series(0,189) x, generate_series(0,125) y
 where power((x-94.5)/85.0,2) + power((y-62.5)/55.0,2) + 0.12*sin(x*0.174) + 0.12*cos(y*0.22) + 0.08*sin((x+y)*0.142) < 1.0
on conflict do nothing;

create table if not exists public.kb_log (          -- お知らせの履歴（k: t=通知する, l=記録のみ）
  id bigserial primary key, to_id text not null references public.kb_players(id) on delete cascade,
  k text not null, txt text not null, created_at timestamptz not null default now()
);
create table if not exists public.kb_landbuys (id bigserial primary key, buyer text not null references public.kb_players(id) on delete cascade, bnation bigint, snation bigint, sname text, n int not null, cost int not null, paid jsonb not null default '{}', created_at timestamptz not null default now(), undone boolean not null default false, cells int[]);   -- 他の国の領地の買い取り（10分以内なら取り消せる）
create table if not exists public.kb_act (player text not null references public.kb_players(id) on delete cascade, day date not null, cat text not null, sec int not null default 0, primary key (player, day, cat));   -- プレイヤーごと・日ごとの、アプリで過ごした時間（問題・復習・戦闘・待機・その他）
create table if not exists public.kb_msgs (id bigserial primary key, to_id text not null references public.kb_players(id) on delete cascade, title text not null, body text not null, created_at timestamptz not null default now());   -- 運営からの個別のメッセージ（消えない）

-- ショップで買った建物（城・船場）。持ち主の国に置かれる
alter table public.kb_players add column if not exists spent int not null default 0;   -- ショップで使った資金
alter table public.kb_players add column if not exists gift int not null default 0;    -- 特別に贈られた領土（マス）
alter table public.kb_players add column if not exists gift_gold int not null default 0; -- 特別に贈られた資金（両）
alter table public.kb_players add column if not exists wl int not null default 0; -- 戦争に勝って得た領地（戦ったプレイヤーの取り分）
alter table public.kb_players add column if not exists bank int not null default 0;  -- 売った船場・気球のりばが、それまでに稼いだ資金
alter table public.kb_players add column if not exists pio int not null default 0;
alter table public.kb_players add column if not exists bought int not null default 0;   -- ショップで買った土地（マス）   -- 売った開拓使が、それまでに広げたマス
create table if not exists public.kb_buildings (
  id bigserial primary key, owner text not null references public.kb_players(id) on delete cascade,
  kind text not null, built_at timestamptz not null default now()
);
-- 海上鉄道：つないだ島の番号（slot）と、線路の両端のマス（ra=自国側, rb=島側）
alter table public.kb_buildings add column if not exists slot int;
alter table public.kb_buildings add column if not exists ra int;
alter table public.kb_buildings add column if not exists rb int;
-- 海上鉄道で現れる島（本土の東西南北と四隅の沖、8か所）。本土の半分ほどの大きさ
-- （海上鉄道の島はなくなった。worldmap-1 で島・鉄道を消し、代金を返した）
create table if not exists public.kb_isles (id int primary key, c int not null, cells int[] not null);
alter table public.kb_isles add column if not exists ox int;
alter table public.kb_isles add column if not exists oy int;
alter table public.kb_isles enable row level security;
alter table public.kb_wars add column if not exists lost int;   -- 負けた国が失ったマス（城があると10%。null なら loot と同じ）
alter table public.kb_nations add column if not exists ex int[] not null default '{}';   -- 飛び地の起点（まわりを囲まれて広がれないときにできる）
alter table public.kb_land add column if not exists isle bigint;   -- 海上鉄道で現れた島なら、その鉄道（建物）の番号（島はなくなった）
alter table public.kb_land add column if not exists g int;   -- そのマスがある陸地（大陸・島）の広さ。新しい国は広い大陸にだけ置く

-- ---------- 内部の道具（外からは呼べない） ----------
-- そのプレイヤーが持つ領地（マス）：正解100問ごとに10マス＋貴族を退けた分＋問題演習1つにつき5マス
-- 開拓使が広げたマス（いまある開拓使の分＋売った開拓使の分）
create or replace function public._kb_pio(p public.kb_players) returns int
language sql stable as $$ select p.pio + coalesce((select sum(floor(extract(epoch from now() - b.built_at) / 600))::int from kb_buildings b where b.owner = p.id and b.kind = 'pioneer'), 0); $$;
create or replace function public._kb_ce(p public.kb_players) returns int
language sql stable as $$ select 10 + p.solved / 10 + _kb_bonus(p.best_rank) + p.ex * 5 + p.gift + _kb_pio(p) + p.bought + p.wl; $$;

-- 国の実際の面積（戦果を含む）のうち、その人の取り分：個人の領地の割合で分ける。ランキングと地図の数が合うように
create or replace function public._kb_share(p public.kb_players) returns int
language sql stable as $$
  select case when p.nation_id is null then _kb_ce(p) else coalesce((
    select case when w > 0 then round(cnt::numeric * _kb_ce(p) / w)::int else 0 end
      from (select (select count(*) from kb_cells c where c.nation_id = p.nation_id) cnt,
                   (select sum(_kb_ce(q)) from kb_players q where q.nation_id = p.nation_id) w) x), 0) end;
$$;

-- いま使える資金：狩りで得た資金（端末から届く累計）＋船場の稼ぎ（5分ごとに1両）−ショップで使った分
create or replace function public._kb_gold(p public.kb_players) returns int
language sql stable as $$
  select greatest(0, case when p.data->'hunt'->>'gold' ~ '^[0-9]{1,9}$' then (p.data->'hunt'->>'gold')::int else 0 end
       + coalesce((select sum(floor(extract(epoch from now() - b.built_at) / 300))::int from kb_buildings b where b.owner = p.id and b.kind in ('port', 'balloon')), 0)
       + p.gift_gold + p.bank - p.spent);
$$;

-- 国に城があれば、戦争で最初から1点（何個あっても1点）
create or replace function public._kb_castle(n bigint) returns int
language sql stable as $$
  select case when exists (select 1 from kb_buildings b join kb_players q on q.id = b.owner where q.nation_id = n and b.kind = 'castle') then 1 else 0 end;
$$;

-- 首都 b からマス a までの「ゆがんだ距離」。座標そのものをなめらかにゆがめ（ドメインワープ）、方角でも伸び縮みさせて、
-- 国境がまっすぐにならず、穴もあかない自然な形に広がるようにする（マスごとのばらつきは入れない）
create or replace function public._kb_d2(a int, b int) returns float
language sql immutable as $$
  select (dx^2 + dy^2) / power(1 + 0.25*sin(3*atan2(dy,dx) + b%89*0.1) + 0.12*sin(5*atan2(dy,dx) + b%53*0.2), 2)
    from (select y0 + f * (3.6*sin(x*0.12 + y*0.05 + b%41*0.37) + 1.2*sin((x-y)*0.27 + b%19*0.6)) as dy,
                 x0 + f * (3.6*sin(y*0.13 - x*0.04 + b%37*0.41) + 1.2*sin((x+y)*0.29 + b%23*0.5)) as dx
            from (select y, x, y - b/760 as y0, x - b%760 as x0, least(1.0, sqrt((y - b/760)^2 + (x - b%760)^2) / 14) as f
                    from (select (a/760)::float as y, (a%760)::float as x) p) q) t;
$$;

-- 貴族を退けた数 r に対する領土ボーナス：最終3人（21〜23人目）は300マスずつ、ほかは50マスずつ
create or replace function public._kb_bonus(r int) returns int
language sql immutable as $$
  select 20 * least(greatest(r,0), 7) + 30 * greatest(0, least(r,14) - 7) + 40 * greatest(0, least(r,17) - 14)
       + 50 * greatest(0, least(r,20) - 17) + 300 * greatest(0, least(r,23) - 20);
$$;

-- 戦争で領地が5マス未満になった国は、ほかの国の配下にならなければならない
create or replace function public._kb_forced(n bigint) returns boolean
language sql as $$
  select delta < 0 and (select count(*) from kb_cells where nation_id = n) < 5 from kb_nations where id = n;
$$;

create or replace function public._kb_lg(a bigint, b bigint, who text, k text, t text) returns void
language sql as $$ insert into kb_log(to_id,k,txt) select id,k,t from kb_players where nation_id in (a,b) or id = who; $$;

create or replace function public._kb_auth(p_id text, p_ph text) returns public.kb_players
language plpgsql as $$
declare r public.kb_players;
begin
  select * into r from kb_players where id = p_id and ph = p_ph;
  if not found then raise exception 'auth'; end if;
  if r.last_seen is null or r.last_seen < now() - interval '1 minute' then update kb_players set last_seen = now() where id = p_id; end if;
  return r;
end $$;

-- 国を lim マスまで広げる。①海上鉄道の島 ②首都に近い本土 ③飛び地のまわり の順。
-- まわりを他国に囲まれてどこにも広がれないときは、空いた陸地（ほかの国からいちばん離れたところ）に飛び地をつくる
create or replace function public._kb_grow(n bigint, lim int, p_isl boolean default true) returns int
language plpgsql as $$
declare k int; v_cap int; v_ex int[]; v_c int;
begin
  select cap, ex into v_cap, v_ex from kb_nations where id = n;
  for pass in case when p_isl then 1 else 2 end..3 loop
    -- となりの空いたマスのうち、近いほうから4分の1ずつ（全部を一度に広げると、ひし形に角張る）
    with cand as (
      select t.i, case when rl.rb is not null then _kb_d2(t.i, rl.rb) else least(z.dc, z.de) end as cost
        from (select distinct m.i + o.d as i from kb_cells m cross join (values (-760), (760), (-1), (1)) o(d)
               where m.nation_id = n and (o.d in (-760, 760) or (m.i + o.d) / 760 = m.i / 760)
              union select b.rb from kb_buildings b join kb_players q on q.id = b.owner where q.nation_id = n and b.kind = 'rail' and b.rb is not null) t
        join kb_land l on l.i = t.i
        left join kb_buildings rl on rl.id = l.isle
        cross join lateral (select _kb_d2(t.i, v_cap) as dc, coalesce((select min(_kb_d2(t.i, e)) from unnest(v_ex) e), 1e18) as de) z
       where not exists (select 1 from kb_cells c where c.i = t.i)
         and case pass when 1 then rl.rb is not null when 2 then rl.rb is null and z.dc <= z.de else rl.rb is null and z.dc > z.de end)
    insert into kb_cells(i, nation_id)
    select i, n from cand order by cost, i limit (select greatest(1, least(lim, count(*) / 4)) from cand);
    get diagnostics k = row_count;
    if k > 0 then return k; end if;
  end loop;
  -- 海に島を置ける場所が残っていれば、飛び地はつくらない（海上鉄道を買って島へ広げる）
  if exists (select 1 from kb_isles s where not exists (select 1 from kb_buildings b where b.slot = s.id)) then return 0; end if;
  select f.i into v_c from (select l.i from kb_land l where l.i >= 0 and l.i < 221160 and l.isle is null
                             and not exists (select 1 from kb_cells z where z.i = l.i) order by random() limit 150) f
   order by (select min((f.i / 760 - z.cap / 760)^2 + (f.i % 760 - z.cap % 760)^2) from kb_nations z where z.cap is not null and z.id <> n) desc nulls first limit 1;
  if v_c is null then return 0; end if;
  insert into kb_cells(i, nation_id) values (v_c, n);
  update kb_nations set ex = array_append(ex, v_c) where id = n;
  perform _kb_lg(n, null, null, 't', '🏝 ' || coalesce((select name from kb_nations where id = n), '国') || 'は、まわりを囲まれて広がれないため、離れた空き地に飛び地ができました');
  return 1;
end $$;

-- 土地が埋まって広がれない（面積が目標に届かない）のに、海に島を置ける場所があるなら、海上鉄道を買わなければならない
create or replace function public._kb_need_rail(n bigint) returns boolean
language sql stable as $$
  select coalesce((select sum(_kb_ce(q)) from kb_players q where q.nation_id = n), 0) + (select delta from kb_nations where id = n)
           > (select count(*) from kb_cells where nation_id = n)
     and exists (select 1 from kb_players q where q.nation_id = n)
     and exists (select 1 from kb_isles s where not exists (select 1 from kb_buildings b where b.slot = s.id))
     -- まだ広げている途中（となりに空いた土地がある）なら、鉄道はいらない
     and not exists (select 1 from kb_cells m cross join (values (-760), (760), (-1), (1)) o(d)
                       join kb_land l on l.i = m.i + o.d
                      where m.nation_id = n and (o.d in (-760, 760) or (m.i + o.d) / 760 = m.i / 760)
                        and not exists (select 1 from kb_cells c where c.i = l.i));
$$;

-- 国の中の空いた穴（海にも、ほかの国にも接していない空き地）を埋め、同じ数だけ首都から遠いマスをけずる
create or replace function public._kb_fill(n bigint) returns int
language plpgsql as $$
declare k int; v_cap int;
begin
  select cap into v_cap from kb_nations where id = n;
  with recursive o(i) as (
    select l.i from kb_land l where l.i >= 0 and l.i < 221160 and not exists (select 1 from kb_cells c where c.i = l.i)
       and exists (select 1 from (values (-760), (760), (-1), (1)) d(d)
                     left join kb_land q on q.i = l.i + d.d and q.i < 221160
                     left join kb_cells c on c.i = l.i + d.d
                    where not (d.d in (-760, 760) or (l.i + d.d) / 760 = l.i / 760) or q.i is null or c.nation_id <> n)
    union
    select l.i from o cross join (values (-760), (760), (-1), (1)) d(d)
      join kb_land l on l.i = o.i + d.d
     where (d.d in (-760, 760) or (o.i + d.d) / 760 = o.i / 760) and l.i < 221160
       and not exists (select 1 from kb_cells c where c.i = l.i))
  -- 外とつながらない空き地は、まわりがすべてこの国なので、穴として埋める
  insert into kb_cells(i, nation_id)
  select h.i, n from (select l.i from kb_land l where l.i >= 0 and l.i < 221160 and not exists (select 1 from kb_cells c where c.i = l.i)
                      except select o.i from o) h;
  get diagnostics k = row_count;
  if k > 0 then
    delete from kb_cells where i in (
      select i from kb_cells where nation_id = n and i <> v_cap and i < 221160 order by _kb_d2(i, v_cap) desc, i desc limit k);
  end if;
  return k;
end $$;

-- 国の面積を目標に合わせる（目標 = 仲間ごとの「正解100問につき1マス + 貴族撃破ボーナス」の合計 + 戦果）
create or replace function public._kb_rebalance(n bigint) returns void
language plpgsql as $$
declare v_cap int; v_delta int; w int; tgt int; cur int; k int; dl timestamptz;
begin
  -- 1回の通信で広げるのは合わせて約0.5秒まで（通信は3秒で打ち切られるため。残りは次に開いたときに続きを広げる）
  dl := nullif(current_setting('kb.dl', true), '')::timestamptz;
  if dl is null then
    dl := clock_timestamp() + interval '500 milliseconds';
    perform set_config('kb.dl', dl::text, true);
  end if;
  select cap, delta into v_cap, v_delta from kb_nations where id = n for update;
  if not found then return; end if;
  -- 国の名前は「リーダー（個人の領地がいちばん多い人）の名前＋の国」にそろえる
  update kb_nations set name = x.nm from (select q.name || 'の国' nm from kb_players q where q.nation_id = n order by _kb_ce(q) desc, q.name limit 1) x
   where id = n and name is distinct from x.nm;
  select coalesce(sum(_kb_ce(kb_players)),0) into w from kb_players where nation_id = n;
  tgt := greatest(1, w + v_delta);
  select count(*) into cur from kb_cells where nation_id = n;
  if cur > tgt then
    delete from kb_cells where i in (
      select i from kb_cells where nation_id = n and i <> v_cap order by _kb_d2(i, v_cap) desc, i desc limit cur - tgt);
    update kb_nations set ex = array(select e from unnest(ex) e where exists (select 1 from kb_cells c where c.i = e and c.nation_id = n)) where id = n and ex <> '{}';
  elsif cur < tgt then
    -- 時間の許すかぎり広げる（残りは次の通信で）。国の中の穴は、まわりから広げるときに先に埋まる
    k := 0;
    while cur < tgt and clock_timestamp() < dl loop
      w := _kb_grow(n, least(tgt - cur, greatest(1, cur / 5)));
      exit when w = 0;
      cur := cur + w; k := k + w;
    end loop;
    -- 広がったときだけ、となりの国を囲んでいないか調べる
    if k > 0 then perform _kb_unswallow(n); end if;
  end if;
end $$;

-- 国 n が広がって、となりの国を囲んでしまったら（空き地に接しておらず、陸のとなりが n だけ）、その国を空いた土地へ引っ越させる
create or replace function public._kb_unswallow(n bigint) returns void
language plpgsql as $$
declare m bigint; c int; nm text; moved boolean := false; dl0 text;
begin
  for m in
    select distinct o.nation_id from kb_cells a cross join (values (-760), (760), (-1), (1)) d(d)
      join kb_cells o on o.i = a.i + d.d
     where a.nation_id = n and a.i < 221160 and o.nation_id <> n and (d.d in (-760, 760) or (a.i + d.d) / 760 = a.i / 760)
  loop
    -- 引っ越しさせるのは小さな国だけ（大きな国は、海と1つの国にしか接していなくても動かさない）
    if (select count(*) from kb_cells where nation_id = m) <= 200 and not exists (
      select 1 from kb_cells x cross join (values (-760), (760), (-1), (1)) d(d)
        join kb_land l on l.i = x.i + d.d
        left join kb_cells y on y.i = l.i
       where x.nation_id = m and x.i < 221160 and l.i >= 0 and l.i < 221160 and (d.d in (-760, 760) or (x.i + d.d) / 760 = x.i / 760)
         and (y.i is null or y.nation_id not in (n, m))) then
      -- 空いた陸地のうち、ほかの国からいちばん離れたところ
      select f.i into c from (select l.i from kb_land l where l.i >= 0 and l.i < 221160 and l.isle is null and coalesce(l.g, 99999) >= 2000
                                 and not exists (select 1 from kb_cells z where z.i = l.i) order by random() limit 300) f
       order by (select min((f.i / 760 - z.cap / 760)^2 + (f.i % 760 - z.cap % 760)^2) from kb_nations z where z.cap is not null and z.id <> m) desc nulls first limit 1;   -- ほかの国の首都からいちばん遠いところ
      if c is null then continue; end if;
      delete from kb_cells where nation_id = m and i < 221160;
      insert into kb_cells(i, nation_id) values (c, m);
      update kb_nations set cap = c where id = m returning name into nm;
      perform _kb_lg(m, null, null, 't', '🏕 ' || coalesce(nm, '国') || 'は、まわりの国に囲まれたため、新しい土地へ移りました');
      -- 引っ越した国は、時間の制限なしにすぐ元の広さまで広げる（1マスのままだと、また囲まれてしまう）
      dl0 := current_setting('kb.dl', true);
      perform set_config('kb.dl', 'infinity', true);
      perform _kb_rebalance(m);
      perform set_config('kb.dl', coalesce(dl0, ''), true);
      moved := true;
    end if;
  end loop;
  -- 引っ越した国のあとの穴は、まわりの国が広がるときに埋まる
end $$;

-- 新しい国を作る（首都は、ほかの首都から遠い空きマス）
create or replace function public._kb_new_nation(p_name text) returns bigint
language plpgsql as $$
declare v_cap int; nid bigint;
begin
  -- 空いた陸地から400マスを無作為に選び、その中でほかの首都からいちばん遠いマスを首都にする（全マスを調べると時間切れになる）
  select l.i into v_cap from (select i from kb_land l0 where l0.i >= 0 and l0.isle is null and coalesce(l0.g, 99999) >= 2000 and not exists (select 1 from kb_cells c where c.i = l0.i) order by random() limit 400) l
   order by (select coalesce(min((l.i / 760 - n2.cap / 760)^2 + (l.i % 760 - n2.cap % 760)^2), 99999) from kb_nations n2 where n2.cap is not null) desc
   limit 1;
  if v_cap is null then raise exception 'map full'; end if;
  insert into kb_nations(name, cap) values (p_name, v_cap) returning id into nid;
  insert into kb_cells(i, nation_id) values (v_cap, nid);
  return nid;
end $$;

create or replace function public._kb_ensure_nation(p_id text) returns bigint
language plpgsql as $$
declare r kb_players; nid bigint;
begin
  select * into r from kb_players where id = p_id;
  if not found then return null; end if;
  if r.nation_id is not null and exists (select 1 from kb_nations where id = r.nation_id) then return r.nation_id; end if;
  nid := _kb_new_nation(r.name || 'の国');
  update kb_players set nation_id = nid where id = p_id;
  perform _kb_rebalance(nid);
  return nid;
end $$;

-- 戦争を終わらせて、勝った国が負けた国の領域の30%を得る。負けた国に城があれば負けた国が失うのは10%、鉄柵があれば5%だけ。勝った国に鉄柵があれば、奪う領域も失う領域も10%ずつ増える
create or replace function public._kb_war_finish(p_war bigint) returns void
language plpgsql as $$
declare w kb_wars; wn bigint; ln bigint; wc int; lc int; cnt int; n int := 0; m int := 0; win text; wf boolean; fp text;
begin
  select * into w from kb_wars where id = p_war for update;
  if not found or w.status in ('done','cancelled') then return; end if;
  win := case when w.pa > w.pb then 'att' when w.pb > w.pa then 'def' else 'draw' end;
  if win <> 'draw' then
    wn := case when win = 'att' then w.att_nation else w.def_nation end;
    ln := case when win = 'att' then w.def_nation else w.att_nation end;
    select cap into wc from kb_nations where id = wn;
    select cap, (select count(*) from kb_cells where nation_id = ln) into lc, cnt from kb_nations where id = ln;
    if wc is not null and lc is not null then
      -- 勝った国に鉄柵があれば、さらに10%多く奪い（40%）、負けた国も10%多く失う
      -- 負けた国が失う割合：守りなし30%・城10%・鉄柵5%（どちらもあれば鉄柵）。勝った国の鉄柵で、それぞれ +10%
      wf := exists (select 1 from kb_buildings b join kb_players q on q.id = b.owner where q.nation_id = wn and b.kind = 'fence');
      n := least(greatest(floor(cnt * (case when wf then 0.40 else 0.30 end))::int, case when cnt > 1 then 1 else 0 end), cnt - 1);
      m := least(greatest(floor(cnt * ((case when exists (select 1 from kb_buildings b join kb_players q on q.id = b.owner where q.nation_id = ln and b.kind = 'fence') then 0.05
                                            when _kb_castle(ln) = 1 then 0.10 else 0.30 end) + case when wf then 0.10 else 0 end))::int,
                          case when cnt > 1 then 1 else 0 end), cnt - 1);
      if n > 0 then
        -- マスを直接移さず、面積だけを動かす（負けた国は外側から縮み、勝った国は自国のまわりに広がる。飛び地ができない）
        -- 得た領地は、戦ったプレイヤーの取り分にする（同盟でも、ほかのメンバーには分けない）
        fp := case when win = 'att' then w.att_player else w.def_player end;
        if fp is not null and exists (select 1 from kb_players where id = fp and nation_id = wn) then
          update kb_players set wl = wl + n where id = fp;
        else
          update kb_nations set delta = delta + n where id = wn;
        end if;
        update kb_nations set delta = delta - m where id = ln;
        perform _kb_rebalance(wn); perform _kb_rebalance(ln);
      end if;
    end if;
  end if;
  perform _kb_lg(w.att_nation, w.def_nation, null, 't', '戦争の結果：'||w.att_name||' 対 '||w.def_name||'　'||case win when 'att' then w.att_name||'の勝ち' when 'def' then w.def_name||'の勝ち' else '引き分け' end||case when n>0 then '（'||case when m<>n then '勝った国+'||n||'マス・負けた国−'||m||'マス（守り）' else n||'マス移動' end||'）' else '' end||case when w.pb<0 then '（不戦）' else '' end);
  update kb_wars set status = 'done', winner = win, loot = n, lost = m, finished_at = now() where id = p_war;
end $$;

-- 古い戦争の後始末
create or replace function public._kb_war_expire() returns void
language plpgsql as $$
begin
  delete from kb_log where created_at < now() - interval '7 days';
  update kb_wars set status = 'cancelled' where (status = 'lobby' and created_at < now() - interval '3 minutes')
                                              or (status = 'att_play' and created_at < now() - interval '10 minutes');
  update kb_wars set pb = -1 where status = 'open' and created_at < now() - interval '24 hours';   -- 24時間以内に応じなければ不戦敗
  perform _kb_war_finish(id) from kb_wars where status = 'open' and pb < 0;
  perform _kb_war_finish(id) from kb_wars where status = 'live' and q_start < now() - interval '10 minutes';
end $$;

-- リアルタイム戦：時間切れなら次の問題へ、終わっていれば決着
create or replace function public._kb_war_tick(p_war bigint) returns void
language plpgsql as $$
declare w kb_wars;
begin
  select * into w from kb_wars where id = p_war for update;
  if not found or w.status <> 'live' then return; end if;
  if w.cur < 10 and w.pa < 6 and w.pb < 6 and clock_timestamp() > w.q_start + interval '12 seconds' then
    update kb_wars set cur = cur + 1, q_start = clock_timestamp() + interval '1.5 seconds' where id = p_war;
    select * into w from kb_wars where id = p_war;
  end if;
  if w.cur >= 10 or w.pa >= 6 or w.pb >= 6 then perform _kb_war_finish(p_war); end if;
end $$;

create or replace function public._kb_war_view(p public.kb_players, p_war bigint) returns jsonb
language sql as $$
  select to_jsonb(w) - 'att_player' - 'def_player' - 'finished_at' - 'q_start'
         || jsonb_build_object('side', case when p.id = w.att_player then 'a' when p.id = w.def_player then 'b'
                 when p.nation_id = w.att_nation then 'ta' when p.nation_id = w.def_nation then 'tb' end,
              'ms_to_start', round(extract(epoch from (w.q_start - clock_timestamp())) * 1000)::int)
    from kb_wars w where w.id = p_war;
$$;

-- ---------- 記録の保存（単語数も受け取り、国の面積を更新） ----------
create or replace function public.kb_save(
  p_id text, p_ph text, p_rank int, p_correct int, p_rank_at bigint, p_data jsonb, p_solved int default 0, p_best int default 0, p_ex int default 0
) returns boolean
language plpgsql as $$
declare rk int := greatest(0, least(coalesce(p_rank,0), 99));
        ct int := greatest(0, least(coalesce(p_correct,0), 999999));
        sv int := greatest(0, least(coalesce(p_solved,0), 1000000));
        bt int := greatest(0, least(coalesce(p_best,0), 99));
        xc int := greatest(0, least(coalesce(p_ex,0), 20));
begin
  if pg_column_size(p_data) > 100000 then return false; end if;
  update kb_players
     set rank = rk, correct_total = ct, score = rk::bigint*1000000 + ct, solved = greatest(solved, sv),
         best_rank = greatest(best_rank, rk, bt), ex = greatest(ex, xc), mastered = coalesce((p_data->>'mastered')::int, mastered),
         rank_at = coalesce(p_rank_at, rank_at), data = coalesce(p_data,'{}'::jsonb), updated_at = now()
   where id = p_id and ph = p_ph;
  if not found then return false; end if;
  perform _kb_rebalance(_kb_ensure_nation(p_id));
  return true;
end $$;

-- 国から脱退（自分ひとりの新しい国になる。戦争中の国は抜けられない）
create or replace function public.kb_leave(p_id text, p_ph text) returns text
language plpgsql as $$
declare p kb_players; old bigint;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  old := _kb_ensure_nation(p_id);
  if (select count(*) from kb_players where nation_id = old) < 2 then return 'alone'; end if;
  if exists (select 1 from kb_wars where (att_nation = old or def_nation = old) and status in ('lobby','att_play','open','live')) then return 'war'; end if;
  update kb_players set nation_id = null where id = p_id;
  perform _kb_ensure_nation(p_id);
  perform _kb_rebalance(old);
  perform _kb_lg(old, null, null, 't', p.name||'さんが同盟を抜けた');
  perform _kb_lg(null, null, p_id, 'l', '「'||(select name from kb_nations where id = old)||'」を抜けて、自分の国をつくった');
  return 'ok';
end $$;

-- アカウント削除
create or replace function public.kb_delete(p_id text, p_ph text) returns boolean
language plpgsql as $$
declare nid bigint;
begin
  select nation_id into nid from kb_players where id = p_id and ph = p_ph;
  delete from kb_players where id = p_id and ph = p_ph;
  if not found then return false; end if;
  if nid is not null then
    if exists (select 1 from kb_players where nation_id = nid) then perform _kb_rebalance(nid);
    else delete from kb_nations where id = nid; end if;
  end if;
  return true;
end $$;

-- ランキング（上位）。合言葉などは返さない
drop function if exists public.kb_top(int, text);
create or replace function public.kb_top(p_limit int default 50, p_sort text default 'rank')
returns table(id text, name text, rank int, correct_total int, score bigint, rank_at bigint, solved int, best_rank int, mastered int, cells int, ago int, ta int)
language sql stable as $$
  select id, name, rank, correct_total, score, rank_at, solved, best_rank, mastered, _kb_share(kb_players), extract(epoch from now() - last_seen)::int,
         case when data->>'tabest' ~ '^[0-9]{1,4}$' then (data->>'tabest')::int else 0 end
    from kb_players
   where p_sort <> 'ta' or data->>'tabest' ~ '^0*[1-9][0-9]{0,3}$'
   order by case p_sort when 'cells' then _kb_share(kb_players) when 'solved' then solved when 'mastered' then mastered
                        when 'ta' then case when data->>'tabest' ~ '^[0-9]{1,4}$' then (data->>'tabest')::int else 0 end else 0 end desc, score desc, rank_at
   limit greatest(1, least(coalesce(p_limit,50), 100));
$$;

-- ---------- 地図 ----------
create or replace function public.kb_land_mask() returns text
language sql stable as $$
  select string_agg((l.i is not null)::int::text, '' order by g.i)
    from generate_series(0, greatest(23939, (select max(i) from kb_land))) g(i) left join kb_land l on l.i = g.i;
$$;

create or replace function public.kb_world() returns jsonb
language sql stable as $$
  select jsonb_build_object(
    'nations', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'name', n.name, 'cap', n.cap,
        'cells', (select count(*) from kb_cells c where c.nation_id = n.id),
        'solved', (select coalesce(sum(p.solved),0) from kb_players p where p.nation_id = n.id),
        'members', (select coalesce(jsonb_agg(jsonb_build_object('n', p.name, 'c', _kb_share(p), 'a', extract(epoch from now() - p.last_seen)::int) order by p.name), '[]'::jsonb) from kb_players p where p.nation_id = n.id)
      ) order by n.id) from kb_nations n), '[]'::jsonb),
    'cells', coalesce((select jsonb_agg(jsonb_build_array(c.i, c.nation_id)) from kb_cells c), '[]'::jsonb),
    -- 建物：[国, 持ち主の名前, 種類, 建ててからの秒数, 番号]
    'bld', coalesce((select jsonb_agg(jsonb_build_array(q.nation_id, q.name, b.kind, extract(epoch from now() - b.built_at)::int, b.id, b.ra, b.rb, b.slot) order by b.id)
             from kb_buildings b join kb_players q on q.id = b.owner where q.nation_id is not null), '[]'::jsonb),
    'lm', (select count(*) from kb_land where i >= 0),
    -- 最近の戦争（すべての国。ログに出す）
    'wars', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'att_nation', w.att_nation, 'def_nation', w.def_nation, 'att_name', w.att_name, 'def_name', w.def_name,
        'mode', w.mode, 'status', w.status, 'winner', w.winner, 'loot', w.loot, 'lost', coalesce(w.lost, w.loot), 'pb', w.pb,
        's', extract(epoch from now() - coalesce(w.finished_at, w.created_at))::int) order by w.id desc)
      from (select * from kb_wars where status <> 'cancelled' and coalesce(finished_at, created_at) > now() - interval '7 days' order by id desc limit 40) w), '[]'::jsonb));
$$;

-- 自分の国・招待・戦争
create or replace function public.kb_me(p_id text, p_ph text) returns jsonb
language plpgsql as $$
declare p kb_players; nid bigint; res jsonb; pn bigint;
begin
  p := _kb_auth(p_id, p_ph);
  perform set_config('kb.dl', (clock_timestamp() + interval '500 milliseconds')::text, true);
  perform _kb_war_expire();
  nid := _kb_ensure_nation(p_id);
  perform _kb_rebalance(nid);
  -- 開拓使のある国は、時間とともに目標の面積が増えるので、ここで広げておく
  for pn in select distinct q.nation_id from kb_buildings b join kb_players q on q.id = b.owner where b.kind = 'pioneer' and q.nation_id is not null loop
    perform _kb_rebalance(pn);
  end loop;
  -- まだ目標の面積になっていない国（たくさん買い取ったときなど）も、時間の許すかぎり続きを広げる
  for pn in select n.id from kb_nations n
             where exists (select 1 from kb_players q where q.nation_id = n.id)
               and (select coalesce(sum(_kb_ce(q)), 0) from kb_players q where q.nation_id = n.id) + n.delta
                   <> (select count(*) from kb_cells c where c.nation_id = n.id) loop
    exit when clock_timestamp() > current_setting('kb.dl', true)::timestamptz;
    perform _kb_rebalance(pn);
  end loop;
  select jsonb_build_object(
    'nation', (select jsonb_build_object('id', n.id, 'name', n.name, 'delta', n.delta,
        'cells', (select count(*) from kb_cells c where c.nation_id = n.id),
        'members', (select jsonb_agg(jsonb_build_object('name', q.name, 'solved', q.solved, 'best', q.best_rank, 'cells', _kb_ce(q), 'share', _kb_share(q), 'ex', q.ex, 'gift', q.gift, 'pio', _kb_pio(q), 'bought', q.bought, 'wl', q.wl, 'a', extract(epoch from now() - q.last_seen)::int) order by q.name)
                      from kb_players q where q.nation_id = n.id)) from kb_nations n where n.id = nid),
    'invites', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'nation', n.name, 'from', v.from_pname) order by v.id)
                from kb_invites v join kb_nations n on n.id = v.from_nation
               where v.to_id = p_id and v.created_at > now() - interval '3 days'), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'k', x.k, 't', x.txt, 's', extract(epoch from now() - x.created_at)::int) order by x.id desc)
                from (select * from kb_log where to_id = p_id order by id desc limit 40) x), '[]'::jsonb),
    'msgs', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'title', m.title, 'body', m.body) order by m.id) from kb_msgs m where m.to_id = p_id), '[]'::jsonb),
    'forced', coalesce(_kb_forced(nid), false),
    'need_rail', coalesce(_kb_need_rail(nid), false),
    'landbuys', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'sname', b.sname, 'n', b.n, 'cost', b.cost, 'left', 600 - extract(epoch from now() - b.created_at)::int) order by b.id desc)
                 from kb_landbuys b where b.buyer = p_id and not b.undone and b.created_at > now() - interval '10 minutes'), '[]'::jsonb),
    'shop', jsonb_build_object('gold', _kb_gold(p), 'cap', _kb_ce(p) / 200, 'cells', _kb_ce(p),
        'hunt', case when p.data->'hunt'->>'gold' ~ '^[0-9]{1,9}$' then (p.data->'hunt'->>'gold')::int else 0 end,
        'castle', _kb_castle(nid),
        'blds', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'kind', b.kind, 'age', extract(epoch from now() - b.built_at)::int, 'slot', b.slot) order by b.id)
                 from kb_buildings b where b.owner = p_id), '[]'::jsonb)),
    'wars', coalesce((select jsonb_agg(_kb_war_view(p, x.id) order by x.id desc) from (
                select id from kb_wars
                 where (att_nation = nid or def_nation = nid)
                   and (status in ('lobby','att_play','open','live') or (status = 'done' and finished_at > now() - interval '1 day'))
                 order by id desc limit 12) x), '[]'::jsonb))
  into res;
  return res;
end $$;

-- ---------- 同盟 ----------
create or replace function public.kb_invite(p_id text, p_ph text, p_name text) returns text
language plpgsql as $$
declare p kb_players; t kb_players; nid bigint;
begin
  p := _kb_auth(p_id, p_ph);
  nid := _kb_ensure_nation(p_id);
  select * into t from kb_players where name = btrim(p_name) order by id limit 1;
  if not found then return 'nouser'; end if;
  if t.id = p.id then return 'self'; end if;
  if t.nation_id = nid then return 'same'; end if;
  if (select count(*) from kb_players where nation_id = nid) >= 8 then return 'full'; end if;
  insert into kb_invites(from_nation, from_pname, to_id) values (nid, p.name, t.id)
    on conflict (from_nation, to_id) do update set created_at = now(), from_pname = excluded.from_pname;
  perform _kb_lg(null, null, t.id, 't', p.name||'さん（'||(select name from kb_nations where id = nid)||'）から同盟のお誘いが届いた');
  perform _kb_lg(null, null, p.id, 'l', t.name||'さんを同盟に誘った');
  return 'ok';
end $$;

create or replace function public.kb_accept(p_id text, p_ph text, p_invite bigint) returns text
language plpgsql as $$
declare p kb_players; v kb_invites; old bigint;
begin
  p := _kb_auth(p_id, p_ph);
  if p_invite < 0 then   -- 負の値＝配下になる国の番号（領地5マス未満のときだけ）
    if not coalesce(_kb_forced(p.nation_id), false) or -p_invite = p.nation_id then return 'gone'; end if;
    v.from_nation := -p_invite;
  else
    select * into v from kb_invites where id = p_invite and to_id = p_id and created_at > now() - interval '3 days';
    if not found then return 'gone'; end if;
  end if;
  if not exists (select 1 from kb_nations where id = v.from_nation) then delete from kb_invites where id = v.id; return 'gone'; end if;
  if (select count(*) from kb_players where nation_id = v.from_nation) >= 8 then return 'full'; end if;
  old := p.nation_id;
  perform _kb_lg(v.from_nation, null, null, 't', p.name||'さんが同盟に加わった');
  perform _kb_lg(null, null, p_id, 'l', '「'||(select name from kb_nations where id = v.from_nation)||'」の同盟に加わった');
  update kb_players set nation_id = v.from_nation where id = p_id;
  delete from kb_invites where to_id = p_id;
  if old is not null and old <> v.from_nation then
    if exists (select 1 from kb_players where nation_id = old) then perform _kb_rebalance(old);
    else delete from kb_nations where id = old; end if;
  end if;
  perform _kb_rebalance(v.from_nation);
  return 'ok';
end $$;


create or replace function public.kb_decline(p_id text, p_ph text, p_invite bigint) returns text
language plpgsql as $$
declare p kb_players; v kb_invites;
begin
  p := _kb_auth(p_id, p_ph);
  delete from kb_invites where id = p_invite and to_id = p_id returning * into v;
  if not found then return 'gone'; end if;
  perform _kb_lg(v.from_nation, null, null, 't', p.name||'さんが同盟のお誘いを断った');
  perform _kb_lg(null, null, p_id, 'l', '「'||v.from_pname||'」さんのお誘いを断った');
  return 'ok';
end $$;

-- ---------- 戦争 ----------
-- 宣戦。mode は live（リアルタイム）か async（非同期）
create or replace function public.kb_war_declare(p_id text, p_ph text, p_target bigint, p_mode text) returns jsonb
language plpgsql as $$
declare p kb_players; nid bigint; tn kb_nations; pm int; wid bigint; e text;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  nid := _kb_ensure_nation(p_id);
  select * into tn from kb_nations where id = p_target;
  if not found then return '{"err":"nonation"}'; end if;
  if tn.id = nid then return '{"err":"self"}'; end if;
  select case when _kb_forced(nid) then 'forced'
              when exists (select 1 from kb_wars where ((att_nation = nid and def_nation = tn.id) or (att_nation = tn.id and def_nation = nid))
                 and (status in ('lobby','att_play','open','live') or (status = 'done' and finished_at > now() - interval '30 minutes'))) then 'already' end into e;
  if e is not null then return jsonb_build_object('err', e); end if;
  select least(p.rank, coalesce(max(rank), 0)) into pm from kb_players where nation_id = tn.id;
  insert into kb_wars(mode, att_nation, def_nation, att_name, def_name, att_player, att_pname, seed, pool_max, status)
  values (p_mode, nid, tn.id, (select name from kb_nations where id = nid), tn.name, p.id, p.name, floor(random()*2147483646)::int + 1, case when p_mode = 'live' then greatest(0, coalesce(pm,0)) else 99 end,
          case when p_mode = 'live' then 'lobby' else 'att_play' end)
  returning id into wid;
  perform _kb_lg(nid, tn.id, null, 'l', p.name||'さんの「'||(select name from kb_nations where id = nid)||'」が「'||tn.name||'」に宣戦した（'||case p_mode when 'live' then 'リアルタイム' else '非同期' end||'）');
  return jsonb_build_object('war', _kb_war_view(p, wid));
end $$;

-- リアルタイム戦に、守る側として参戦
create or replace function public.kb_war_join(p_id text, p_ph text, p_war bigint) returns jsonb
language plpgsql as $$
declare p kb_players; w kb_wars; a kb_players;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  select * into w from kb_wars where id = p_war for update;
  if not found or w.mode <> 'live' or w.status <> 'lobby' or p.nation_id is distinct from w.def_nation then
    return '{"err":"gone"}';
  end if;
  select * into a from kb_players where id = w.att_player;
  update kb_wars set def_player = p.id, def_pname = p.name, status = 'live',
         pa = _kb_castle(w.att_nation), pb = _kb_castle(w.def_nation),
         pool_max = greatest(0, least(coalesce(a.rank,0), p.rank)),
         q_start = clock_timestamp() + interval '4 seconds',
         ans = (select jsonb_agg('{"w":null,"a":false,"b":false}'::jsonb) from generate_series(1,10))
   where id = p_war;
  return jsonb_build_object('war', _kb_war_view(p, p_war));
end $$;

create or replace function public.kb_war_state(p_id text, p_ph text, p_war bigint) returns jsonb
language plpgsql as $$
declare p kb_players;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  perform _kb_war_tick(p_war);
  return _kb_war_view(p, p_war);
end $$;

-- リアルタイム戦：1問ぶんの答え（早い者勝ち）
create or replace function public.kb_war_answer(p_id text, p_ph text, p_war bigint, p_q int, p_ok boolean) returns jsonb
language plpgsql as $$
declare p kb_players; w kb_wars; side text; c jsonb;
begin
  p := _kb_auth(p_id, p_ph);
  select * into w from kb_wars where id = p_war for update;
  if not found then return null; end if;
  side := case when p.id = w.att_player then 'a' when p.id = w.def_player then 'b' end;
  c := w.ans -> w.cur;
  if w.status = 'live' and side is not null and p_q = w.cur and w.cur < 10 and clock_timestamp() >= w.q_start
     and (c ->> side)::boolean is not true and c ->> 'w' is null then
    update kb_wars set ans = jsonb_set(case when p_ok then jsonb_set(ans, array[cur::text,'w'], to_jsonb(side)) else ans end, array[cur::text,side], 'true'::jsonb),
           pa = pa + (p_ok and side = 'a')::int, pb = pb + (p_ok and side = 'b')::int where id = p_war;
    select * into w from kb_wars where id = p_war;
    c := w.ans -> w.cur;
    if p_ok or ((c ->> 'a')::boolean and (c ->> 'b')::boolean) then
      update kb_wars set cur = cur + 1, q_start = clock_timestamp() + interval '1.5 seconds' where id = p_war;
    end if;
  end if;
  perform _kb_war_tick(p_war);
  return _kb_war_view(p, p_war);
end $$;

-- 非同期戦：10問ぶんの結果 [[正解か, ミリ秒], ...] を出す（攻める側が先、守る側があと）
create or replace function public.kb_war_submit(p_id text, p_ph text, p_war bigint, p_res jsonb) returns jsonb
language plpgsql as $$
declare p kb_players; w kb_wars; s int;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  if jsonb_typeof(p_res) <> 'number' then return '{"err":"bad"}'; end if;
  s := least(greatest(p_res::text::int, 0), 300);   -- 制限時間内に正解した数
  select * into w from kb_wars where id = p_war for update;
  if not found or w.mode <> 'async' then return '{"err":"gone"}'; end if;
  if w.status = 'att_play' and p.id = w.att_player then
    update kb_wars set pa = s + _kb_castle(w.att_nation), status = 'open', created_at = now() where id = p_war;
  elsif w.status = 'open' and p.nation_id = w.def_nation then
    update kb_wars set pb = s + _kb_castle(w.def_nation), def_player = p.id, def_pname = p.name where id = p_war;
    perform _kb_war_finish(p_war);
  else
    return '{"err":"gone"}';
  end if;
  return jsonb_build_object('war', _kb_war_view(p, p_war));
end $$;



-- ---------- ショップ：建物を買う。領地200マスにつき1つまで ----------
create or replace function public.kb_buy(p_id text, p_ph text, p_kind text) returns jsonb
language plpgsql as $$
declare p kb_players; cost int; have int; nid bigint;
begin
  p := _kb_auth(p_id, p_ph);
  select * into p from kb_players where id = p.id for update;
  cost := case p_kind when 'land' then 300 when 'castle' then 500 when 'port' then 600 when 'balloon' then 600 when 'pioneer' then 1200 when 'rail' then 400 when 'fence' then 1200 end;
  if cost is null then return '{"err":"bad"}'; end if;
  -- 海上鉄道（島）はなくなった
  if p_kind = 'rail' then return '{"err":"off"}'; end if;
  nid := _kb_ensure_nation(p_id);
  -- 土地100マス（建物ではないので、置ける数に関係なく何度でも買える）
  if p_kind = 'land' then
    if _kb_gold(p) < 300 then return '{"err":"gold"}'; end if;
    update kb_players set bought = bought + 100, spent = spent + 300 where id = p.id;
    perform _kb_lg(null, null, p.id, 'l', '🌾 土地100マスを300両で買いました');
    perform _kb_rebalance(nid);
    return '{"ok":true}';
  end if;
  if have >= _kb_ce(p) / 200 and not (p_kind = 'rail' and _kb_need_rail(nid)) then return '{"err":"cap"}'; end if;
  if _kb_gold(p) < cost then return '{"err":"gold"}'; end if;
  if p_kind = 'fence' and exists (select 1 from kb_buildings b join kb_players q on q.id = b.owner where q.nation_id = nid and b.kind = 'fence') then return '{"err":"dup"}'; end if;
  insert into kb_buildings(owner, kind) values (p.id, p_kind);
  update kb_players set spent = spent + cost where id = p.id;
  perform _kb_lg(null, null, p.id, 'l', case p_kind when 'castle' then '城' when 'port' then '船場' when 'balloon' then '気球のりば' when 'pioneer' then '開拓使' when 'fence' then '鉄柵' else '海上鉄道' end || 'を建てた（' || cost || '両）');
  return jsonb_build_object('ok', true, 'gold', _kb_gold((select q from kb_players q where q.id = p.id)));
end $$;

-- ---------- 建物を売る（半額が戻る）。船場・気球のりばのこれまでの稼ぎと、開拓使が広げたマスはそのまま残る ----------
create or replace function public.kb_sell(p_id text, p_ph text, p_bid bigint) returns jsonb
language plpgsql as $$
declare p kb_players; b kb_buildings; cost int; age int; back int;
begin
  p := _kb_auth(p_id, p_ph);
  select * into p from kb_players where id = p.id for update;
  select * into b from kb_buildings where id = p_bid and owner = p.id for update;
  if not found then return '{"err":"none"}'; end if;
  if b.kind = 'rail' then return '{"err":"rail"}'; end if;
  cost := case b.kind when 'castle' then 500 when 'port' then 600 when 'balloon' then 600 when 'pioneer' then 1200 when 'rail' then 400 when 'fence' then 1200 else 0 end;
  back := cost;
  age := extract(epoch from now() - b.built_at)::int;
  if b.kind in ('port', 'balloon') then update kb_players set bank = bank + age / 300 where id = p.id; end if;
  if b.kind = 'pioneer' then update kb_players set pio = pio + age / 600 where id = p.id; end if;
  delete from kb_buildings where id = b.id;
  update kb_players set spent = spent - back where id = p.id;
  perform _kb_lg(null, null, p.id, 'l', case b.kind when 'castle' then '城' when 'port' then '船場' when 'balloon' then '気球のりば' when 'pioneer' then '開拓使' when 'fence' then '鉄柵' else '海上鉄道' end || 'を売った（' || back || '両）');
  if p.nation_id is not null then perform _kb_rebalance(p.nation_id); end if;
  return jsonb_build_object('ok', true, 'back', back, 'gold', _kb_gold((select q from kb_players q where q.id = p.id)));
end $$;

-- ---------- 政経アプリとの連携：復習が必要な単語数・攻められている戦争・新しいお知らせを返す（last_seen は更新しない） ----------
create or replace function public.kb_link(p_id text, p_ph text) returns jsonb
language sql stable as $$
select jsonb_build_object('name', r.name,
  'due', (select count(*) from jsonb_each(case when jsonb_typeof(r.data->'mem') = 'object' then r.data->'mem' else '{}'::jsonb end) e
           where jsonb_typeof(e.value) = 'array' and extract(epoch from now())/60 - (e.value->>0)::float >= 10
             and (e.value->>2)::float * exp(-least(50, greatest(0, (extract(epoch from now())/60 - (e.value->>0)::float)/1440) / greatest((e.value->>1)::float, 0.01))) < 0.75),
  'atk', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'n', w.att_name, 'm', w.mode) order by w.id) from kb_wars w
           where w.def_nation = r.nation_id and ((w.status = 'lobby' and w.created_at > now() - interval '3 minutes') or (w.status = 'open' and w.created_at > now() - interval '24 hours'))), '[]'::jsonb),
  'log', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 't', x.txt) order by x.id desc) from (select * from kb_log where to_id = p_id and k = 't' order by id desc limit 5) x), '[]'::jsonb))
from kb_players r where r.id = p_id and r.ph = p_ph;
$$;

-- 他の国の領地を買う（1マス100両）。買った国は広がり、売った国は外側から縮む。代金は売った国のメンバーに、取り分の割合で入る。売る国には10マスは残す
create or replace function public.kb_buy_land(p_id text, p_ph text, p_nation bigint, p_n int) returns jsonb
language plpgsql as $$
declare p kb_players; nid bigint; cnt int; mx int; cost int; w int; paid int := 0; r record; got int; ld text; sname text; bname text; pj jsonb := '{}'; bid bigint; bcap int; scap int; cs int[];
begin
  p := _kb_auth(p_id, p_ph);
  return '{"err":"off"}';   -- 他の国の領地を買う機能はなくした（取り消しはそのまま使える）
  select * into p from kb_players where id = p.id for update;
  nid := _kb_ensure_nation(p_id);
  if p_nation is null or p_nation = nid or p_n is null or p_n < 1 then return '{"err":"bad"}'; end if;
  perform 1 from kb_nations where id = p_nation for update;
  if not found or not exists (select 1 from kb_players where nation_id = p_nation) then return '{"err":"bad"}'; end if;
  select count(*) into cnt from kb_cells where nation_id = p_nation;
  mx := greatest(0, cnt - 10);
  if p_n > mx then return jsonb_build_object('err', 'max', 'max', mx); end if;
  cost := p_n * 100;
  if _kb_gold(p) < cost then return '{"err":"gold"}'; end if;
  update kb_players set spent = spent + cost where id = p.id;
  update kb_nations set delta = delta + p_n where id = nid returning name into bname;
  update kb_nations set delta = delta - p_n where id = p_nation returning name into sname;
  -- 代金を売った国のメンバーへ（取り分の割合。端数はリーダーへ）
  select sum(_kb_ce(q)) into w from kb_players q where q.nation_id = p_nation;
  for r in select q.id, _kb_ce(q) as c from kb_players q where q.nation_id = p_nation order by _kb_ce(q) desc, q.name loop
    if ld is null then ld := r.id; end if;
    got := case when w > 0 then floor(cost::numeric * r.c / w)::int else 0 end;
    update kb_players set gift_gold = gift_gold + got where id = r.id; paid := paid + got;
    pj := pj || jsonb_build_object(r.id, got);
  end loop;
  if cost > paid then
    update kb_players set gift_gold = gift_gold + (cost - paid) where id = ld;
    pj := jsonb_set(pj, array[ld], to_jsonb((pj->>ld)::int + cost - paid));
  end if;
  -- 売った国のマスのうち、買った国の首都に近いほうから、そのまま持ち主を変える（ほかの国は動かない。取り消せばそのマスを返す）
  select cap into bcap from kb_nations where id = nid;
  select cap into scap from kb_nations where id = p_nation;
  with t as (select i from kb_cells where nation_id = p_nation and i <> scap order by (i >= 221160), _kb_d2(i, bcap), i limit p_n),
       u as (update kb_cells c set nation_id = nid from t where c.i = t.i returning c.i)
  select array_agg(i) into cs from u;
  insert into kb_landbuys(buyer, bnation, snation, sname, n, cost, paid, cells) values (p.id, nid, p_nation, sname, p_n, cost, pj, cs) returning id into bid;
  insert into kb_log(to_id, k, txt) select q.id, 't', '🪙 ' || coalesce(bname, '国') || 'が、あなたの国の領地を ' || p_n || ' マス買い取りました（代金 ' || cost || ' 両は、取り分の割合でメンバーに入りました）' from kb_players q where q.nation_id = p_nation;
  insert into kb_log(to_id, k, txt) select q.id, 'l', '🪙 ' || coalesce(sname, '国') || 'の領地を ' || p_n || ' マス、' || cost || ' 両で買い取りました' from kb_players q where q.nation_id = nid;
  return jsonb_build_object('ok', true, 'n', p_n, 'cost', cost, 'id', bid);
end $$;

-- 領地の買い取りを取り消す（買った人だけ・10分以内）。領地を戻し、代金を返し、売った国のメンバーに入った代金を引き戻す
create or replace function public.kb_buy_land_undo(p_id text, p_ph text, p_buy bigint) returns jsonb
language plpgsql as $$
declare p kb_players; b kb_landbuys; k text; bname text;
begin
  p := _kb_auth(p_id, p_ph);
  select * into b from kb_landbuys where id = p_buy and buyer = p.id for update;
  if not found or b.undone then return '{"err":"gone"}'; end if;
  if b.created_at < now() - interval '10 minutes' then return '{"err":"late"}'; end if;
  update kb_landbuys set undone = true where id = b.id;
  update kb_players set spent = spent - b.cost where id = p.id;
  for k in select jsonb_object_keys(b.paid) loop
    update kb_players set gift_gold = gift_gold - (b.paid->>k)::int where id = k;
  end loop;
  update kb_nations set delta = delta - b.n where id = b.bnation returning name into bname;
  update kb_nations set delta = delta + b.n where id = b.snation;
  -- 買い取ったマスを、そのまま売った国へ返す（戦争などでもう持っていないマスの分は、下で面積を合わせる）
  if b.cells is not null and b.snation is not null then
    update kb_cells set nation_id = b.snation where i = any(b.cells) and nation_id = b.bnation;
  end if;
  if b.bnation is not null then perform _kb_rebalance(b.bnation); end if;
  if b.snation is not null then perform _kb_rebalance(b.snation); end if;
  insert into kb_log(to_id, k, txt) select q.id, 't', '↩ ' || coalesce(bname, '国') || 'が、あなたの国の領地 ' || b.n || ' マスの買い取りを取り消しました（領地は戻り、受け取った代金は返されました）' from kb_players q where q.nation_id = b.snation;
  insert into kb_log(to_id, k, txt) values (p.id, 'l', '↩ ' || coalesce(b.sname, '国') || 'の領地 ' || b.n || ' マスの買い取りを取り消しました（' || b.cost || ' 両が戻りました）');
  return jsonb_build_object('ok', true, 'n', b.n, 'cost', b.cost);
end $$;

-- アプリで過ごした時間を記録する（端末が1分ごとにまとめて送る。1回に送れるのは各10分まで）
create or replace function public.kb_act(p_id text, p_ph text, p_s jsonb) returns void
language plpgsql as $$
declare p kb_players; c text; v int;
begin
  p := _kb_auth(p_id, p_ph);
  foreach c in array array['solve', 'review', 'war', 'wait', 'other'] loop
    v := case when p_s->>c ~ '^[0-9]{1,6}$' then least((p_s->>c)::int, 600) else 0 end;
    if v > 0 then
      insert into kb_act(player, day, cat, sec) values (p.id, (now() at time zone 'Asia/Tokyo')::date, c, v)
        on conflict (player, day, cat) do update set sec = kb_act.sec + excluded.sec;
    end if;
  end loop;
end $$;

-- プレイヤーごとの過ごした時間の一覧（歯学部の王だけが見られる）。p_days 日前から（0なら全期間）
create or replace function public.kb_act_view(p_id text, p_ph text, p_days int) returns jsonb
language plpgsql as $$
declare p kb_players;
begin
  p := _kb_auth(p_id, p_ph);
  if p.name <> '歯学部の王' then return '{"err":"deny"}'; end if;
  return jsonb_build_object('rows', coalesce((
    select jsonb_agg(x order by x.tot desc, x.name) from (
      select q.name, extract(epoch from now() - q.last_seen)::int as ago,
             coalesce(sum(a.sec) filter (where a.cat = 'solve'), 0) as solve,
             coalesce(sum(a.sec) filter (where a.cat = 'review'), 0) as review,
             coalesce(sum(a.sec) filter (where a.cat = 'war'), 0) as war,
             coalesce(sum(a.sec) filter (where a.cat = 'wait'), 0) as wait,
             coalesce(sum(a.sec) filter (where a.cat = 'other'), 0) as other,
             sum(a.sec) as tot
        from kb_act a join kb_players q on q.id = a.player
       where p_days <= 0 or a.day > (now() at time zone 'Asia/Tokyo')::date - p_days
       group by q.id, q.name, q.last_seen) x), '[]'::jsonb));
end $$;

-- ---------- 関数の設定：すべて security definer・search_path 固定。kb_ で始まる関数だけ公開、_kb_ で始まる内部の道具は非公開 ----------
do $$ declare r regprocedure; t text;
begin
  for t in select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and relname like 'kb\_%' loop
    execute 'alter table ' || t || ' enable row level security';
    execute 'revoke all on ' || t || ' from anon, authenticated';
  end loop;
  for r in select oid::regprocedure from pg_proc where pronamespace = 'public'::regnamespace and proname like '%kb\_%' loop
    execute 'alter function ' || r || ' security definer set search_path = public';
    execute case when r::text ~ '^(public\.)?_' then 'revoke all on function ' || r || ' from public, anon, authenticated' else 'grant execute on function ' || r || ' to anon' end;
  end loop;
end $$;

-- ---------- 特別な贈り物（一度だけ） ----------
create table if not exists public.kb_meta(k text primary key);
alter table public.kb_meta enable row level security;
do $$
declare n bigint;
begin
  if not exists (select 1 from public.kb_meta where k = 'gift-berakokyo-1') then
    update public.kb_players set gift = gift + 450, gift_gold = gift_gold + 1200 where name = 'ベラコキョ' returning nation_id into n;
    if n is not null then perform public._kb_rebalance(n); end if;
    insert into public.kb_meta values ('gift-berakokyo-1');
  end if;
end $$;

-- ---------- 島を作り直す（一度だけ）：大きな8つの島を、本土から離れた沖に置く ----------
do $$
begin
  if not exists (select 1 from public.kb_meta where k = 'isles2') then
    delete from public.kb_cells where i in (select i from public.kb_land where isle is not null);
    delete from public.kb_land where isle is not null;
    update public.kb_players q set spent = q.spent - 1200 * (select count(*) from public.kb_buildings b where b.owner = q.id and b.kind = 'rail')
     where exists (select 1 from public.kb_buildings b where b.owner = q.id and b.kind = 'rail');   -- 作り直す前の海上鉄道は代金を返す
    delete from public.kb_buildings where kind = 'rail';
    delete from public.kb_isles;
    insert into public.kb_isles(id, c, ox, oy, cells)
    select v.k, 0, v.ox, v.oy, array(
      select 23940 + (v.k - 1) * 19000 + ly * 190 + lx from generate_series(0, 189) lx, generate_series(0, 99) ly
       where sqrt(power((lx - 95) / 64.0, 2) + power((ly - 50) / 36.0, 2))
             < 1 + 0.12 * sin(3 * atan2((ly - 50) / 36.0, (lx - 95) / 64.0) + v.k * 1.7) + 0.07 * sin(5 * atan2((ly - 50) / 36.0, (lx - 95) / 64.0) + v.k * 2.3)
                 + 0.04 * sin(7 * atan2((ly - 50) / 36.0, (lx - 95) / 64.0) + v.k * 0.9) + 0.03 * sin(lx * 0.31 + v.k) * cos(ly * 0.27)
       order by 1)
    from (values (1, 215, 13), (2, -215, 13), (3, 0, 160), (4, 0, -134), (5, 215, 160), (6, -215, 160), (7, 215, -134), (8, -215, -134)) v(k, ox, oy);
    insert into public.kb_meta values ('isles2');
  end if;
end $$;

-- ---------- 島を小さくする（一度だけ）：1つ約1000マス。いまある海上鉄道はそのまま、島の形だけ作り直す ----------
do $$
declare r record;
begin
  if not exists (select 1 from public.kb_meta where k = 'isles3') then
    update public.kb_isles s set cells = array(
      select 23940 + (s.id - 1) * 19000 + ly * 190 + lx from generate_series(0, 189) lx, generate_series(0, 99) ly
       where sqrt(power((lx - 95) / 24.0, 2) + power((ly - 50) / 13.5, 2))
             < 1 + 0.12 * sin(3 * atan2((ly - 50) / 13.5, (lx - 95) / 24.0) + s.id * 1.7) + 0.07 * sin(5 * atan2((ly - 50) / 13.5, (lx - 95) / 24.0) + s.id * 2.3)
                 + 0.04 * sin(7 * atan2((ly - 50) / 13.5, (lx - 95) / 24.0) + s.id * 0.9)
       order by 1);
    for r in select b.id, b.slot, b.ra, q.nation_id from public.kb_buildings b join public.kb_players q on q.id = b.owner where b.kind = 'rail' loop
      delete from public.kb_cells where i in (select l.i from public.kb_land l where l.isle = r.id)
        and i not in (select unnest(cells) from public.kb_isles where id = r.slot);
      delete from public.kb_land where isle = r.id and i not in (select unnest(cells) from public.kb_isles where id = r.slot);
      insert into public.kb_land(i, isle) select x, r.id from public.kb_isles s, unnest(s.cells) x where s.id = r.slot
        on conflict (i) do update set isle = excluded.isle;
      update public.kb_buildings b set rb = (select x from public.kb_isles s, unnest(s.cells) x where s.id = r.slot
        order by (s.oy + (x - 23940 - (r.slot - 1) * 19000) / 190 - r.ra / 190)^2 + (s.ox + (x - 23940 - (r.slot - 1) * 19000) % 190 - r.ra % 190)^2, x limit 1)
       where b.id = r.id;
      if r.nation_id is not null then perform public._kb_rebalance(r.nation_id); end if;
    end loop;
    insert into public.kb_meta values ('isles3');
  end if;
end $$;

-- ---------- いまある島を消す（一度だけ）：海上鉄道は代金を全額返して取り除く ----------
do $$
declare n bigint;
begin
  if not exists (select 1 from public.kb_meta where k = 'isles-clear-1') then
    delete from public.kb_cells where i in (select i from public.kb_land where isle is not null);
    delete from public.kb_land where isle is not null;
    update public.kb_players q set spent = q.spent - 1200 * (select count(*) from public.kb_buildings b where b.owner = q.id and b.kind = 'rail')
     where exists (select 1 from public.kb_buildings b where b.owner = q.id and b.kind = 'rail');
    delete from public.kb_buildings where kind = 'rail';
    for n in select id from public.kb_nations loop perform public._kb_rebalance(n); end loop;
    insert into public.kb_meta values ('isles-clear-1');
  end if;
end $$;

-- ---------- 歯学部の王に領土70マスを一度だけ贈る ----------
do $$
declare n bigint;
begin
  if not exists (select 1 from public.kb_meta where k = 'gift-shigakubu-1') then
    update public.kb_players set gift = gift + 70 where name = '歯学部の王' returning nation_id into n;
    if n is not null then perform public._kb_rebalance(n); end if;
    insert into public.kb_meta values ('gift-shigakubu-1');
  end if;
end $$;

-- ---------- アップデート記念：全員に450両を一度だけ贈る ----------
do $$
begin
  if not exists (select 1 from public.kb_meta where k = 'gift-all-450-1') then
    update public.kb_players set gift_gold = gift_gold + 450;
    insert into public.kb_meta values ('gift-all-450-1');
  end if;
end $$;

-- ---------- いま囲まれている国を、一度だけ空いた土地へ移す ----------
do $$
declare n bigint;
begin
  if not exists (select 1 from public.kb_meta where k = 'unswallow-1') then
    for n in select id from public.kb_nations order by id loop perform public._kb_unswallow(n); end loop;
    insert into public.kb_meta values ('unswallow-1');
  end if;
end $$;

-- ---------- 国の名前をいまのリーダーにそろえる（一度だけ） ----------
do $$
declare n bigint;
begin
  if not exists (select 1 from public.kb_meta where k = 'names-1') then
    for n in select id from public.kb_nations order by id loop perform public._kb_rebalance(n); end loop;
    insert into public.kb_meta values ('names-1');
  end if;
end $$;

-- ---------- お詫び：アップデート前の難しいころに正一位まで進んでいた2人に、領土1000マスと1200両（一度だけ）＋個別のメッセージ ----------
do $$
declare r record;
begin
  if not exists (select 1 from public.kb_meta where k = 'apology-1') then
    for r in update public.kb_players set gift = gift + 1000, gift_gold = gift_gold + 1200 where name in ('カルテル', 'ベラコキョ') returning id, nation_id loop
      if r.nation_id is not null then perform public._kb_rebalance(r.nation_id); end if;
      insert into public.kb_msgs(to_id, title, body) values (r.id, 'お詫びとお礼',
        'アップデート前の、とても難しかったころに正一位までたどり着いてくださり、本当にありがとうございます。' || chr(10) ||
        '今回のアップデートで正一位への道が以前よりやさしくなり、あなたの積み重ねてきた努力に見合わない形になってしまいました。申し訳ありません。' || chr(10) ||
        'お詫びのしるしとして、領土 1000 マスと 1200 両をお贈りします。これからも古文単語 御前問答をよろしくお願いいたします。');
      insert into public.kb_log(to_id, k, txt) values (r.id, 't', '🎁 お詫びとして、領土1000マスと1200両が贈られました');
    end loop;
    insert into public.kb_meta values ('apology-1');
  end if;
end $$;

-- ---------- 国境を自然な形に描き直す（一度だけ）：本土の領地をいったん首都だけにし、すべての国を少しずつ同時に広げ直す ----------
do $$
declare r record; more boolean; kk int; n bigint;
begin
  if not exists (select 1 from public.kb_meta where k = 'borders-1') then
    update public.kb_nations set ex = '{}';
    delete from public.kb_cells c using public.kb_nations q where c.nation_id = q.id and c.i <> q.cap and c.i < 23940;
    create temp table _bt on commit drop as
      select q.id, greatest(1, coalesce((select sum(public._kb_ce(p)) from public.kb_players p where p.nation_id = q.id), 0) + q.delta) as tgt
        from public.kb_nations q where exists (select 1 from public.kb_players p where p.nation_id = q.id);
    loop
      more := false;
      for r in select t.id, t.tgt, (select count(*) from public.kb_cells c where c.nation_id = t.id) as cur from _bt t order by t.id loop
        if r.cur < r.tgt then
          kk := public._kb_grow(r.id, least(r.tgt - r.cur, greatest(1, r.tgt / 40))::int);
          if kk > 0 then more := true; end if;
        end if;
      end loop;
      exit when not more;
    end loop;
    for n in select id from public.kb_nations order by id loop perform public._kb_fill(n); perform public._kb_rebalance(n); end loop;
    insert into public.kb_meta values ('borders-1');
  end if;
end $$;

-- ---------- 描き直しで、潮騒の国の領地がほとんど海上鉄道の島へ移ってしまったので、もとの配分（島169マス・残りは本土）に戻す（一度だけ） ----------
do $$
declare n bigint; tgt int; cur int; kk int;
begin
  if not exists (select 1 from public.kb_meta where k = 'borders-fix-1') then
    select nation_id into n from public.kb_players where name = '潮騒' and nation_id is not null;
    if n is not null then
      select count(*) into tgt from public.kb_cells where nation_id = n;
      delete from public.kb_cells where nation_id = n and i >= 23940 and i not in (
        select c.i from public.kb_cells c join public.kb_land l on l.i = c.i join public.kb_buildings b on b.id = l.isle
         where c.nation_id = n order by public._kb_d2(c.i, b.rb), c.i limit 169);
      select count(*) into cur from public.kb_cells where nation_id = n;
      while cur < tgt loop
        kk := public._kb_grow(n, least(tgt - cur, greatest(1, cur / 5)), false);
        exit when kk = 0;
        cur := cur + kk;
      end loop;
      perform public._kb_fill(n);
    end if;
    insert into public.kb_meta values ('borders-fix-1');
  end if;
end $$;

-- ---------- いま空いている穴を埋める（一度だけ）：ひとつの国にしか接していない小さな空き地（海に面していても）を、その国の領地にする。
-- 埋めた分は、その国の首都から遠いマスをけずって、面積は変えない ----------
do $$
declare s int; comp int[]; nb bigint[]; n bigint; v_cap int; kk int;
begin
  if not exists (select 1 from public.kb_meta where k = 'holes-1') then
    create temp table _seen(i int primary key) on commit drop;
    loop
      select l.i into s from public.kb_land l
       where l.i >= 0 and l.i < 23940 and not exists (select 1 from public.kb_cells c where c.i = l.i)
         and not exists (select 1 from _seen z where z.i = l.i) order by l.i limit 1;
      exit when s is null;
      with recursive o(i) as (
        select s
        union
        select l.i from o cross join (values (-190), (190), (-1), (1)) d(d)
          join public.kb_land l on l.i = o.i + d.d
         where (d.d in (-190, 190) or (o.i + d.d) / 190 = o.i / 190) and l.i < 23940
           and not exists (select 1 from public.kb_cells c where c.i = l.i))
      select array_agg(i) into comp from o;
      insert into _seen select unnest(comp) on conflict do nothing;
      select array_agg(distinct c.nation_id) into nb from unnest(comp) x cross join (values (-190), (190), (-1), (1)) d(d)
        join public.kb_cells c on c.i = x + d.d where d.d in (-190, 190) or (x + d.d) / 190 = x / 190;
      if array_length(comp, 1) <= 60 and array_length(nb, 1) = 1 then
        n := nb[1];
        select cap into v_cap from public.kb_nations where id = n;
        insert into public.kb_cells(i, nation_id) select unnest(comp), n;
        kk := array_length(comp, 1);
        delete from public.kb_cells where i in (
          select x.i from public.kb_cells x where x.nation_id = n and x.i <> v_cap and x.i < 23940 and not (x.i = any(comp))
             -- 広い空き地に面した国境のマスだけをけずる（けずった跡が新しい穴にならないように）
             and exists (select 1 from public.kb_land l where l.i in (x.i - 190, x.i + 190, x.i - 1, x.i + 1) and l.i < 23940
                            and not exists (select 1 from public.kb_cells c where c.i = l.i) and not (l.i = any(comp)))
           order by public._kb_d2(x.i, v_cap) desc, x.i desc limit kk);
      end if;
    end loop;
    insert into public.kb_meta values ('holes-1');
  end if;
end $$;

-- ---------- 海上鉄道の値下げ（1200両→400両）の差額を返す（一度だけ）：値下げ前に建てた海上鉄道1つにつき800両 ----------
do $$
declare r record;
begin
  if not exists (select 1 from public.kb_meta where k = 'rail-refund-1') then
    for r in select b.owner, count(*) as c from public.kb_buildings b
              where b.kind = 'rail' and b.built_at < timestamptz '2026-12-08 04:14:50+00' group by b.owner loop
      update public.kb_players set gift_gold = gift_gold + 800 * r.c where id = r.owner;
      insert into public.kb_log(to_id, k, txt) values (r.owner, 't', '🚂 海上鉄道が400両に値下げされたので、差額の ' || (800 * r.c) || ' 両をお返ししました（海上鉄道 ' || r.c || ' つ分）');
    end loop;
    insert into public.kb_meta values ('rail-refund-1');
  end if;
end $$;

-- ---------- ベラコキョに1000000両を贈る（一度だけ） ----------
do $$
begin
  if not exists (select 1 from public.kb_meta where k = 'gift-berakokyo-gold-1') then
    update public.kb_players set gift_gold = gift_gold + 1000000 where name = 'ベラコキョ';
    insert into public.kb_log(to_id, k, txt) select id, 't', '🎁 1000000両が贈られました' from public.kb_players where name = 'ベラコキョ';
    insert into public.kb_meta values ('gift-berakokyo-gold-1');
  end if;
end $$;

-- ---------- 450両の贈り物：あとから登録した人にも配り、これから登録する人には最初から入れる ----------
do $$
begin
  alter table public.kb_players alter column gift_gold set default 450;
  if not exists (select 1 from public.kb_meta where k = 'gift-all-450-2') then
    insert into public.kb_log(to_id, k, txt) select id, 't', '🎁 450両が贈られました' from public.kb_players where created_at > '2026-12-07 04:00+00';
    update public.kb_players set gift_gold = gift_gold + 450 where created_at > '2026-12-07 04:00+00';
    insert into public.kb_meta values ('gift-all-450-2');
  end if;
end $$;

-- ---------- 地図を、ベラコキョの国がカルテルの国の領地を買い取る（12/8 08:48）前の配置に戻す（一度だけ）----------
-- 引っ越しさせられた国を元の首都へ戻し、関わった国（カルテル・ベラコキョ・引っ越した4国）だけを、元の首都からいっしょに広げ直す。ほかの国の領地はそのまま
do $$
declare r record; more boolean; kk int; v_c int;
begin
  if not exists (select 1 from public.kb_meta where k = 'restore-0848-1') then
    perform set_config('kb.dl', 'infinity', true);
    create temp table _rs(id bigint primary key, cap int) on commit drop;
    insert into _rs values (3, null), (32, null), (5, 22894), (6, 20271), (9, 19421), (21, 20446);
    delete from _rs where not exists (select 1 from public.kb_nations q where q.id = _rs.id);
    update public.kb_nations q set cap = s.cap from _rs s where q.id = s.id and s.cap is not null;
    update public.kb_nations set ex = '{}' where id in (select id from _rs);
    delete from public.kb_cells where nation_id in (select id from _rs) and i < 23940;
    -- 首都のマスを置く（ほかの国がいるときは、いちばん近い空いた陸地へ）
    for r in select q.id, q.cap from public.kb_nations q where q.id in (select id from _rs) order by q.id loop
      if exists (select 1 from public.kb_cells c where c.i = r.cap) then
        select l.i into v_c from public.kb_land l where l.i >= 0 and l.i < 23940 and l.isle is null
           and not exists (select 1 from public.kb_cells c where c.i = l.i)
         order by (l.i / 190 - r.cap / 190)^2 + (l.i % 190 - r.cap % 190)^2, l.i limit 1;
        update public.kb_nations set cap = v_c where id = r.id;
      else v_c := r.cap; end if;
      insert into public.kb_cells(i, nation_id) values (v_c, r.id);
    end loop;
    create temp table _rt on commit drop as
      select q.id, greatest(1, coalesce((select sum(public._kb_ce(p)) from public.kb_players p where p.nation_id = q.id), 0) + q.delta) as tgt
        from public.kb_nations q where q.id in (select id from _rs);
    loop
      more := false;
      for r in select t.id, t.tgt, (select count(*) from public.kb_cells c where c.nation_id = t.id) as cur from _rt t order by t.id loop
        if r.cur < r.tgt then
          kk := public._kb_grow(r.id, least(r.tgt - r.cur, greatest(1, r.tgt / 40))::int, false);
          if kk > 0 then more := true; end if;
        end if;
      end loop;
      exit when not more;
    end loop;
    for r in select id from _rt order by id loop perform public._kb_fill(r.id); end loop;
    insert into public.kb_log(to_id, k, txt) select p.id, 't', '🗺 地図を、ベラコキョの国がカルテルの国の領地を買い取る前の配置に戻しました'
      from public.kb_players p where p.nation_id in (select id from _rs);
    insert into public.kb_meta values ('restore-0848-1');
  end if;
end $$;

-- ---------- これまでの戦争で得た領地も、戦ったプレイヤーの取り分にする（一度だけ）。いまもその国にいる人だけ。国の面積は変わらない ----------
do $$
declare r record;
begin
  if not exists (select 1 from public.kb_meta where k = 'war-wl-1') then
    for r in select p.id pid, p.nation_id nid, sum(w.loot)::int n
               from public.kb_wars w join public.kb_players p on p.id = case when w.winner = 'att' then w.att_player else w.def_player end
              where w.status = 'done' and w.winner in ('att', 'def') and w.loot > 0
                and p.nation_id = case when w.winner = 'att' then w.att_nation else w.def_nation end
              group by p.id, p.nation_id loop
      update public.kb_players set wl = wl + r.n where id = r.pid;
      update public.kb_nations set delta = delta - r.n where id = r.nid;
      insert into public.kb_log(to_id, k, txt) values (r.pid, 't', '⚔ これまでの戦争で得た領地 ' || r.n || ' マスが、あなたの取り分になりました');
    end loop;
    insert into public.kb_meta values ('war-wl-1');
  end if;
end $$;

-- ---------- 追いつかなかった国の領地を、時間の制限なしに目標の広さまで広げる（一度だけ） ----------
do $$
declare n bigint;
begin
  if not exists (select 1 from public.kb_meta where k = 'catchup-1') then
    perform set_config('kb.dl', 'infinity', true);
    for n in select id from public.kb_nations q where exists (select 1 from public.kb_players p where p.nation_id = q.id) order by id loop
      perform public._kb_rebalance(n);
    end loop;
    insert into public.kb_meta values ('catchup-1');
  end if;
end $$;

-- ---------- 本土を広げる（一度だけ）：楕円の本土のまわりの海を、角の丸い四角に近い形の陸地にする（約5200マス増える）。
-- いまの陸地・島・マス番号は変えない。そのあと、足りない国を新しい土地へ広げる（まわりを囲まれた国は、近い新しい土地に飛び地をつくる） ----------
do $$
declare r record; more boolean; kk int; v_c int; rnd int := 0;
begin
  if not exists (select 1 from public.kb_meta where k = 'mainland-2') then
    perform set_config('kb.dl', 'infinity', true);
    insert into public.kb_land(i)
    select y*190 + x from generate_series(0,189) x, generate_series(0,125) y
     where power(abs(x-94.5)/91.0, 4) + power(abs(y-62.5)/59.5, 4) + 0.06*sin(x*0.21) + 0.06*cos(y*0.27) + 0.05*sin((x-y)*0.16) < 1.0
    on conflict do nothing;
    create temp table _mt on commit drop as
      select q.id, greatest(1, coalesce((select sum(public._kb_ce(p)) from public.kb_players p where p.nation_id = q.id), 0) + q.delta) as tgt
        from public.kb_nations q where exists (select 1 from public.kb_players p where p.nation_id = q.id);
    loop
      rnd := rnd + 1;
      -- みんな少しずつ順番に広げる（先に広げた国だけが新しい土地を取らないように）
      loop
        more := false;
        for r in select t.id, t.tgt, (select count(*) from public.kb_cells c where c.nation_id = t.id) as cur from _mt t order by t.id loop
          if r.cur < r.tgt then
            kk := public._kb_grow(r.id, least(r.tgt - r.cur, greatest(1, r.tgt / 40))::int, false);
            if kk > 0 then more := true; end if;
          end if;
        end loop;
        exit when not more;
      end loop;
      exit when rnd > 3;
      -- まだ足りない国（まわりを囲まれている）は、首都にいちばん近い空いた陸地に飛び地をつくって、そこから広げる
      more := false;
      for r in select t.id, n.cap from _mt t join public.kb_nations n on n.id = t.id
                where (select count(*) from public.kb_cells c where c.nation_id = t.id) < t.tgt order by t.id loop
        select l.i into v_c from public.kb_land l where l.i >= 0 and l.i < 23940 and l.isle is null
           and not exists (select 1 from public.kb_cells c where c.i = l.i)
         order by (l.i / 190 - r.cap / 190)^2 + (l.i % 190 - r.cap % 190)^2, l.i limit 1;
        if v_c is not null then
          insert into public.kb_cells(i, nation_id) values (v_c, r.id);
          update public.kb_nations set ex = array_append(ex, v_c) where id = r.id;
          more := true;
        end if;
      end loop;
      exit when not more;
    end loop;
    for r in select id from _mt order by id loop perform public._kb_unswallow(r.id); end loop;
    insert into public.kb_log(to_id, k, txt) select p.id, 't', '🗺 本土が広がりました（海だったところが陸地に）。足りなかった領地は、新しい土地へ広がりました' from public.kb_players p;
    insert into public.kb_meta values ('mainland-2');
  end if;
end $$;

-- ---------- 本土を約2倍にする（一度だけ）：本土を南へ100行のばし（横190・縦226）、角の丸い四角に近い形の陸地にする。
-- 区画1にあった島（島1）は区画9へ移す（地図の上の位置・海上鉄道・領地はそのまま）。島3は、広がった本土と重ならないよう南へずらす ----------
do $$
begin
  if not exists (select 1 from public.kb_meta where k = 'mainland-3') then
    perform set_config('kb.dl', 'infinity', true);
    if exists (select 1 from public.kb_isles where id = 1) and not exists (select 1 from public.kb_isles where id = 9) then
      insert into public.kb_isles(id, c, ox, oy, cells) select 9, c, ox, oy, array(select x + 152000 from unnest(cells) x order by 1) from public.kb_isles where id = 1;
      update public.kb_buildings set slot = 9, rb = rb + 152000 where kind = 'rail' and slot = 1;
      insert into public.kb_land(i, isle) select i + 152000, isle from public.kb_land where i between 23940 and 42939;
      update public.kb_cells set i = i + 152000 where i between 23940 and 42939;
      delete from public.kb_land where i between 23940 and 42939;
      update public.kb_nations set ex = array(select case when e between 23940 and 42939 then e + 152000 else e end from unnest(ex) e) where ex <> '{}';
      delete from public.kb_isles where id = 1;
    end if;
    update public.kb_isles set oy = 260 where id = 3;
    insert into public.kb_land(i)
    select y*190 + x from generate_series(0,189) x, generate_series(0,225) y
     where power(abs(x-94.5)/91.5, 4) + power(abs(y-112.5)/110.0, 4) + 0.05*sin(x*0.21) + 0.05*cos(y*0.19) + 0.04*sin((x-y)*0.16) < 1.0
    on conflict do nothing;
    insert into public.kb_log(to_id, k, txt) select p.id, 't', '🗺 本土が約2倍に広がりました（南へ大きくのびました）' from public.kb_players p;
    insert into public.kb_meta values ('mainland-3');
  end if;
end $$;

-- ---------- 島をなくし、本土を世界地図のかたちにする（一度だけ）----------
-- 海上鉄道はすべてなくし、代金（400両）を持ち主に返す。島にあった領地は本土に戻す（国の広さは変わらない）。
-- 地図は横760・縦291（太平洋を真ん中にした世界地図。南極はのぞく）。陸地は約69500マス。
-- 陸地は [そのマス番号, 横に続く長さ, その陸地の広さ] の組で並べたもの。国は大きい順に、広い大陸の上で、たがいに離れた場所に首都を置き直し、みんな少しずつ順番に元の広さまで広げる
do $$
declare r record; more boolean; kk int; v_c int; rnd int := 0;
  rn int[] := '{76,5,134,83,1,134,86,4,134,92,18,134,246,18,41302,609,20,23336,630,32,23336,675,85,23336,836,29,134,1012,12,41302,1027,3,41302,1350,5,23336,1369,46,23336,1419,3,23336,1434,86,23336,1598,26,134,1778,17,41302,2112,11,23336,2126,6,23336,2135,40,23336,2179,3,23336,2185,95,23336,2360,13,134,2376,8,134,2544,11,41302,2856,6,23336,2872,11,23336,2886,6,23336,2898,36,23336,2939,101,23336,3122,10,134,3138,6,134,3306,9,41302,3611,10,23336,3637,6,23336,3648,4,23336,3660,28,23336,3701,99,23336,3883,7,134,3900,3,134,4066,10,41302,4362,6,23336,4371,1,23336,4375,6,23336,4390,2,23336,4398,5,23336,4409,3,23336,4420,28,23336,4463,97,23336,4645,4,134,4753,5,118,4826,13,41302,5119,9,23336,5131,1,23336,5135,1,23336,5140,1,23336,5150,2,23336,5158,5,23336,5169,6,23336,5180,28,23336,5223,97,23336,5509,9,118,5583,28,41302,5875,17,23336,5895,1,23336,5900,4,23336,5910,5,23336,5918,8,23336,5930,37,23336,5987,93,23336,6258,15,118,6329,44,41302,6423,10,41302,6634,22,23336,6660,27,23336,6690,36,23336,6750,1,23336,6765,75,23336,7015,10,118,7081,52,41302,7179,20,41302,7395,2,23336,7402,31,23336,7436,1,23336,7440,7,23336,7450,5,23336,7458,27,23336,7529,71,23336,7771,10,118,7836,55,41302,7943,14,41302,8155,2,23336,8162,27,23336,8192,1,23336,8201,5,23336,8209,6,23336,8218,27,23336,8291,69,23336,8530,8,118,8595,56,41302,8709,6,41302,8915,2,23336,8922,7,23336,8932,6,23336,8947,2,23336,8961,5,23336,8971,4,23336,8978,27,23336,9053,67,23336,9288,8,118,9355,56,41302,9469,6,41302,9670,19,23336,9707,2,23336,9721,5,23336,9731,10,23336,9744,21,23336,9814,66,23336,10047,7,118,10103,80,41302,10193,5,41302,10230,5,41302,10430,19,23336,10467,5,23336,10479,9,23336,10491,10,23336,10504,25,23336,10575,65,23336,10805,7,118,10841,3,41302,10863,82,41302,10953,12,41302,10990,5,41302,11190,22,23336,11224,8,23336,11239,9,23336,11251,9,23336,11264,28,23336,11335,65,23336,11564,6,118,11598,8,41302,11611,1,41302,11623,102,41302,11750,8,41302,11949,43,23336,11996,19,23336,12024,28,23336,12095,65,23336,12322,8,118,12358,8,41302,12371,1,41302,12376,110,41302,12507,22,41302,12707,45,23336,12760,15,23336,12783,32,23336,12855,65,23336,13081,9,118,13117,129,41302,13252,2,41302,13267,22,41302,13470,9,23336,13482,30,23336,13522,13,23336,13543,34,23336,13615,65,23336,13844,8,118,13874,133,41302,14011,42,41302,14161,3,23336,14232,3,23336,14243,29,23336,14289,8,23336,14304,38,23336,14377,62,23336,14544,11,41302,14606,8,118,14634,196,41302,14915,16,23336,14993,2,23336,15003,31,23336,15049,8,23336,15064,43,23336,15137,62,23336,15299,19,41302,15376,3,41302,15394,197,41302,15672,29,23336,15742,2,23336,15753,2,23336,15766,32,23336,15809,10,23336,15827,43,23336,15897,63,23336,16052,30,41302,16136,7,41302,16154,197,41302,16367,18,41302,16429,45,23336,16494,11,23336,16509,1,23336,16513,3,23336,16526,34,23336,16566,13,23336,16592,13,23336,16609,22,23336,16657,63,23336,16809,37,41302,16875,3,41302,16896,14,41302,16914,237,41302,17188,52,23336,17246,35,23336,17286,32,23336,17324,17,23336,17352,9,23336,17371,21,23336,17419,61,23336,17564,48,41302,17635,3,41302,17645,2,41302,17655,259,41302,17942,136,23336,18083,24,23336,18112,9,23336,18131,21,23336,18180,59,23336,18324,50,41302,18386,4,41302,18395,282,41302,18702,136,23336,18843,24,23336,18872,9,23336,18891,21,23336,18940,53,23336,19084,54,41302,19146,5,41302,19155,286,41302,19464,134,23336,19603,38,23336,19650,26,23336,19700,45,23336,19844,56,41302,19905,6,41302,19914,289,41302,20224,177,23336,20410,4,23336,20417,21,23336,20459,43,23336,20602,58,41302,20665,305,41302,20984,176,23336,21177,25,23336,21219,42,23336,21298,1,93,21360,372,41302,21744,174,23336,21937,26,23336,21980,40,23336,22043,4,93,22050,12,93,22120,46,41302,22170,324,41302,22500,177,23336,22696,25,23336,22740,37,23336,22802,22,93,22879,21,41302,22904,22,41302,22930,321,41302,23259,178,23336,23456,23,23336,23501,29,23336,23565,19,93,23637,21,41302,23664,22,41302,23690,303,41302,24002,7,41302,24021,176,23336,24208,31,23336,24262,26,23336,24326,17,93,24396,22,41302,24424,23,41302,24450,300,41302,24765,4,41302,24782,8,23336,24793,167,23336,24968,29,23336,25023,25,23336,25086,13,93,25154,24,41302,25183,327,41302,25546,4,23336,25553,168,23336,25728,1,23336,25739,18,23336,25784,23,23336,25850,5,93,25911,359,41302,26306,4,23336,26313,149,23336,26469,14,23336,26488,1,23336,26501,16,23336,26544,23,23336,26669,24,41302,26697,334,41302,27066,155,23336,27232,8,23336,27248,1,23336,27261,15,23336,27305,21,23336,27427,24,41302,27457,335,41302,27825,153,23336,27996,4,23336,28008,1,23336,28021,15,23336,28067,17,23336,28184,26,41302,28218,326,41302,28583,154,23336,28756,2,23336,28768,14,23336,28788,8,23336,28828,16,23336,28943,26,41302,28978,323,41302,29342,154,23336,29528,14,23336,29555,1,23336,29589,15,23336,29703,26,41302,29738,285,41302,30030,28,41302,30102,152,23336,30288,14,23336,30350,13,23336,30463,26,41302,30498,284,41302,30791,25,41302,30862,38,23336,30903,111,23336,31048,18,23336,31111,12,23336,31224,28,41302,31259,281,41302,31551,15,41302,31571,2,41302,31621,39,23336,31667,106,23336,31808,18,23336,31836,1,23336,31877,5,23336,31984,29,41302,32020,280,41302,32311,9,41302,32381,2,23336,32386,31,23336,32435,98,23336,32568,18,23336,32595,2,23336,32639,2,23336,32744,28,41302,32780,267,41302,33052,8,41302,33071,9,41302,33151,24,23336,33198,95,23336,33328,18,23336,33354,4,23336,33505,8,41302,33516,14,41302,33540,253,41302,33812,2,41302,33830,10,41302,33911,20,23336,33961,92,23336,34087,21,23336,34114,6,23336,34242,4,41302,34265,8,41302,34276,12,41302,34299,252,41302,34588,9,41302,34679,12,23336,34723,93,23336,34848,32,23336,34998,8,41302,35031,2,41302,35036,12,41302,35059,251,41302,35345,12,41302,35439,12,23336,35485,92,23336,35610,32,23336,35759,10,41302,35791,4,41302,35798,10,41302,35818,250,41302,36104,13,41302,36199,12,23336,36246,92,23336,36371,31,23336,36520,8,41302,36551,4,41302,36558,10,41302,36578,248,41302,36863,14,41302,36958,4,23336,36967,2,23336,37007,96,23336,37131,32,23336,37280,8,41302,37310,5,41302,37318,10,41302,37337,248,41302,37622,16,41302,37715,4,23336,37768,99,23336,37891,32,23336,38040,8,41302,38070,5,41302,38078,6,41302,38097,247,41302,38381,16,41302,38474,4,23336,38531,97,23336,38644,2,23336,38651,33,23336,38800,9,41302,38830,13,41302,38857,247,41302,39141,14,41302,39291,101,23336,39405,1,23336,39410,35,23336,39555,15,41302,39591,11,41302,39617,247,41302,39901,14,41302,40051,108,23336,40165,43,23336,40315,6,41302,40325,6,41302,40351,11,41302,40368,4,41302,40375,249,41302,40661,14,41302,40812,107,23336,40925,46,23336,41072,9,41302,41085,7,41302,41111,11,41302,41125,263,41302,41394,1,41302,41422,9,41302,41572,107,23336,41685,46,23336,41832,8,41302,41845,8,41302,41868,282,41302,42154,1,41302,42182,8,41302,42332,107,23336,42446,48,23336,42592,8,41302,42603,10,41302,42624,291,41302,42942,8,41302,43093,2,23336,43099,102,23336,43206,49,23336,43352,8,41302,43363,13,41302,43383,292,41302,43702,6,41302,43854,1,23336,43860,102,23336,43966,49,23336,44112,7,41302,44123,13,41302,44142,293,41302,44463,4,41302,44622,100,23336,44726,49,23336,44871,5,41302,44882,14,41302,44901,294,41302,45223,4,41302,45382,100,23336,45486,49,23336,45642,14,41302,45659,291,41302,45953,3,41302,45983,2,41302,46142,153,23336,46402,308,41302,46713,3,41302,46902,146,23336,47051,4,23336,47162,3,41302,47169,301,41302,47473,3,41302,47663,144,23336,47811,4,23336,47929,301,41302,48233,4,41302,48424,138,23336,48571,4,23336,48689,300,41302,48993,4,41302,49186,136,23336,49330,9,23336,49449,300,41302,49752,3,41302,49948,129,23336,50089,10,23336,50203,306,41302,50512,2,41302,50710,127,23336,50849,11,23336,50963,305,41302,51272,2,41302,51470,126,23336,51608,12,23336,51727,300,41302,52032,2,41302,52230,126,23336,52368,1,23336,52372,10,23336,52488,298,41302,52792,3,41302,52991,125,23336,53135,1,23336,53139,2,23336,53249,80,41302,53332,26,41302,53364,181,41302,53552,4,41302,53751,127,23336,53884,1,23336,54010,67,41302,54081,8,41302,54092,24,41302,54124,180,41302,54312,1,41302,54511,135,23336,54770,66,41302,54842,7,41302,54852,22,41302,54884,179,41302,55072,1,41302,55271,134,23336,55530,66,41302,55603,30,41302,55641,181,41302,55832,1,41302,56031,132,23336,56290,31,41302,56324,30,41302,56363,3,41302,56372,21,41302,56401,180,41302,56592,2,41302,56791,129,23336,57050,31,41302,57085,28,41302,57134,19,41302,57159,180,41302,57352,4,41302,57551,116,23336,57673,4,23336,57796,1,41302,57810,19,41302,57832,9,41302,57846,27,41302,57896,17,41302,57920,179,41302,58111,8,41302,58311,114,23336,58433,3,23336,58554,26,41302,58584,3,41302,58592,10,41302,58608,24,41302,58657,16,41302,58681,176,41302,58869,11,41302,59070,114,23336,59313,27,41302,59352,10,41302,59370,22,41302,59420,14,41302,59443,167,41302,59613,2,41302,59629,8,41302,59830,114,23336,60074,26,41302,60111,2,41302,60117,6,41302,60132,20,41302,60180,14,41302,60203,166,41302,60388,8,41302,60590,114,23336,60834,25,41302,60871,2,41302,60878,9,41302,60894,18,41302,60922,5,41302,60940,15,41302,60963,164,41302,61148,3,41302,61350,114,23336,61594,24,41302,61631,2,41302,61640,7,41302,61654,19,41302,61679,11,41302,61700,16,41302,61724,163,41302,61908,3,41302,62110,112,23336,62354,21,41302,62390,3,41302,62402,8,41302,62414,63,41302,62484,163,41302,62668,3,41302,62870,109,23336,63114,20,41302,63150,3,41302,63164,7,41302,63174,9,41302,63188,51,41302,63244,161,41302,63428,4,41302,63630,107,23336,63874,19,41302,63910,3,41302,63926,16,41302,63948,49,41302,64004,142,41302,64149,14,41302,64188,4,41302,64391,106,23336,64633,20,41302,64670,3,41302,64686,3,41302,64695,7,41302,64708,49,41302,64765,140,41302,64909,3,41302,64917,6,41302,64948,5,41302,65151,105,23336,65393,20,41302,65431,1,41302,65446,3,41302,65456,6,41302,65468,48,41302,65526,138,41302,65669,1,41302,65677,6,41302,65708,4,41302,65912,102,23336,66153,20,41302,66206,2,41302,66217,7,41302,66229,47,41302,66286,138,41302,66437,7,41302,66467,5,41302,66672,102,23336,66914,18,41302,66959,8,41302,66978,6,41302,66989,47,41302,67046,138,41302,67196,9,41302,67227,4,41302,67433,101,23336,67674,17,41302,67719,6,41302,67738,4,41302,67750,47,41302,67806,138,41302,67947,2,41302,67959,6,41302,67986,5,41302,68194,99,23336,68434,15,41302,68472,2,41302,68482,3,41302,68498,3,41302,68511,48,41302,68566,146,41302,68719,7,41302,68741,10,41302,68955,98,23336,69199,5,41302,69218,18,41302,69260,1,41302,69271,198,41302,69479,7,41302,69501,9,41302,69715,98,23336,69960,4,41302,69973,23,41302,70031,1,41302,70035,1,41302,70041,4,41302,70048,179,41302,70239,7,41302,70260,10,41302,70476,97,23336,70720,4,41302,70731,25,41302,70801,4,41302,70808,178,41302,70999,7,41302,71017,13,41302,71237,96,23336,71480,36,41302,71561,4,41302,71568,178,41302,71759,7,41302,71772,17,41302,71998,93,23336,72239,37,41302,72321,2,41302,72328,178,41302,72519,3,41302,72531,14,41302,72758,93,23336,72999,37,41302,73088,179,41302,73279,1,41302,73289,12,41302,73521,88,23336,73757,39,41302,73848,179,41302,74039,1,41302,74048,12,41302,74283,84,23336,74515,42,41302,74607,181,41302,74799,1,41302,74807,7,41302,75044,82,23336,75274,48,41302,75338,2,41302,75367,181,41302,75567,7,41302,75805,80,23336,76033,52,41302,76096,6,41302,76126,183,41302,76328,3,41302,76566,77,23336,76793,52,41302,76855,11,41302,76886,184,41302,77088,2,41302,77326,76,23336,77552,54,41302,77615,15,41302,77637,3,41302,77645,185,41302,77848,2,41302,78087,74,23336,78312,58,41302,78375,215,41302,78847,4,23336,78854,67,23336,79072,278,41302,79608,3,23336,79614,67,23336,79832,278,41302,80368,3,23336,80374,51,23336,80432,9,23336,80591,124,41302,80719,151,41302,81129,45,23336,81177,8,23336,81197,5,23336,81350,125,41302,81480,150,41302,81891,41,23336,81944,1,23336,81958,4,23336,82109,126,41302,82240,150,41302,82651,39,23336,82718,5,23336,82867,129,41302,83001,147,41302,83411,37,23336,83478,5,23336,83625,100,41302,83728,28,41302,83763,145,41302,84170,37,23336,84238,5,23336,84384,101,41302,84488,29,41302,84524,143,41302,84931,36,23336,84998,6,23336,85144,101,41302,85249,29,41302,85286,140,41302,85694,4,23336,85701,26,23336,85759,5,23336,85902,103,41302,86010,29,41302,86049,137,41302,86455,3,23336,86462,26,23336,86520,4,23336,86662,104,41302,86770,32,41302,86809,136,41302,87216,2,23336,87222,26,23336,87281,3,23336,87421,105,41302,87531,31,41302,87569,4,41302,87581,9,41302,87593,111,41302,87976,3,23336,87984,23,23336,88042,1,23336,88181,106,41302,88291,31,41302,88328,5,41302,88354,110,41302,88736,3,23336,88745,22,23336,88940,107,41302,89052,30,41302,89087,6,41302,89115,107,41302,89497,2,23336,89506,21,23336,89699,109,41302,89814,40,41302,89875,106,41302,90267,20,23336,90459,109,41302,90574,43,41302,90637,102,41302,91028,19,23336,91218,110,41302,91335,43,41302,91398,100,41302,91789,18,23336,91836,8,48,91978,112,41302,92095,44,41302,92159,95,41302,92549,18,23336,92595,11,48,92737,114,41302,92855,44,41302,92919,45,41302,92967,44,41302,93310,17,23336,93363,6,48,93497,114,41302,93615,43,41302,93680,37,41302,93727,41,41302,94070,17,23336,94105,4,23336,94126,4,48,94257,114,41302,94376,41,41302,94441,35,41302,94487,32,41302,94524,3,41302,94830,17,23336,94862,8,23336,94887,6,48,95018,113,41302,95136,41,41302,95206,30,41302,95248,30,41302,95284,3,41302,95590,18,23336,95622,7,23336,95649,6,48,95778,113,41302,95898,37,41302,95966,29,41302,96009,28,41302,96044,3,41302,96350,19,23336,96382,6,23336,96409,7,48,96538,114,41302,96659,36,41302,96726,27,41302,96770,26,41302,96803,4,41302,97111,18,23336,97141,7,23336,97176,9,39,97298,114,41302,97419,36,41302,97487,25,41302,97530,26,41302,97562,4,41302,97872,18,23336,97900,8,23336,97936,11,39,98059,114,41302,98180,33,41302,98247,24,41302,98292,24,41302,98322,4,41302,98634,18,23336,98657,11,23336,98696,12,39,98819,115,41302,98940,32,41302,99007,23,41302,99052,25,41302,99107,4,135,99395,32,23336,99456,7,39,99579,116,41302,99701,29,41302,99767,22,41302,99812,26,41302,99867,4,135,100158,29,23336,100338,117,41302,100462,27,41302,100527,20,41302,100572,27,41302,100627,4,135,100920,27,23336,101098,117,41302,101223,23,41302,101287,20,41302,101332,28,41302,101387,4,135,101682,25,23336,101858,118,41302,101983,20,41302,102048,17,41302,102092,4,41302,102099,22,41302,102147,4,135,102445,22,23336,102618,118,41302,102743,20,41302,102808,16,41302,102859,23,41302,102906,4,135,103208,3,23336,103215,20,23336,103377,120,41302,103503,19,41302,103569,13,41302,103619,24,41302,103666,4,135,103976,20,23336,104136,123,41302,104263,16,41302,104329,13,41302,104379,24,41302,104426,4,135,104737,20,23336,104897,123,41302,105023,13,41302,105090,12,41302,105140,23,41302,105187,3,135,105498,19,23336,105657,137,41302,105850,12,41302,105900,24,41302,105947,7,135,106260,17,23336,106417,135,41302,106610,12,41302,106660,24,41302,106707,7,135,107024,13,23336,107177,131,41302,107371,11,41302,107421,23,41302,107468,1,135,107473,2,135,107788,9,23336,107937,127,41302,108131,11,41302,108181,3,41302,108188,16,41302,108228,1,135,108233,4,135,108549,7,23336,108698,126,41302,108892,10,41302,108941,3,41302,108949,14,41302,108993,5,135,109310,6,23336,109340,3,23336,109460,124,41302,109598,3,41302,109652,9,41302,109701,2,41302,109710,13,41302,109750,8,135,110071,5,23336,110099,8,23336,110221,124,41302,110352,9,41302,110413,8,41302,110461,2,41302,110470,12,41302,110510,7,135,110831,5,23336,110856,13,23336,110982,139,41302,111173,8,41302,111221,2,41302,111232,8,41302,111270,7,135,111592,5,23336,111613,20,23336,111638,6,23336,111743,137,41302,111934,7,41302,111981,2,41302,111994,4,41302,112031,4,135,112352,5,23336,112373,31,23336,112504,136,41302,112694,7,41302,112741,2,41302,112754,4,41302,112791,4,135,113114,4,23336,113133,31,23336,113265,135,41302,113454,10,41302,113500,4,41302,113514,2,41302,113552,3,135,113558,1,135,113876,3,23336,113883,5,23336,113892,32,23336,114025,134,41302,114215,3,41302,114221,3,41302,114260,4,41302,114274,1,41302,114312,7,135,114636,48,23336,114785,134,41302,114976,1,41302,114981,4,41302,115020,5,41302,115072,8,135,115399,5,23336,115407,40,23336,115546,132,41302,115741,4,41302,115782,3,41302,115831,9,135,116161,3,23336,116167,42,23336,116307,131,41302,116501,5,41302,116543,2,41302,116594,6,135,116922,1,23336,116928,41,23336,117069,128,41302,117261,5,41302,117303,4,41302,117339,1,272,117354,4,135,117689,41,23336,117830,127,41302,118022,3,41302,118064,4,41302,118098,3,272,118115,3,135,118449,43,23336,118591,24,41302,118623,93,41302,118825,4,41302,118858,4,272,118876,2,135,119209,49,23336,119353,19,41302,119384,91,41302,119574,2,41302,119585,6,41302,119617,7,272,119969,52,23336,120114,6,41302,120127,2,41302,120144,91,41302,120334,5,41302,120345,6,41302,120375,8,272,120729,53,23336,120876,2,41302,120905,3,41302,120911,83,41302,121095,5,41302,121105,6,41302,121133,10,272,121489,55,23336,121671,82,41302,121856,5,41302,121865,6,41302,121893,8,272,122249,56,23336,122431,81,41302,122617,14,41302,122652,9,272,123009,56,23336,123193,78,41302,123378,13,41302,123410,11,272,123769,56,23336,123953,77,41302,124139,13,41302,124168,14,272,124527,59,23336,124713,76,41302,124899,14,41302,124927,15,272,125287,59,23336,125473,74,41302,125659,14,41302,125683,19,272,125716,1,91,126046,61,23336,126233,73,41302,126418,14,41302,126443,21,272,126468,2,91,126475,2,91,126805,62,23336,126993,72,41302,127182,10,41302,127203,18,272,127225,11,91,127564,63,23336,127753,71,41302,127942,10,41302,127963,18,272,127985,2,91,127991,2,91,128324,64,23336,128512,71,41302,128702,10,41302,128723,18,272,128745,2,91,128751,2,91,128768,2,337,129083,67,23336,129271,71,41302,129462,10,41302,129484,17,272,129505,2,91,129511,2,91,129528,8,337,129843,71,23336,130032,69,41302,130225,8,41302,130245,15,272,130265,8,91,130288,8,337,130602,74,23336,130792,69,41302,130985,12,41302,131005,14,272,131025,6,91,131051,5,337,131060,5,337,131362,76,23336,131553,66,41302,131746,11,41302,131765,14,272,131784,7,91,131812,4,337,131820,7,337,132122,77,23336,132314,64,41302,132506,15,41302,132525,14,272,132544,7,91,132572,5,337,132580,11,337,132882,81,23336,133075,63,41302,133267,10,41302,133280,1,41302,133289,9,272,133304,7,91,133332,22,337,133642,88,23336,133836,61,41302,134028,8,41302,134054,4,272,134065,6,91,134093,23,337,134402,89,23336,134597,60,41302,134789,7,41302,134815,1,272,134825,7,91,134857,22,337,134895,1,337,135161,91,23336,135357,59,41302,135550,6,41302,135585,8,91,135620,20,337,135653,3,337,135921,93,23336,136118,57,41302,136312,4,41302,136345,2,91,136351,2,91,136382,19,337,136412,2,337,136681,96,23336,136878,57,41302,137073,3,41302,137105,2,91,137111,1,91,137144,17,337,137166,8,337,137442,96,23336,137639,56,41302,137836,3,89,137905,27,337,138202,97,23336,138399,56,41302,138596,6,89,138665,20,337,138963,96,23336,139160,56,41302,139356,17,89,139425,20,337,139724,95,23336,139920,56,41302,140118,15,89,140185,20,337,140485,94,23336,140680,56,41302,140884,10,89,140944,21,337,141245,94,23336,141440,56,41302,141648,20,89,141704,2,337,141709,7,337,141721,5,337,142006,93,23336,142200,56,41302,142418,12,89,142470,5,337,142482,4,337,142766,93,23336,142960,57,41302,143184,3,89,143233,1,337,143243,5,337,143527,91,23336,143721,56,41302,143944,3,89,144004,5,337,144287,90,23336,144481,57,41302,144767,3,337,145048,88,23336,145242,56,41302,145808,87,23336,146002,56,41302,146273,1,3131,146569,85,23336,146762,56,41302,147008,2,3131,147013,1,3131,147033,1,3131,147330,84,23336,147522,56,41302,147768,12,3131,147792,3,3131,148090,83,23336,148281,57,41302,148356,2,231,148528,13,3131,148552,4,3131,148851,82,23336,149040,58,41302,149116,2,231,149288,13,3131,149312,4,3131,149611,80,23336,149799,60,41302,149875,4,231,150047,14,3131,150071,5,3131,150372,79,23336,150559,60,41302,150634,5,231,150799,3,3131,150806,16,3131,150831,5,3131,151132,79,23336,151319,60,41302,151394,5,231,151557,6,3131,151566,14,3131,151591,7,3131,151892,79,23336,152078,61,41302,152152,7,231,152317,23,3131,152351,8,3131,152653,78,23336,152838,60,41302,152911,8,231,153076,24,3131,153111,9,3131,153414,77,23336,153598,60,41302,153669,9,231,153835,27,3131,153871,9,3131,154176,75,23336,154358,59,41302,154427,11,231,154594,30,3131,154631,9,3131,154938,72,23336,155118,58,41302,155186,12,231,155351,35,3131,155390,11,3131,155700,70,23336,155877,56,41302,155946,11,231,156111,36,3131,156150,11,3131,156462,68,23336,156637,54,41302,156706,11,231,156871,50,3131,157222,68,23336,157398,53,41302,157466,11,231,157630,51,3131,157984,65,23336,158159,51,41302,158226,11,231,158390,52,3131,158744,65,23336,158919,49,41302,158986,10,231,159149,54,3131,159504,65,23336,159680,47,41302,159746,10,231,159907,58,3131,160264,65,23336,160440,47,41302,160506,10,231,160663,64,3131,161024,64,23336,161201,46,41302,161266,9,231,161419,68,3131,161784,63,23336,161961,46,41302,162025,10,231,162177,71,3131,162544,63,23336,162722,45,41302,162784,11,231,162936,72,3131,163304,62,23336,163483,45,41302,163544,10,231,163693,76,3131,164064,62,23336,164243,45,41302,164304,10,231,164453,78,3131,164824,60,23336,165003,45,41302,165065,9,231,165213,78,3131,165584,57,23336,165763,45,41302,165825,8,231,165973,79,3131,166344,54,23336,166523,45,41302,166585,8,231,166732,81,3131,167104,51,23336,167283,44,41302,167345,8,231,167492,82,3131,167864,49,23336,168044,42,41302,168106,6,231,168253,82,3131,168624,48,23336,168804,39,41302,168867,3,231,169013,83,3131,169384,47,23336,169564,38,41302,169773,83,3131,170143,47,23336,170324,38,41302,170533,83,3131,170903,47,23336,171085,37,41302,171293,83,3131,171663,47,23336,171845,37,41302,172053,83,3131,172423,47,23336,172606,36,41302,172814,83,3131,173183,47,23336,173366,36,41302,173574,83,3131,173942,48,23336,174128,33,41302,174335,82,3131,174702,47,23336,174888,31,41302,175095,82,3131,175462,46,23336,175649,30,41302,175855,82,3131,176222,45,23336,176409,29,41302,176615,81,3131,176982,45,23336,177169,28,41302,177376,80,3131,177741,45,23336,177930,27,41302,178136,80,3131,178501,45,23336,178691,24,41302,178897,79,3131,179262,41,23336,179451,23,41302,179657,27,3131,179692,43,3131,180022,41,23336,180211,22,41302,180417,21,3131,180456,39,3131,180782,40,23336,180971,21,41302,181177,19,3131,181216,37,3131,181541,41,23336,181731,19,41302,181937,18,3131,181977,36,3131,182301,40,23336,182492,15,41302,182695,19,3131,182738,34,3131,183061,39,23336,183253,6,41302,183456,9,3131,183498,34,3131,183821,38,23336,184218,5,3131,184259,32,3131,184580,37,23336,185021,30,3131,185098,3,146,185340,33,23336,185781,3,3131,185787,23,3131,185859,2,146,186099,34,23336,186548,22,3131,186620,2,146,186859,34,23336,187308,22,3131,187381,3,146,187618,35,23336,188068,21,3131,188142,2,146,188378,35,23336,188829,20,3131,188902,3,146,188908,2,146,189137,35,23336,189591,13,3131,189662,7,146,189898,33,23336,190355,2,3131,190360,3,3131,190421,8,146,190658,31,23336,191180,7,146,191418,24,23336,191940,7,146,192178,24,23336,192645,1,38,192700,6,146,192937,24,23336,193405,1,38,193460,5,146,193697,24,23336,194158,8,38,194216,9,146,194457,24,23336,194918,8,38,194976,8,146,195217,22,23336,195679,7,38,195735,5,146,195976,23,23336,196439,6,38,196494,5,146,196736,23,23336,197200,5,38,197253,6,146,197496,20,23336,197961,2,38,198011,7,146,198256,20,23336,198769,9,146,199016,19,23336,199527,8,146,199776,19,23336,200286,8,146,200536,18,23336,201045,9,146,201296,16,23336,201805,8,146,202055,16,23336,202565,7,146,202814,17,23336,203573,18,23336,204334,20,23336,205094,20,23336,205854,19,23336,206613,19,23336,207373,17,23336,208133,17,23336,208894,15,23336,209655,12,23336,210415,12,23336,211175,12,23336,211934,14,23336,212696,12,23336,213457,11,23336,214217,12,23336,214978,12,23336,215741,11,23336,216502,13,23336,217265,6,23336}';
begin
  if not exists (select 1 from public.kb_meta where k = 'worldmap-1') then
    perform set_config('kb.dl', 'infinity', true);
    for r in select b.owner, count(*)::int as n from public.kb_buildings b where b.kind = 'rail' group by b.owner loop
      update public.kb_players set spent = spent - 400 * r.n where id = r.owner;
      insert into public.kb_log(to_id, k, txt) values (r.owner, 't', '🚆 島がなくなったため、海上鉄道の代金 ' || 400 * r.n || '両を返しました。島にあった領地は、本土に戻りました');
    end loop;
    delete from public.kb_buildings where kind = 'rail';
    delete from public.kb_isles;
    delete from public.kb_cells;
    delete from public.kb_land;
    insert into public.kb_land(i, g)
    select rn[j] + x, rn[j + 2] from generate_series(1, array_length(rn, 1), 3) j, generate_series(0, rn[j + 1] - 1) x;
    update public.kb_nations set ex = '{}', cap = null;
    create temp table _wt on commit drop as
      select q.id, greatest(1, coalesce((select sum(public._kb_ce(p)) from public.kb_players p where p.nation_id = q.id), 0) + q.delta) as tgt
        from public.kb_nations q where exists (select 1 from public.kb_players p where p.nation_id = q.id);
    -- 首都の候補：広い大陸の上で、まわり（6マス先の8方向）も陸地のマスから、無作為に4000マス
    create temp table _wc on commit drop as
      select l.i from public.kb_land l where l.g >= 2000 and (l.i % 760) between 6 and 753
         and (select count(*) from public.kb_land o where o.i in (l.i - 6, l.i + 6, l.i - 4560, l.i + 4560, l.i - 4566, l.i + 4566, l.i - 4554, l.i + 4554)) = 8
       order by random() limit 4000;
    -- 大きい国から順に、すでに決めた首都からいちばん遠い候補を首都にする
    for r in select id, tgt from _wt order by tgt desc, id loop
      select f.i into v_c from _wc f where not exists (select 1 from public.kb_cells c where c.i = f.i)
       order by (select min((f.i / 760 - z.cap / 760)^2 + (f.i % 760 - z.cap % 760)^2) from public.kb_nations z where z.cap is not null) desc nulls first limit 1;
      update public.kb_nations set cap = v_c where id = r.id;
      insert into public.kb_cells(i, nation_id) values (v_c, r.id);
    end loop;
    -- すべての国をいっしょに少しずつ広げる（1回ごとに、となりの空いたマスのうち首都に近い4分の1まで。同じマスは首都に近い国のもの）
    loop
      rnd := rnd + 1;
      loop
        with need as (select t.id, t.tgt - count(c.i) as nd from _wt t left join public.kb_cells c on c.nation_id = t.id group by t.id, t.tgt having t.tgt > count(c.i)),
        cand as (select distinct on (x.i) x.i, x.nid, public._kb_d2(x.i, n.cap) as cost
                   from (select distinct m.i + o.d as i, m.nation_id as nid from public.kb_cells m join need on need.id = m.nation_id
                           cross join (values (-760), (760), (-1), (1)) o(d) where o.d in (-760, 760) or (m.i + o.d) / 760 = m.i / 760) x
                   join public.kb_land l on l.i = x.i join public.kb_nations n on n.id = x.nid
                  where not exists (select 1 from public.kb_cells c where c.i = x.i)
                  order by x.i, public._kb_d2(x.i, n.cap), x.nid),
        rk as (select cand.*, row_number() over (partition by nid order by cost, i) as rn, count(*) over (partition by nid) as cnt from cand)
        insert into public.kb_cells(i, nation_id)
        select rk.i, rk.nid from rk join need on need.id = rk.nid where rk.rn <= least(need.nd, greatest(1, rk.cnt / 4));
        get diagnostics kk = row_count;
        exit when kk = 0;
      end loop;
      exit when rnd > 30;
      -- まだ足りない国（まわりを囲まれている）は、首都にいちばん近い空いた陸地に飛び地をつくって、そこから広げる
      more := false;
      for r in select t.id, n.cap from _wt t join public.kb_nations n on n.id = t.id
                where (select count(*) from public.kb_cells c where c.nation_id = t.id) < t.tgt order by t.id loop
        select l.i into v_c from public.kb_land l where not exists (select 1 from public.kb_cells c where c.i = l.i)
         order by (l.i / 760 - r.cap / 760)^2 + (l.i % 760 - r.cap % 760)^2, l.i limit 1;
        if v_c is not null then
          insert into public.kb_cells(i, nation_id) values (v_c, r.id);
          update public.kb_nations set ex = array_append(ex, v_c) where id = r.id;
          more := true;
        end if;
      end loop;
      exit when not more;
    end loop;
    insert into public.kb_log(to_id, k, txt) select p.id, 't', '🌏 島がなくなり、本土が世界地図のかたちに広がりました。すべての国が新しい場所に移りました（国の広さはそのまま）' from public.kb_players p;
    insert into public.kb_meta values ('worldmap-1');
  end if;
end $$;
