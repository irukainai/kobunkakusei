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
-- 地図は 190×126 のマス目。マス番号 i = y*190 + x。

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
-- 島 k のマス番号は 23940 + (k-1)*19000 + ly*190 + lx（横190・縦100の区画）。地図では (ox+lx, oy+ly) に描く
-- 本土は 0〜42939（横190・縦226）。区画1（23940〜42939）は本土の南の続きとして使う（島1は区画9へ移した）
create table if not exists public.kb_isles (id int primary key, c int not null, cells int[] not null);
alter table public.kb_isles add column if not exists ox int;
alter table public.kb_isles add column if not exists oy int;
alter table public.kb_isles enable row level security;
alter table public.kb_wars add column if not exists lost int;   -- 負けた国が失ったマス（城があると10%。null なら loot と同じ）
alter table public.kb_nations add column if not exists ex int[] not null default '{}';   -- 飛び地の起点（まわりを囲まれて広がれないときにできる）
alter table public.kb_land add column if not exists isle bigint;   -- 海上鉄道で現れた島なら、その鉄道（建物）の番号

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
            from (select y, x, y - b/190 as y0, x - b%190 as x0, least(1.0, sqrt((y - b/190)^2 + (x - b%190)^2) / 14) as f
                    from (select (a/190)::float as y, (a%190)::float as x) p) q) t;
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
        from (select distinct m.i + o.d as i from kb_cells m cross join (values (-190), (190), (-1), (1)) o(d)
               where m.nation_id = n and (o.d in (-190, 190) or (m.i + o.d) / 190 = m.i / 190)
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
  select f.i into v_c from (select l.i from kb_land l where l.i >= 0 and l.i < 42940 and l.isle is null
                             and not exists (select 1 from kb_cells z where z.i = l.i) order by random() limit 150) f
   order by (select min((f.i / 190 - z.cap / 190)^2 + (f.i % 190 - z.cap % 190)^2) from kb_nations z where z.cap is not null and z.id <> n) desc nulls first limit 1;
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
     and not exists (select 1 from kb_cells m cross join (values (-190), (190), (-1), (1)) o(d)
                       join kb_land l on l.i = m.i + o.d
                      where m.nation_id = n and (o.d in (-190, 190) or (m.i + o.d) / 190 = m.i / 190)
                        and not exists (select 1 from kb_cells c where c.i = l.i));
$$;

-- 国の中の空いた穴（海にも、ほかの国にも接していない空き地）を埋め、同じ数だけ首都から遠いマスをけずる
create or replace function public._kb_fill(n bigint) returns int
language plpgsql as $$
declare k int; v_cap int;
begin
  select cap into v_cap from kb_nations where id = n;
  with recursive o(i) as (
    select l.i from kb_land l where l.i >= 0 and l.i < 42940 and not exists (select 1 from kb_cells c where c.i = l.i)
       and exists (select 1 from (values (-190), (190), (-1), (1)) d(d)
                     left join kb_land q on q.i = l.i + d.d and q.i < 42940
                     left join kb_cells c on c.i = l.i + d.d
                    where not (d.d in (-190, 190) or (l.i + d.d) / 190 = l.i / 190) or q.i is null or c.nation_id <> n)
    union
    select l.i from o cross join (values (-190), (190), (-1), (1)) d(d)
      join kb_land l on l.i = o.i + d.d
     where (d.d in (-190, 190) or (o.i + d.d) / 190 = o.i / 190) and l.i < 42940
       and not exists (select 1 from kb_cells c where c.i = l.i))
  -- 外とつながらない空き地は、まわりがすべてこの国なので、穴として埋める
  insert into kb_cells(i, nation_id)
  select h.i, n from (select l.i from kb_land l where l.i >= 0 and l.i < 42940 and not exists (select 1 from kb_cells c where c.i = l.i)
                      except select o.i from o) h;
  get diagnostics k = row_count;
  if k > 0 then
    delete from kb_cells where i in (
      select i from kb_cells where nation_id = n and i <> v_cap and i < 42940 order by _kb_d2(i, v_cap) desc, i desc limit k);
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
    select distinct o.nation_id from kb_cells a cross join (values (-190), (190), (-1), (1)) d(d)
      join kb_cells o on o.i = a.i + d.d
     where a.nation_id = n and a.i < 42940 and o.nation_id <> n and (d.d in (-190, 190) or (a.i + d.d) / 190 = a.i / 190)
  loop
    -- 引っ越しさせるのは小さな国だけ（大きな国は、海と1つの国にしか接していなくても動かさない）
    if (select count(*) from kb_cells where nation_id = m) <= 200 and not exists (
      select 1 from kb_cells x cross join (values (-190), (190), (-1), (1)) d(d)
        join kb_land l on l.i = x.i + d.d
        left join kb_cells y on y.i = l.i
       where x.nation_id = m and x.i < 42940 and l.i >= 0 and l.i < 42940 and (d.d in (-190, 190) or (x.i + d.d) / 190 = x.i / 190)
         and (y.i is null or y.nation_id not in (n, m))) then
      -- 空いた陸地のうち、ほかの国からいちばん離れたところ
      select f.i into c from (select l.i from kb_land l where l.i >= 0 and l.i < 42940 and l.isle is null
                                 and not exists (select 1 from kb_cells z where z.i = l.i) order by random() limit 300) f
       order by (select min((f.i / 190 - z.cap / 190)^2 + (f.i % 190 - z.cap % 190)^2) from kb_nations z where z.cap is not null and z.id <> m) desc nulls first limit 1;   -- ほかの国の首都からいちばん遠いところ
      if c is null then continue; end if;
      delete from kb_cells where nation_id = m and i < 42940;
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
  select l.i into v_cap from (select i from kb_land l0 where l0.i >= 0 and l0.isle is null and not exists (select 1 from kb_cells c where c.i = l0.i) order by random() limit 400) l
   order by (select coalesce(min((l.i / 190 - n2.cap / 190)^2 + (l.i % 190 - n2.cap % 190)^2), 99999) from kb_nations n2 where n2.cap is not null) desc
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
declare p kb_players; cost int; have int; nid bigint; bid bigint; sl int; sx int; sy int; v_ra int; v_rb int;
begin
  p := _kb_auth(p_id, p_ph);
  select * into p from kb_players where id = p.id for update;
  cost := case p_kind when 'land' then 300 when 'castle' then 500 when 'port' then 600 when 'balloon' then 600 when 'pioneer' then 1200 when 'rail' then 400 when 'fence' then 1200 end;
  if cost is null then return '{"err":"bad"}'; end if;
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
  if p_kind = 'rail' then
    -- 空いている島のうち、自国にいちばん近いもの
    -- 空いている島のうち、自国（本土の領地）にいちばん近いもの。距離は地図の上での位置で測る
    select s.id, s.ox, s.oy into sl, sx, sy from kb_isles s where not exists (select 1 from kb_buildings b where b.slot = s.id)
     order by (select min((c.i / 190 - (s.oy + 50))^2 + (c.i % 190 - (s.ox + 95))^2) from kb_cells c where c.nation_id = nid and c.i < 42940), s.id limit 1;
    if sl is null then return '{"err":"sea"}'; end if;
    select c.i into v_ra from kb_cells c where c.nation_id = nid and c.i < 42940 order by (c.i / 190 - (sy + 50))^2 + (c.i % 190 - (sx + 95))^2, c.i limit 1;
    if v_ra is null then return '{"err":"bad"}'; end if;
    select x into v_rb from kb_isles s, unnest(s.cells) x where s.id = sl
     order by (sy + (x - 23940 - (sl - 1) * 19000) / 190 - v_ra / 190)^2 + (sx + (x - 23940 - (sl - 1) * 19000) % 190 - v_ra % 190)^2, x limit 1;
    insert into kb_buildings(owner, kind, slot, ra, rb) values (p.id, p_kind, sl, v_ra, v_rb) returning id into bid;
    insert into kb_land(i, isle) select x, bid from kb_isles s, unnest(s.cells) x where s.id = sl
      on conflict (i) do update set isle = excluded.isle;
  else
    insert into kb_buildings(owner, kind) values (p.id, p_kind);
  end if;
  update kb_players set spent = spent + cost where id = p.id;
  perform _kb_lg(null, null, p.id, 'l', case p_kind when 'castle' then '城' when 'port' then '船場' when 'balloon' then '気球のりば' when 'pioneer' then '開拓使' when 'fence' then '鉄柵' else '海上鉄道' end || 'を建てた（' || cost || '両）');
  if p_kind = 'rail' then perform _kb_rebalance(nid); end if;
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
  with t as (select i from kb_cells where nation_id = p_nation and i <> scap order by (i >= 42940), _kb_d2(i, bcap), i limit p_n),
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
