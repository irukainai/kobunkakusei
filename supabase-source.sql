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
-- 地図は 横760×縦291 のマス目（世界地図のかたち。worldmap-1 で作る）。マス番号 i = y*1000 + x。（最初の陸地は、もとの 190×126 の地図）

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
            from (select y, x, y - b/1000 as y0, x - b%1000 as x0, least(1.0, sqrt((y - b/1000)^2 + (x - b%1000)^2) / 14) as f
                    from (select (a/1000)::float as y, (a%1000)::float as x) p) q) t;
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

-- 国を lim マスまで広げる。①首都に近い本土 ②飛び地のまわり の順。
-- まわりを他国に囲まれてどこにも広がれないときは、空いた陸地（ほかの国からいちばん離れたところ）に飛び地をつくる
-- （大きな国でも速いように、まず国のふちのとなりの空いた陸地だけを集めてから、距離を測る。p_isl は使わない）
create or replace function public._kb_grow(n bigint, lim int, p_isl boolean default true) returns int
language plpgsql as $$
declare k int; v_cap int; v_ex int[]; v_c int;
begin
  select cap, ex into v_cap, v_ex from kb_nations where id = n;
  with fr as materialized (
    select distinct m.i + o.d as i from kb_cells m cross join (values (-1000), (1000), (-1), (1)) o(d)
     where m.nation_id = n and (o.d in (-1000, 1000) or (m.i + o.d) / 1000 = m.i / 1000)
       and exists (select 1 from kb_land l where l.i = m.i + o.d)
       and not exists (select 1 from kb_cells c where c.i = m.i + o.d)),
  cand as materialized (
    select fr.i, _kb_d2(fr.i, v_cap) as dc, coalesce((select min(_kb_d2(fr.i, e)) from unnest(v_ex) e), 1e18) as de from fr),
  -- 首都に近いマスがあればそちらだけ、なければ飛び地のまわり。となりの空いたマスのうち、近いほうから4分の1ずつ（全部を一度に広げると、ひし形に角張る）
  pick as (select i, least(dc, de) as cost from cand where (dc <= de) = (select bool_or(dc <= de) from cand))
  insert into kb_cells(i, nation_id)
  select i, n from pick order by cost, i limit (select greatest(1, least(lim, count(*) / 4)) from pick);
  get diagnostics k = row_count;
  if k > 0 then return k; end if;
  -- 海に島を置ける場所が残っていれば、飛び地はつくらない（海上鉄道を買って島へ広げる）
  if exists (select 1 from kb_isles s where not exists (select 1 from kb_buildings b where b.slot = s.id)) then return 0; end if;
  select f.i into v_c from (select l.i from kb_land l where l.i >= 0 and l.i < 383000 and l.isle is null
                             and not exists (select 1 from kb_cells z where z.i = l.i) order by random() limit 150) f
   order by (select min((f.i / 1000 - z.cap / 1000)^2 + (f.i % 1000 - z.cap % 1000)^2) from kb_nations z where z.cap is not null and z.id <> n) desc nulls first limit 1;
  if v_c is null then return 0; end if;
  insert into kb_cells(i, nation_id) values (v_c, n);
  update kb_nations set ex = array_append(ex, v_c) where id = n;
  perform _kb_lg(n, null, null, 't', '🏝 ' || coalesce((select name from kb_nations where id = n), '国') || 'は、まわりを囲まれて広がれないため、離れた空き地に飛び地ができました');
  return 1;
end $$;

-- 土地が埋まって広がれない（面積が目標に届かない）のに、海に島を置ける場所があるなら、海上鉄道を買わなければならない
create or replace function public._kb_need_rail(n bigint) returns boolean
language sql stable as $$
  select false;   -- 海上鉄道（島）はなくなったので、買う必要はない
$$;

-- 国の中の空いた穴（海にも、ほかの国にも接していない空き地）を埋め、同じ数だけ首都から遠いマスをけずる
create or replace function public._kb_fill(n bigint) returns int
language plpgsql as $$
declare k int; v_cap int;
begin
  select cap into v_cap from kb_nations where id = n;
  with recursive o(i) as (
    select l.i from kb_land l where l.i >= 0 and l.i < 383000 and not exists (select 1 from kb_cells c where c.i = l.i)
       and exists (select 1 from (values (-1000), (1000), (-1), (1)) d(d)
                     left join kb_land q on q.i = l.i + d.d and q.i < 383000
                     left join kb_cells c on c.i = l.i + d.d
                    where not (d.d in (-1000, 1000) or (l.i + d.d) / 1000 = l.i / 1000) or q.i is null or c.nation_id <> n)
    union
    select l.i from o cross join (values (-1000), (1000), (-1), (1)) d(d)
      join kb_land l on l.i = o.i + d.d
     where (d.d in (-1000, 1000) or (o.i + d.d) / 1000 = o.i / 1000) and l.i < 383000
       and not exists (select 1 from kb_cells c where c.i = l.i))
  -- 外とつながらない空き地は、まわりがすべてこの国なので、穴として埋める
  insert into kb_cells(i, nation_id)
  select h.i, n from (select l.i from kb_land l where l.i >= 0 and l.i < 383000 and not exists (select 1 from kb_cells c where c.i = l.i)
                      except select o.i from o) h;
  get diagnostics k = row_count;
  if k > 0 then
    delete from kb_cells where i in (
      select i from kb_cells where nation_id = n and i <> v_cap and i < 383000 order by _kb_d2(i, v_cap) desc, i desc limit k);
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
    select distinct o.nation_id from kb_cells a cross join (values (-1000), (1000), (-1), (1)) d(d)
      join kb_cells o on o.i = a.i + d.d
     where a.nation_id = n and a.i < 383000 and o.nation_id <> n and (d.d in (-1000, 1000) or (a.i + d.d) / 1000 = a.i / 1000)
  loop
    -- 引っ越しさせるのは小さな国だけ（大きな国は、海と1つの国にしか接していなくても動かさない）
    if (select count(*) from kb_cells where nation_id = m) <= 200 and not exists (
      select 1 from kb_cells x cross join (values (-1000), (1000), (-1), (1)) d(d)
        join kb_land l on l.i = x.i + d.d
        left join kb_cells y on y.i = l.i
       where x.nation_id = m and x.i < 383000 and l.i >= 0 and l.i < 383000 and (d.d in (-1000, 1000) or (x.i + d.d) / 1000 = x.i / 1000)
         and (y.i is null or y.nation_id not in (n, m))) then
      -- 空いた陸地のうち、ほかの国からいちばん離れたところ
      select f.i into c from (select l.i from kb_land l where l.i >= 0 and l.i < 383000 and l.isle is null and coalesce(l.g, 99999) >= 2000
                                 and not exists (select 1 from kb_cells z where z.i = l.i) order by random() limit 300) f
       order by (select min((f.i / 1000 - z.cap / 1000)^2 + (f.i % 1000 - z.cap % 1000)^2) from kb_nations z where z.cap is not null and z.id <> m) desc nulls first limit 1;   -- ほかの国の首都からいちばん遠いところ
      if c is null then continue; end if;
      delete from kb_cells where nation_id = m and i < 383000;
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
   order by (select coalesce(min((l.i / 1000 - n2.cap / 1000)^2 + (l.i % 1000 - n2.cap % 1000)^2), 99999) from kb_nations n2 where n2.cap is not null) desc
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
  with t as (select i from kb_cells where nation_id = p_nation and i <> scap order by (i >= 383000), _kb_d2(i, bcap), i limit p_n),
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

-- ---------- 目標の広さに届いていない国を、時間の制限なしに広げる（一度だけ。世界地図にしたあとに仲間が増えた国など） ----------
do $$
declare n bigint;
begin
  if not exists (select 1 from public.kb_meta where k = 'catchup-2') then
    perform set_config('kb.dl', 'infinity', true);
    for n in select id from public.kb_nations q where exists (select 1 from public.kb_players p where p.nation_id = q.id) order by id loop
      perform public._kb_rebalance(n);
    end loop;
    insert into public.kb_meta values ('catchup-2');
  end if;
end $$;

-- ---------- 世界地図をもっと広げる（一度だけ）：横760・縦291 → 横1000・縦383（陸地 約69500 → 約119000マス）----------
-- それぞれの国は、いまの地図の上の位置にあたる新しい地図の場所（いちばん近い、広い大陸の上の空いたマス）に首都を置き、元の広さまで広げ直す
do $$
declare r record; more boolean; kk int; v_c int; rnd int := 0;
  rn int[] := '{101,1,218,105,3,218,114,5,218,121,23,218,331,16,71183,802,26,35922,830,42,35922,889,111,3946,1099,42,218,1329,18,71183,1804,60,35922,1888,112,3946,2099,32,218,2332,15,71183,2350,8,71183,2776,11,57,2804,1,35922,2809,53,35922,2880,120,3946,3099,32,218,3346,16,71183,3778,14,57,3797,4,35922,3804,1,35922,3810,52,35922,3874,126,3946,4104,19,218,4126,5,218,4346,15,71183,4778,15,57,4797,8,35922,4810,50,35922,4868,132,3946,5108,14,218,5128,6,218,5346,3,71183,5352,9,71183,5778,1,57,5786,8,57,5799,6,35922,5817,3,35922,5825,34,35922,5868,132,3946,6109,11,218,6128,9,218,6352,9,71183,6775,4,57,6786,1,57,6801,9,35922,6817,3,35922,6825,28,35922,6872,128,3946,7109,9,218,7132,1,218,7352,11,71183,7738,10,35922,7776,3,57,7801,9,35922,7817,3,35922,7825,27,35922,7872,128,3946,8112,5,218,8255,5,203,8350,17,71183,8735,13,35922,8801,9,35922,8817,35,35922,8872,128,3946,9115,1,218,9251,10,203,9350,30,71183,9732,16,35922,9764,4,35922,9779,3,35922,9789,8,35922,9802,50,35922,9877,123,3946,10239,19,203,10335,2,71183,10343,40,71183,10729,27,35922,10764,5,35922,10780,18,35922,10802,6,35922,10811,39,35922,10878,14,3946,10895,105,3946,11233,19,203,11327,58,71183,11451,18,71183,11735,24,35922,11764,12,35922,11780,18,35922,11802,6,35922,11813,37,35922,11904,96,3946,12230,14,203,12317,68,71183,12451,21,71183,12739,1,35922,12744,32,35922,12780,1,35922,12790,18,35922,12813,35,35922,12907,93,3946,13225,14,203,13312,72,71183,13450,21,71183,13744,31,35922,13778,3,35922,13791,7,35922,13801,9,35922,13813,35,35922,13908,92,3946,14224,13,203,14309,75,71183,14453,8,71183,14744,1,35922,14752,11,35922,14795,3,35922,14803,7,35922,14813,34,35922,14911,89,3946,15223,10,203,15309,75,71183,15459,2,71183,15724,10,35922,15744,1,35922,15754,4,35922,15795,3,35922,15804,6,35922,15813,5,35922,15825,8,35922,15838,9,35922,15912,88,3946,16221,10,203,16309,75,71183,16459,2,71183,16724,21,35922,16795,3,35922,16804,14,35922,16825,8,35922,16838,9,35922,16913,87,3946,17219,10,203,17301,83,71183,17389,4,71183,17413,4,71183,17460,7,71183,17724,24,35922,17773,5,35922,17789,11,35922,17804,14,35922,17825,8,35922,17838,10,35922,17914,86,3946,18219,9,203,18264,4,71183,18293,106,71183,18412,14,71183,18461,7,71183,18723,29,35922,18770,9,35922,18788,12,35922,18804,12,35922,18823,33,35922,18914,86,3946,19217,9,203,19262,6,71183,19276,1,71183,19288,2,71183,19293,135,71183,19461,7,71183,19723,34,35922,19762,2,35922,19769,9,35922,19785,16,35922,19804,11,35922,19821,37,35922,19914,86,3946,20216,8,203,20261,11,71183,20276,3,71183,20285,5,71183,20293,135,71183,20461,12,71183,20722,56,35922,20785,16,35922,20804,5,35922,20820,38,35922,20914,86,3946,21215,9,203,21260,12,71183,21276,4,71183,21284,145,71183,21456,28,71183,21720,58,35922,21787,14,35922,21804,5,35922,21820,41,35922,21915,85,3946,22212,12,203,22260,169,71183,22456,30,71183,22722,13,35922,22739,40,35922,22791,10,35922,22804,5,35922,22819,44,35922,22915,85,3946,23213,12,203,23258,171,71183,23436,4,71183,23444,5,71183,23453,34,71183,23725,10,35922,23741,39,35922,23793,4,35922,23804,6,35922,23820,51,35922,23915,85,3946,24216,10,203,24255,175,71183,24436,55,71183,24633,4,35922,24727,2,35922,24741,39,35922,24801,10,35922,24821,50,35922,24919,80,3946,25137,14,71183,25219,10,203,25255,257,71183,25626,20,35922,25741,40,35922,25801,11,35922,25821,56,35922,25919,80,3946,26131,24,71183,26233,1,71183,26255,16,71183,26274,240,71183,26623,33,35922,26714,1,35922,26744,41,35922,26801,13,35922,26823,56,35922,26919,80,3946,27122,1,71183,27129,26,71183,27232,4,71183,27255,16,71183,27274,240,71183,27543,3,71183,27618,47,35922,27669,4,35922,27706,3,35922,27713,4,35922,27723,1,35922,27744,45,35922,27801,13,35922,27830,52,35922,27917,83,3946,28120,41,71183,28235,10,71183,28255,16,71183,28274,241,71183,28524,2,71183,28535,5,71183,28543,17,71183,28617,59,35922,28701,17,35922,28721,3,35922,28727,6,35922,28744,45,35922,28797,17,35922,28832,11,35922,28846,6,35922,28855,28,35922,28917,83,3946,29117,45,71183,29204,4,71183,29235,15,71183,29255,16,71183,29274,266,71183,29543,23,71183,29616,68,35922,29693,43,35922,29744,43,35922,29796,7,35922,29807,11,35922,29832,11,35922,29849,3,35922,29855,29,35922,29920,80,3946,30113,1,71183,30117,54,71183,30204,4,71183,30235,36,71183,30276,264,71183,30543,26,71183,30614,74,35922,30692,95,35922,30790,13,35922,30807,17,35922,30832,11,35922,30849,2,35922,30857,27,35922,30922,77,3946,31110,65,71183,31206,2,71183,31216,3,71183,31225,1,71183,31229,44,71183,31276,297,71183,31608,175,35922,31786,1,35922,31795,8,35922,31807,18,35922,31831,13,35922,31857,27,35922,31922,74,3946,32107,71,71183,32192,6,71183,32206,67,71183,32276,300,71183,32607,176,35922,32786,1,35922,32795,8,35922,32807,18,35922,32831,12,35922,32857,27,35922,32922,67,3946,33109,72,71183,33192,7,71183,33206,67,71183,33276,304,71183,33611,172,35922,33786,1,35922,33795,30,35922,33828,15,35922,33855,34,35922,33921,59,3946,34109,74,71183,34191,8,71183,34203,70,71183,34276,307,71183,34613,212,35922,34828,15,35922,34855,6,35922,34867,25,35922,34920,57,3946,35109,75,71183,35191,8,71183,35202,382,71183,35613,231,35922,35856,1,35922,35867,27,35922,35920,56,3946,36107,77,71183,36191,402,71183,36613,2,35922,36618,224,35922,36867,31,35922,36921,54,3946,37024,1,162,37106,82,71183,37191,404,71183,37611,4,35922,37618,221,35922,37865,34,35922,37921,53,3946,38004,5,162,38016,12,162,38106,60,71183,38174,423,71183,38607,8,35922,38618,219,35922,38863,20,35922,38886,10,35922,38921,49,3946,39003,7,162,39013,16,162,39104,62,71183,39180,416,71183,39604,233,35922,39863,20,35922,39888,8,35922,39922,45,3946,40003,28,162,40103,27,71183,40137,29,71183,40180,391,71183,40580,11,71183,40604,233,35922,40855,2,35922,40861,22,35922,40888,6,35922,40923,36,3946,41006,25,162,41102,27,71183,41137,29,71183,41172,2,71183,41180,390,71183,41581,10,71183,41607,231,35922,41853,31,35922,41892,1,35922,41924,34,3946,42007,23,162,42100,29,71183,42137,29,71183,42171,396,71183,42584,5,71183,42607,234,35922,42852,36,35922,42925,32,3946,43007,21,162,43098,31,71183,43136,430,71183,43588,1,71183,43622,220,35922,43853,5,35922,43866,22,35922,43925,32,3946,44007,17,162,44097,30,71183,44134,432,71183,44622,201,35922,44827,19,35922,44853,3,35922,44867,23,35922,44926,31,3946,45013,7,162,45093,32,71183,45132,434,71183,45622,197,35922,45827,19,35922,45853,3,35922,45870,20,35922,45927,29,3946,46092,31,71183,46130,437,71183,46613,1,35922,46617,200,35922,46832,2,35922,46837,5,35922,46852,4,35922,46870,19,35922,46928,27,3946,47089,32,71183,47129,439,71183,47612,205,35922,47837,5,35922,47852,4,35922,47872,17,35922,47929,24,3946,48087,32,71183,48128,440,71183,48611,202,35922,48837,4,35922,48852,4,35922,48873,1,35922,48877,9,35922,48930,22,3946,49084,34,71183,49129,429,71183,49609,202,35922,49837,2,35922,49852,15,35922,49880,6,35922,49931,21,3946,50083,35,71183,50129,425,71183,50609,201,35922,50853,16,35922,50932,20,3946,51083,35,71183,51129,376,71183,51514,37,71183,51608,201,35922,51853,17,35922,51888,2,35922,51933,19,3946,52083,35,71183,52129,375,71183,52514,34,71183,52611,197,35922,52853,20,35922,52889,1,35922,52935,16,3946,53083,35,71183,53129,373,71183,53515,31,71183,53611,196,35922,53853,23,35922,53889,1,35922,53936,1,3946,53940,11,3946,54084,36,71183,54131,11,71183,54147,353,71183,54516,18,71183,54541,3,71183,54611,196,35922,54854,22,35922,54889,1,35922,54943,7,3946,55084,38,71183,55133,9,71183,55147,353,71183,55516,12,71183,55531,1,71183,55542,1,71183,55613,32,35922,55648,12,35922,55669,2,35922,55674,132,35922,55854,22,35922,55889,2,35922,55945,4,3946,56084,38,71183,56133,9,71183,56147,353,71183,56516,11,71183,56619,25,35922,56648,5,35922,56682,124,35922,56854,22,35922,56888,4,35922,57084,37,71183,57133,334,71183,57474,9,71183,57490,10,71183,57514,13,71183,57619,24,35922,57648,2,35922,57683,123,35922,57853,24,35922,57887,6,35922,58060,1,71183,58085,11,71183,58100,19,71183,58132,332,71183,58490,4,71183,58513,14,71183,58620,23,35922,58686,121,35922,58852,26,35922,58886,8,35922,59056,5,71183,59085,10,71183,59101,15,71183,59131,332,71183,59512,11,71183,59627,1,35922,59631,12,35922,59687,124,35922,59852,28,35922,59884,11,35922,60050,2,71183,60055,6,71183,60087,6,71183,60101,15,71183,60131,2,71183,60137,323,71183,60510,13,71183,60631,16,35922,60690,121,35922,60854,42,35922,61050,11,71183,61102,14,71183,61131,2,71183,61137,323,71183,61507,16,71183,61631,15,35922,61690,122,35922,61855,42,35922,62051,13,71183,62097,2,71183,62103,13,71183,62129,4,71183,62137,321,71183,62505,17,71183,62631,5,35922,62640,6,35922,62692,121,35922,62856,42,35922,63052,12,71183,63094,5,71183,63103,13,71183,63129,327,71183,63505,17,71183,63629,6,35922,63640,4,35922,63692,127,35922,63857,42,35922,64052,11,71183,64093,6,71183,64103,13,71183,64128,326,71183,64503,19,71183,64627,6,35922,64694,129,35922,64857,42,35922,65052,11,71183,65092,8,71183,65103,13,71183,65128,325,71183,65502,21,71183,65625,5,35922,65695,130,35922,65857,42,35922,66052,11,71183,66092,8,71183,66103,7,71183,66128,324,71183,66502,21,71183,66624,5,35922,66698,129,35922,66856,43,35922,67052,12,71183,67092,17,71183,67128,324,71183,67502,18,71183,67619,6,35922,67698,133,35922,67855,47,35922,68049,16,71183,68093,14,71183,68128,324,71183,68501,19,71183,68617,3,35922,68698,135,35922,68836,1,35922,68853,49,35922,69046,20,71183,69093,14,71183,69125,328,71183,69502,18,71183,69700,141,35922,69851,55,35922,70046,8,71183,70059,8,71183,70094,13,71183,70116,5,71183,70124,329,71183,70502,17,71183,70700,4,35922,70707,134,35922,70848,62,35922,71042,12,71183,71060,9,71183,71094,13,71183,71113,345,71183,71465,1,71183,71502,13,71183,71700,4,35922,71707,134,35922,71849,61,35922,72042,11,71183,72060,9,71183,72094,365,71183,72465,2,71183,72502,12,71183,72700,4,35922,72707,134,35922,72850,61,35922,73042,11,71183,73060,10,71183,73089,372,71183,73465,2,71183,73503,11,71183,73700,4,35922,73707,134,35922,73850,64,35922,74042,11,71183,74057,13,71183,74084,384,71183,74503,11,71183,74701,3,35922,74711,133,35922,74850,64,35922,75042,11,71183,75057,17,71183,75082,386,71183,75503,7,71183,75702,2,35922,75711,134,35922,75851,63,35922,76042,10,71183,76057,17,71183,76082,386,71183,76504,6,71183,76712,133,35922,76851,63,35922,77041,8,71183,77056,18,71183,77081,387,71183,77504,5,71183,77713,132,35922,77851,64,35922,78041,5,71183,78055,19,71183,78080,388,71183,78504,4,71183,78714,132,35922,78850,65,35922,79056,18,71183,79078,383,71183,79464,4,71183,79504,3,71183,79714,201,35922,80056,404,71183,80464,4,71183,80714,192,35922,80909,5,35922,81056,10,71183,81072,388,71183,81464,5,71183,81713,192,35922,81909,5,35922,82055,4,71183,82064,2,71183,82072,388,71183,82464,5,71183,82714,189,35922,82909,5,35922,83064,2,71183,83072,388,71183,83464,6,71183,83716,182,35922,83909,6,35922,84064,2,71183,84070,390,71183,84464,6,71183,84718,180,35922,84908,7,35922,85064,395,71183,85464,6,71183,85720,171,35922,85894,4,35922,85908,13,35922,86060,1,71183,86064,395,71183,86464,3,71183,86722,169,35922,86907,14,35922,87056,403,71183,87464,2,71183,87723,168,35922,87906,16,35922,88057,401,71183,88464,2,71183,88723,166,35922,88905,17,35922,89059,397,71183,89464,2,71183,89724,165,35922,89905,17,35922,90062,394,71183,90464,2,71183,90724,165,35922,90914,9,35922,91064,391,71183,91464,3,71183,91725,164,35922,91914,2,35922,91919,4,35922,92064,107,71183,92175,34,71183,92217,237,71183,92463,5,71183,92725,167,35922,92900,2,35922,92921,1,35922,93065,90,71183,93158,10,71183,93175,31,71183,93217,236,71183,93463,2,71183,93725,177,35922,94066,88,71183,94161,7,71183,94175,30,71183,94217,235,71183,94463,2,71183,94725,178,35922,95066,86,71183,95161,7,71183,95174,28,71183,95216,235,71183,95463,2,71183,95725,177,35922,96066,38,71183,96107,45,71183,96161,40,71183,96212,238,71183,96463,2,71183,96725,174,35922,97066,38,71183,97110,42,71183,97163,4,71183,97173,28,71183,97211,238,71183,97463,3,71183,97725,158,35922,97886,11,35922,98066,38,71183,98111,39,71183,98163,2,71183,98175,26,71183,98209,239,71183,98463,4,71183,98725,156,35922,98886,7,35922,99066,27,71183,99096,8,71183,99112,37,71183,99177,24,71183,99210,237,71183,99463,6,71183,99472,1,71183,99725,153,35922,99886,4,35922,100065,26,71183,100098,8,71183,100113,36,71183,100179,22,71183,100211,235,71183,100462,11,71183,100724,152,35922,100886,3,35922,101046,16,71183,101065,24,71183,101098,9,71183,101115,34,71183,101180,22,71183,101212,233,71183,101462,11,71183,101724,150,35922,102044,34,71183,102085,2,71183,102099,9,71183,102117,30,71183,102182,20,71183,102213,230,71183,102459,14,71183,102724,149,35922,103044,34,71183,103100,8,71183,103119,28,71183,103184,18,71183,103215,219,71183,103439,1,71183,103458,11,71183,103724,149,35922,104045,33,71183,104101,8,71183,104121,26,71183,104185,18,71183,104215,218,71183,104458,10,71183,104724,149,35922,105045,33,71183,105102,9,71183,105123,24,71183,105162,1,71183,105166,1,71183,105185,19,71183,105215,216,71183,105458,4,71183,105724,149,35922,106045,32,71183,106104,10,71183,106123,25,71183,106159,11,71183,106185,20,71183,106215,1,71183,106219,211,71183,106458,4,71183,106724,150,35922,107045,30,71183,107105,10,71183,107123,27,71183,107157,15,71183,107184,22,71183,107219,211,71183,107458,4,71183,107724,146,35922,108045,27,71183,108108,10,71183,108123,84,71183,108219,211,71183,108458,4,71183,108724,144,35922,109045,26,71183,109111,9,71183,109123,13,71183,109142,67,71183,109216,212,71183,109458,5,71183,109724,141,35922,110045,25,71183,110111,10,71183,110124,12,71183,110142,66,71183,110216,211,71183,110458,5,71183,110724,140,35922,111044,25,71183,111113,4,71183,111125,9,71183,111142,65,71183,111217,185,71183,111406,19,71183,111458,6,71183,111725,139,35922,112044,25,71183,112114,3,71183,112125,9,71183,112142,65,71183,112217,184,71183,112406,4,71183,112417,8,71183,112458,6,71183,112725,138,35922,113043,26,71183,113114,3,71183,113126,8,71183,113142,64,71183,113218,182,71183,113406,3,71183,113417,8,71183,113458,6,71183,113726,136,35922,114043,27,71183,114114,2,71183,114127,8,71183,114142,63,71183,114219,181,71183,114406,1,71183,114417,9,71183,114457,6,71183,114726,135,35922,115045,24,71183,115113,2,71183,115128,9,71183,115141,64,71183,115219,181,71183,115416,10,71183,115457,5,71183,115727,134,35922,116045,23,71183,116104,10,71183,116128,8,71183,116144,61,71183,116219,181,71183,116416,11,71183,116453,8,71183,116728,132,35922,117045,22,71183,117104,8,71183,117129,5,71183,117145,61,71183,117219,181,71183,117404,2,71183,117420,8,71183,117453,8,71183,117729,131,35922,118045,20,71183,118106,6,71183,118129,5,71183,118145,64,71183,118219,191,71183,118420,9,71183,118449,12,71183,118729,130,35922,119051,13,71183,119087,13,71183,119109,3,71183,119130,4,71183,119146,64,71183,119219,191,71183,119420,9,71183,119449,12,71183,119730,129,35922,120052,5,71183,120075,25,71183,120133,1,71183,120147,7,71183,120157,249,71183,120420,9,71183,120449,11,71183,120731,128,35922,121052,3,71183,121071,29,71183,121147,1,71183,121151,3,71183,121159,5,71183,121169,236,71183,121421,8,71183,121448,12,71183,121731,128,35922,122052,3,71183,122069,31,71183,122160,4,71183,122169,234,71183,122421,8,71183,122447,13,71183,122732,127,35922,123052,3,71183,123066,34,71183,123160,4,71183,123169,233,71183,123421,8,71183,123439,21,71183,123733,126,35922,124052,48,71183,124160,4,71183,124169,233,71183,124420,8,71183,124437,22,71183,124734,123,35922,125052,48,71183,125159,4,71183,125169,233,71183,125420,4,71183,125436,20,71183,125734,123,35922,126051,49,71183,126169,234,71183,126420,2,71183,126434,15,71183,126735,119,35922,127050,50,71183,127168,236,71183,127420,2,71183,127433,15,71183,127739,114,35922,128049,51,71183,128168,236,71183,128420,2,71183,128432,15,71183,128741,110,35922,129046,55,71183,129167,238,71183,129420,2,71183,129430,10,71183,129743,107,35922,130045,58,71183,130167,238,71183,130430,9,71183,130744,105,35922,131044,65,71183,131127,6,71183,131166,239,71183,131430,6,71183,131744,103,35922,132044,68,71183,132126,8,71183,132166,241,71183,132431,4,71183,132744,102,35922,133043,69,71183,133125,14,71183,133166,242,71183,133431,4,71183,133745,100,35922,134042,71,71183,134125,18,71183,134165,243,71183,134431,4,71183,134745,99,35922,135042,75,71183,135125,22,71183,135152,8,71183,135164,244,71183,135431,2,71183,135746,5,35922,135755,89,35922,136042,78,71183,136125,283,71183,136747,4,35922,136755,89,35922,137042,79,71183,137124,284,71183,137747,4,35922,137756,88,35922,138042,366,71183,138748,3,35922,138756,65,35922,138831,13,35922,139042,162,71183,139209,199,71183,139748,4,35922,139756,65,35922,139832,2,35922,139837,7,35922,140041,163,71183,140210,198,71183,140749,57,35922,140816,5,35922,140838,6,35922,141040,164,71183,141210,197,71183,141751,54,35922,141839,6,35922,142039,165,71183,142211,196,71183,142752,4,35922,142759,45,35922,142839,6,35922,143037,167,71183,143212,195,71183,143752,4,35922,143760,41,35922,143839,7,35922,144034,171,71183,144212,193,71183,144752,4,35922,144761,39,35922,144839,7,35922,145032,132,71183,145168,38,71183,145215,190,71183,145750,7,35922,145762,37,35922,145840,6,35922,146032,132,71183,146169,38,71183,146216,188,71183,146751,7,35922,146763,36,35922,146840,7,35922,147032,132,71183,147169,39,71183,147218,185,71183,147753,6,35922,147764,35,35922,147841,6,35922,148031,133,71183,148170,39,71183,148221,1,71183,148225,177,71183,148756,4,35922,148765,34,35922,148842,5,35922,149029,136,71183,149171,38,71183,149225,177,71183,149757,3,35922,149765,34,35922,149842,5,35922,150029,136,71183,150171,42,71183,150225,1,71183,150229,173,71183,150758,2,35922,150765,35,35922,150843,4,35922,151028,138,71183,151172,41,71183,151223,3,71183,151233,168,71183,151758,3,35922,151767,32,35922,151844,2,35922,152028,138,71183,152173,40,71183,152223,3,71183,152241,1,71183,152255,145,71183,152758,4,35922,152769,30,35922,153028,139,71183,153173,40,71183,153221,5,71183,153256,143,71183,153758,4,35922,153769,30,35922,154027,141,71183,154174,39,71183,154221,6,71183,154256,141,71183,154760,2,35922,154771,27,35922,155026,142,71183,155175,53,71183,155257,140,71183,155761,3,35922,155772,26,35922,156025,143,71183,156176,56,71183,156259,136,71183,156762,3,35922,156773,25,35922,157025,143,71183,157177,56,71183,157260,134,71183,157763,3,35922,157774,24,35922,158024,145,71183,158177,57,71183,158261,132,71183,158764,1,35922,158775,23,35922,158838,9,88,159024,146,71183,159178,57,71183,159261,127,71183,159776,22,35922,159836,13,88,160023,148,71183,160178,58,71183,160261,124,71183,160776,22,35922,160835,17,88,161022,150,71183,161178,57,71183,161262,56,71183,161325,58,71183,161776,22,35922,161835,1,88,161839,1,88,161847,7,88,162022,150,71183,162178,56,71183,162263,49,71183,162325,54,71183,162777,22,35922,162823,5,35922,162839,1,88,162851,5,88,163022,151,71183,163178,55,71183,163264,47,71183,163325,43,71183,163374,2,71183,163777,22,35922,163819,9,35922,163851,8,88,164023,150,71183,164179,54,71183,164265,2,71183,164271,40,71183,164326,40,71183,164374,2,71183,164777,23,35922,164818,10,35922,164852,8,88,165024,149,71183,165180,52,71183,165271,40,71183,165327,39,71183,165374,2,71183,165776,24,35922,165818,9,35922,165854,9,88,166024,149,71183,166181,49,71183,166271,39,71183,166328,37,71183,166374,3,71183,166776,25,35922,166818,9,35922,166854,9,88,167024,149,71183,167183,47,71183,167271,35,71183,167329,35,71183,167373,5,71183,167777,25,35922,167817,9,35922,167866,8,57,168024,149,71183,168183,47,71183,168272,34,71183,168329,35,71183,168371,6,71183,168778,24,35922,168817,9,35922,168867,9,57,169024,149,71183,169184,46,71183,169272,33,71183,169330,34,71183,169371,6,71183,169780,23,35922,169816,10,35922,169867,11,57,170025,150,71183,170184,43,71183,170272,32,71183,170331,33,71183,170371,5,71183,170405,1,225,170781,25,35922,170812,14,35922,170863,1,57,170867,13,57,171025,151,71183,171185,42,71183,171272,31,71183,171332,32,71183,171373,1,71183,171404,5,225,171782,43,35922,171863,12,57,171878,1,57,172025,152,71183,172185,40,71183,172272,29,71183,172332,33,71183,172404,5,225,172786,39,35922,172870,2,57,173025,152,71183,173187,36,71183,173273,27,71183,173332,34,71183,173404,5,225,173788,36,35922,174024,154,71183,174187,36,71183,174273,26,71183,174332,35,71183,174404,6,225,174789,35,35922,175024,154,71183,175188,31,71183,175273,25,71183,175332,36,71183,175404,6,225,175792,32,35922,176024,154,71183,176188,28,71183,176273,25,71183,176331,6,71183,176340,29,71183,176404,5,225,176795,29,35922,177023,156,71183,177188,27,71183,177273,22,71183,177331,5,71183,177340,30,71183,177402,6,225,177797,8,35922,177808,16,35922,178023,156,71183,178188,27,71183,178274,19,71183,178341,30,71183,178402,5,225,178800,3,35922,178809,27,35922,179023,158,71183,179188,25,71183,179275,17,71183,179341,31,71183,179403,4,225,179811,26,35922,180022,159,71183,180188,22,71183,180275,17,71183,180341,31,71183,180403,4,225,180812,26,35922,181021,163,71183,181189,18,71183,181276,16,71183,181341,32,71183,181404,3,225,181813,25,35922,182022,163,71183,182189,17,71183,182276,16,71183,182342,31,71183,182405,6,225,182814,24,35922,183023,163,71183,183189,13,71183,183276,16,71183,183342,31,71183,183405,10,225,183816,22,35922,184023,178,71183,184277,15,71183,184343,30,71183,184405,10,225,184820,18,35922,185023,173,71183,185277,16,71183,185343,4,71183,185350,23,71183,185404,3,225,185412,3,225,185823,15,35922,186023,172,71183,186277,15,71183,186343,4,71183,186350,23,71183,186405,2,225,186412,3,225,186826,12,35922,187023,167,71183,187278,14,71183,187343,4,71183,187353,20,71183,187405,2,225,187412,5,225,187827,10,35922,188024,166,71183,188278,14,71183,188343,4,71183,188354,19,71183,188412,6,225,188828,9,35922,188869,3,35922,189026,164,71183,189210,2,71183,189279,12,71183,189343,4,71183,189355,18,71183,189408,1,225,189415,3,225,189829,8,35922,189868,8,35922,190027,163,71183,190207,5,71183,190280,11,71183,190343,3,71183,190356,16,71183,190408,3,225,190415,3,225,190830,7,35922,190866,12,35922,191027,164,71183,191200,12,71183,191280,11,71183,191343,3,71183,191356,15,71183,191408,3,225,191415,2,225,191831,6,35922,191861,19,35922,191891,1,35922,192029,163,71183,192195,17,71183,192280,11,71183,192343,3,71183,192357,12,71183,192408,9,225,192831,6,35922,192860,20,35922,192891,5,35922,192899,1,35922,193029,182,71183,193281,10,71183,193343,2,71183,193360,6,71183,193410,7,225,193831,7,35922,193859,27,35922,193890,10,35922,194031,180,71183,194281,10,71183,194343,2,71183,194361,5,71183,194410,5,225,194831,8,35922,194859,41,35922,195031,180,71183,195281,12,71183,195343,2,71183,195361,4,71183,195410,5,225,195418,1,225,195834,6,35922,195859,41,35922,196032,178,71183,196282,12,71183,196343,4,71183,196361,3,71183,196411,4,225,196418,2,225,196836,5,35922,196847,6,35922,196858,42,35922,197033,177,71183,197282,5,71183,197291,4,71183,197342,5,71183,197361,1,71183,197411,9,225,197837,17,35922,197857,43,35922,198033,176,71183,198283,4,71183,198291,4,71183,198342,6,71183,198411,9,225,198837,11,35922,198851,52,35922,199033,176,71183,199284,2,71183,199291,5,71183,199344,4,71183,199411,10,225,199841,6,35922,199852,53,35922,200034,174,71183,200291,5,71183,200345,3,71183,200409,12,225,200843,4,35922,200852,54,35922,201034,174,71183,201291,6,71183,201345,3,71183,201408,2,225,201414,7,225,201845,2,35922,201852,55,35922,202037,170,71183,202291,6,71183,202346,3,71183,202408,1,225,202414,7,225,202853,54,35922,203038,168,71183,203291,6,71183,203347,5,71183,203393,2,480,203408,1,225,203414,5,225,203854,55,35922,204039,167,71183,204292,4,71183,204348,5,71183,204393,3,480,204414,5,225,204854,56,35922,205041,32,71183,205083,123,71183,205292,2,71183,205348,6,71183,205392,5,480,205415,4,225,205854,57,35922,205916,1,35922,206042,28,71183,206084,121,71183,206334,1,71183,206348,7,71183,206391,8,480,206854,67,35922,207043,25,71183,207084,120,71183,207334,5,71183,207348,8,71183,207390,11,480,207854,69,35922,208044,9,71183,208062,3,71183,208084,120,71183,208334,7,71183,208349,8,71183,208388,11,480,208854,70,35922,209046,4,71183,209085,118,71183,209335,7,71183,209349,8,71183,209386,13,480,209854,71,35922,210093,109,71183,210336,7,71183,210349,8,71183,210386,11,480,210854,73,35922,211093,108,71183,211337,7,71183,211349,8,71183,211385,11,480,211854,73,35922,212093,107,71183,212339,6,71183,212350,7,71183,212384,12,480,212854,74,35922,213097,102,71183,213340,7,71183,213351,6,71183,213383,13,480,213854,74,35922,214097,101,71183,214340,7,71183,214351,6,71183,214379,18,480,214853,75,35922,215097,100,71183,215341,7,71183,215351,7,71183,215379,18,480,215851,78,35922,216097,99,71183,216341,18,71183,216378,19,480,216851,78,35922,217096,98,71183,217341,18,71183,217373,25,480,217850,81,35922,218096,97,71183,218344,15,71183,218372,27,480,218850,81,35922,219096,95,71183,219344,16,71183,219372,28,480,219848,83,35922,220096,94,71183,220345,13,71183,220372,24,480,220847,84,35922,221096,93,71183,221345,13,71183,221372,24,480,221402,1,107,221847,84,35922,222095,93,71183,222346,12,71183,222373,23,480,222402,1,107,222432,2,539,222846,87,35922,223095,92,71183,223346,14,71183,223373,23,480,223402,1,107,223433,6,539,223846,89,35922,224094,93,71183,224348,12,71183,224373,23,480,224402,2,107,224409,3,107,224433,9,539,224845,95,35922,225094,92,71183,225348,12,71183,225373,21,480,225401,11,107,225433,9,539,225845,97,35922,226095,90,71183,226349,11,71183,226363,1,71183,226375,18,480,226401,8,107,226435,7,539,226452,1,539,226845,100,35922,227095,89,71183,227349,15,71183,227375,18,480,227401,7,107,227436,6,539,227448,7,539,227845,101,35922,228096,87,71183,228350,15,71183,228375,18,480,228400,8,107,228437,5,539,228448,9,539,228845,101,35922,229097,85,71183,229350,16,71183,229369,1,71183,229375,18,480,229400,8,107,229437,6,539,229448,14,539,229846,105,35922,230098,83,71183,230351,19,71183,230377,16,480,230399,10,107,230437,7,539,230447,17,539,230846,113,35922,231099,82,71183,231352,12,71183,231380,13,480,231400,9,107,231438,29,539,231846,115,35922,232100,80,71183,232353,11,71183,232388,5,480,232401,8,107,232438,31,539,232845,117,35922,233101,79,71183,233354,10,71183,233388,1,480,233401,3,107,233407,4,107,233439,1,539,233443,29,539,233844,119,35922,234102,77,71183,234355,9,71183,234401,3,107,234407,4,107,234445,28,539,234844,121,35922,235102,76,71183,235356,8,71183,235401,3,107,235407,4,107,235449,25,539,235844,122,35922,236103,75,71183,236358,6,71183,236401,3,107,236409,2,107,236451,24,539,236844,127,35922,237103,75,71183,237359,5,71183,237401,3,107,237410,1,107,237453,22,539,237844,128,35922,238103,75,71183,238363,1,71183,238453,25,539,238844,128,35922,239104,75,71183,239363,6,71183,239454,26,539,239845,127,35922,240104,75,71183,240363,8,71183,240377,1,71183,240454,26,539,240846,126,35922,241105,74,71183,241364,22,71183,241454,25,539,241847,126,35922,242105,74,71183,242365,21,71183,242454,25,539,242848,125,35922,243106,73,71183,243369,18,71183,243453,26,539,243849,124,35922,244106,73,71183,244376,12,71183,244452,17,539,244474,7,539,244849,124,35922,245106,73,71183,245381,19,71183,245403,3,71183,245452,2,539,245459,9,539,245476,5,539,245850,122,35922,246106,73,71183,246392,17,71183,246460,8,539,246476,6,539,246851,121,35922,247106,73,71183,247394,1,71183,247400,5,71183,247461,6,539,247477,7,539,247851,121,35922,248106,74,71183,248400,5,71183,248478,6,539,248487,1,539,248851,120,35922,249106,74,71183,249401,4,71183,249479,9,539,249852,118,35922,250107,74,71183,250403,2,71183,250481,7,539,250852,117,35922,251107,75,71183,251486,2,539,251853,115,35922,252108,74,71183,252465,1,5393,252853,114,35922,253108,74,71183,253433,5,5393,253464,2,5393,253854,112,35922,254108,74,71183,254431,8,5393,254464,2,5393,254855,110,35922,255107,75,71183,255432,11,5393,255446,1,5393,255464,3,5393,255855,110,35922,256107,75,71183,256205,2,405,256432,18,5393,256463,4,5393,256856,108,35922,257106,76,71183,257205,3,405,257432,17,5393,257463,5,5393,257856,108,35922,258105,77,71183,258205,3,405,258431,18,5393,258463,5,5393,258857,105,35922,259104,78,71183,259204,4,405,259431,18,5393,259463,5,5393,259857,104,35922,260104,78,71183,260202,7,405,260430,19,5393,260462,6,5393,260857,104,35922,261104,78,71183,261202,7,405,261420,4,5393,261429,21,5393,261463,6,5393,261858,103,35922,262104,79,71183,262202,7,405,262418,7,5393,262429,18,5393,262463,8,5393,262858,103,35922,263103,80,71183,263201,8,405,263417,30,5393,263463,10,5393,263859,102,35922,264103,79,71183,264200,10,405,264416,31,5393,264463,10,5393,264860,101,35922,265103,79,71183,265198,12,405,265415,33,5393,265462,11,5393,265861,100,35922,266102,79,71183,266196,12,405,266415,35,5393,266462,11,5393,266863,98,35922,267102,78,71183,267193,15,405,267413,39,5393,267462,12,5393,267865,96,35922,268102,77,71183,268193,15,405,268410,43,5393,268456,1,5393,268462,12,5393,268867,94,35922,269102,76,71183,269192,15,405,269409,48,5393,269461,14,5393,269869,92,35922,270102,73,71183,270192,15,405,270409,48,5393,270460,15,5393,270871,90,35922,271102,71,71183,271192,15,405,271409,66,5393,271871,90,35922,272102,70,71183,272192,15,405,272409,66,5393,272873,87,35922,273103,68,71183,273192,15,405,273408,68,5393,273874,85,35922,274104,66,71183,274192,14,405,274407,69,5393,274874,85,35922,275104,65,71183,275192,14,405,275407,70,5393,275874,85,35922,276105,63,71183,276192,13,405,276406,73,5393,276874,85,35922,277105,61,71183,277192,13,405,277403,78,5393,277874,84,35922,278106,60,71183,278192,13,405,278399,84,5393,278874,84,35922,279106,60,71183,279192,12,405,279394,89,5393,279874,83,35922,280107,60,71183,280191,13,405,280392,92,5393,280874,82,35922,281108,59,71183,281190,14,405,281391,93,5393,281874,82,35922,282108,59,71183,282190,14,405,282389,96,5393,282874,82,35922,283109,59,71183,283190,13,405,283386,99,5393,283874,81,35922,284109,59,71183,284190,13,405,284385,103,5393,284874,79,35922,285109,59,71183,285190,12,405,285385,103,5393,285874,79,35922,286109,59,71183,286190,12,405,286385,103,5393,286873,73,35922,287110,58,71183,287191,11,405,287385,104,5393,287873,71,35922,288110,58,71183,288191,11,405,288385,105,5393,288873,69,35922,289110,58,71183,289191,10,405,289384,107,5393,289873,67,35922,290110,57,71183,290191,10,405,290385,107,5393,290873,65,35922,291110,55,71183,291192,8,405,291385,108,5393,291873,64,35922,292111,51,71183,292193,5,405,292385,110,5393,292873,63,35922,293111,50,71183,293385,110,5393,293873,62,35922,294111,50,71183,294385,110,5393,294873,62,35922,295111,50,71183,295384,111,5393,295873,62,35922,296111,50,71183,296385,110,5393,296873,62,35922,297112,49,71183,297386,109,5393,297872,63,35922,298112,48,71183,298386,109,5393,298872,63,35922,299113,47,71183,299386,110,5393,299872,63,35922,300114,46,71183,300387,109,5393,300872,62,35922,301115,44,71183,301387,109,5393,301871,63,35922,302116,42,71183,302388,108,5393,302871,62,35922,303116,41,71183,303388,108,5393,303871,61,35922,304117,39,71183,304389,106,5393,304871,60,35922,305117,39,71183,305389,106,5393,305871,59,35922,306117,38,71183,306389,106,5393,306870,60,35922,307118,36,71183,307389,106,5393,307870,59,35922,308119,34,71183,308390,105,5393,308870,59,35922,309119,33,71183,309390,104,5393,309870,55,35922,310120,31,71183,310391,36,5393,310436,58,5393,310871,54,35922,311120,30,71183,311391,34,5393,311439,54,5393,311871,54,35922,312120,29,71183,312391,27,5393,312442,51,5393,312871,53,35922,313119,29,71183,313391,25,5393,313442,50,5393,313871,53,35922,314120,26,71183,314391,23,5393,314443,48,5393,314870,53,35922,315120,24,71183,315390,24,5393,315444,46,5393,315870,52,35922,316120,21,71183,316389,16,5393,316408,4,5393,316445,45,5393,316870,51,35922,317122,8,71183,317389,12,5393,317445,44,5393,317869,51,35922,318123,3,71183,318391,8,5393,318445,2,5393,318450,39,5393,318869,50,35922,319393,5,5393,319450,38,5393,319550,2,240,319869,42,35922,320450,38,5393,320551,3,240,320868,43,35922,321449,3,5393,321456,31,5393,321552,2,240,321868,43,35922,322457,30,5393,322552,3,240,322867,44,35922,323458,28,5393,323554,1,240,323867,45,35922,324458,28,5393,324554,4,240,324866,46,35922,325458,28,5393,325555,3,240,325865,47,35922,326458,28,5393,326555,4,240,326564,1,240,326865,46,35922,327459,22,5393,327555,10,240,327865,45,35922,328462,17,5393,328555,10,240,328865,44,35922,329466,3,5393,329474,4,5393,329554,10,240,329865,41,35922,330553,11,240,330866,35,35922,331552,9,240,331866,31,35922,332554,7,240,332866,31,35922,333480,1,60,333556,5,240,333865,31,35922,334480,1,60,334556,4,240,334864,32,35922,335471,2,60,335480,1,60,335548,2,240,335556,3,240,335864,32,35922,336471,10,60,336547,12,240,336864,25,35922,336892,3,35922,337472,9,60,337547,6,240,337556,1,240,337864,25,35922,337892,1,35922,338472,9,60,338546,7,240,338864,25,35922,338892,1,35922,339473,8,60,339545,7,240,339863,30,35922,340473,8,60,340545,7,240,340863,30,35922,341474,7,60,341543,8,240,341863,27,35922,342475,4,60,342542,8,240,342863,26,35922,343540,10,240,343863,25,35922,344537,10,240,344863,25,35922,345536,9,240,345863,25,35922,346535,10,240,346862,25,35922,347534,11,240,347862,23,35922,348533,11,240,348862,21,35922,349532,12,240,349861,21,35922,350533,9,240,350861,21,35922,351535,6,240,351860,22,35922,352535,2,240,352862,22,35922,353862,25,35922,354862,25,35922,355861,25,35922,356859,26,35922,357859,24,35922,358859,23,35922,359860,22,35922,360860,21,35922,361860,19,35922,362861,17,35922,363861,17,35922,364861,17,35922,365861,17,35922,366861,18,35922,367863,16,35922,368864,15,35922,369865,15,35922,370865,15,35922,371865,16,35922,372867,16,35922,373870,15,35922,374872,16,35922,375875,8,35922,376879,1,35922}';
begin
  if not exists (select 1 from public.kb_meta where k = 'worldmap-2') then
    perform set_config('kb.dl', 'infinity', true);
    create temp table _wt on commit drop as
      select q.id, greatest(1, coalesce((select sum(public._kb_ce(p)) from public.kb_players p where p.nation_id = q.id), 0) + q.delta) as tgt,
             least(999, round((q.cap % 760) * 1000.0 / 760))::int as nx, least(382, round((q.cap / 760) * 1000.0 / 760))::int as ny
        from public.kb_nations q where exists (select 1 from public.kb_players p where p.nation_id = q.id);
    delete from public.kb_cells;
    delete from public.kb_land;
    insert into public.kb_land(i, g)
    select rn[j] + x, rn[j + 2] from generate_series(1, array_length(rn, 1), 3) j, generate_series(0, rn[j + 1] - 1) x;
    update public.kb_nations set ex = '{}', cap = null;
    -- 大きい国から順に、元の位置にいちばん近い、広い大陸の上の空いたマスを首都にする
    for r in select id, nx, ny from _wt order by tgt desc, id loop
      select l.i into v_c from public.kb_land l where l.g >= 2000 and not exists (select 1 from public.kb_cells c where c.i = l.i)
       order by (l.i / 1000 - r.ny)^2 + (l.i % 1000 - r.nx)^2, l.i limit 1;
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
                           cross join (values (-1000), (1000), (-1), (1)) o(d) where o.d in (-1000, 1000) or (m.i + o.d) / 1000 = m.i / 1000) x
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
         order by (l.i / 1000 - r.cap / 1000)^2 + (l.i % 1000 - r.cap % 1000)^2, l.i limit 1;
        if v_c is not null then
          insert into public.kb_cells(i, nation_id) values (v_c, r.id);
          update public.kb_nations set ex = array_append(ex, v_c) where id = r.id;
          more := true;
        end if;
      end loop;
      exit when not more;
    end loop;
    insert into public.kb_log(to_id, k, txt) select p.id, 't', '🌏 世界地図がさらに広がりました（陸地が約1.7倍に）。国は今までの場所のあたりで、同じ広さに広げ直しました' from public.kb_players p;
    insert into public.kb_meta values ('worldmap-2');
  end if;
end $$;
