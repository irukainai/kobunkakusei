-- 【1/3】古文単語 御前問答：Supabase 設定。1→2→3 の順に、1つずつ SQL Editor に貼って Run してください（何度実行しても大丈夫）。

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
  updated_at    timestamptz not null default now()
);

-- 表を直接読み書きされないようにする（ポリシーを作らない＝anon は何もできない）
alter table public.kb_players enable row level security;
revoke all on public.kb_players from anon, authenticated;

-- ログイン（なければ登録）。status: created / ok / bad
create or replace function public.kb_login(
  p_id text, p_name text, p_ph text, p_rank int, p_rank_at bigint, p_data jsonb
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.kb_players;
begin
  if p_id !~ '^p[0-9a-f]{32}$' or p_ph !~ '^[0-9a-f]{64}$' then return jsonb_build_object('status','bad'); end if;
  if p_name is null or char_length(p_name) < 1 or char_length(p_name) > 12 then return jsonb_build_object('status','bad'); end if;
  select * into r from kb_players where id = p_id;
  if found then
    if r.ph <> p_ph then return jsonb_build_object('status','bad'); end if;
    return jsonb_build_object('status','ok','name',r.name,'rank',r.rank,'bestRank',r.best_rank,'correctTotal',r.correct_total,'rankAt',r.rank_at) || r.data;
  end if;
  insert into kb_players(id,name,ph,rank,score,rank_at,data)
  values (p_id, p_name, p_ph, greatest(0,least(coalesce(p_rank,0),99)), greatest(0,least(coalesce(p_rank,0),99))*1000000,
          coalesce(p_rank_at,0), case when pg_column_size(p_data) < 100000 then coalesce(p_data,'{}'::jsonb) else '{}'::jsonb end);
  return jsonb_build_object('status','created','name',p_name,'rank',greatest(0,least(coalesce(p_rank,0),99)),'correctTotal',0,'rankAt',coalesce(p_rank_at,0)) || coalesce(p_data,'{}'::jsonb);
end $$;

-- 自動ログイン用：合言葉が合えば記録を返す
create or replace function public.kb_get(p_id text, p_ph text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.kb_players;
begin
  select * into r from kb_players where id = p_id and ph = p_ph;
  if not found then return null; end if;
  return jsonb_build_object('name',r.name,'rank',r.rank,'bestRank',r.best_rank,'correctTotal',r.correct_total,'rankAt',r.rank_at) || r.data;
end $$;

-- ====================================================================
--  天下取り（地図・同盟・戦争）
-- ====================================================================
-- 地図は 60×40 のマス目。マス番号 i = y*60 + x。
alter table public.kb_players add column if not exists nation_id bigint;
alter table public.kb_players add column if not exists words int not null default 0;    -- （旧）解いた単語の種類数。いまは使わない
alter table public.kb_players add column if not exists solved int not null default 0;   -- 正解した総数（貴族戦・練習・戦争すべて）
alter table public.kb_players add column if not exists best_rank int not null default 0; -- いままでに退けた貴族の数の最高（打ち首で下がらない）

create table if not exists public.kb_land (i int primary key);     -- 陸地のマス
insert into public.kb_land(i)
select y*60 + x from generate_series(0,59) x, generate_series(0,39) y
 where power((x-29.5)/27.0,2) + power((y-19.5)/17.5,2) + 0.12*sin(x*0.55) + 0.12*cos(y*0.7) + 0.08*sin((x+y)*0.45) < 1.0
on conflict do nothing;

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
  att_res jsonb, def_res jsonb,
  winner text, loot int not null default 0,
  created_at timestamptz not null default now(), finished_at timestamptz
);
alter table public.kb_nations enable row level security;
alter table public.kb_cells   enable row level security;
alter table public.kb_invites enable row level security;
alter table public.kb_wars    enable row level security;
alter table public.kb_land    enable row level security;
revoke all on public.kb_nations, public.kb_cells, public.kb_invites, public.kb_wars, public.kb_land from anon, authenticated;

-- ---------- 内部の道具（外からは呼べない） ----------
create or replace function public._kb_d2(a int, b int) returns int
language sql immutable as $$
  select ((a%60)-(b%60))*((a%60)-(b%60)) + ((a/60)-(b/60))*((a/60)-(b/60));
$$;

-- 貴族を退けた数 r に対する領土ボーナス：最終3人（21〜23人目）は30マスずつ、ほかは5マスずつ
create or replace function public._kb_bonus(r int) returns int
language sql immutable as $$
  select 5 * least(greatest(r,0), 20) + 30 * greatest(0, least(r,23) - 20);
$$;

create or replace function public._kb_auth(p_id text, p_ph text) returns public.kb_players
language plpgsql security definer set search_path = public as $$
declare r public.kb_players;
begin
  select * into r from kb_players where id = p_id and ph = p_ph;
  if not found then raise exception 'auth'; end if;
  return r;
end $$;

-- 国の面積を目標に合わせる（目標 = 仲間ごとの「正解100問につき1マス + 貴族撃破ボーナス」の合計 + 戦果）
create or replace function public._kb_rebalance(n bigint) returns void
language plpgsql security definer set search_path = public as $$
declare v_cap int; v_delta int; w int; tgt int; cur int; k int; nxt int;
begin
  select cap, delta into v_cap, v_delta from kb_nations where id = n for update;
  if not found then return; end if;
  select coalesce(sum(solved / 100 + _kb_bonus(best_rank)),0) into w from kb_players where nation_id = n;
  tgt := greatest(1, w + v_delta);
  select count(*) into cur from kb_cells where nation_id = n;
  if cur > tgt then
    delete from kb_cells where i in (
      select i from kb_cells where nation_id = n and i <> v_cap order by _kb_d2(i, v_cap) desc, i desc limit cur - tgt);
  else
    for k in 1 .. (tgt - cur) loop
      select l.i into nxt from kb_land l
       where not exists (select 1 from kb_cells c where c.i = l.i)
         and exists (select 1 from kb_cells m where m.nation_id = n and (
               (m.i = l.i - 1 and l.i % 60 > 0) or (m.i = l.i + 1 and l.i % 60 < 59) or m.i = l.i - 60 or m.i = l.i + 60))
       order by _kb_d2(l.i, v_cap), l.i limit 1;
      exit when nxt is null;
      insert into kb_cells(i, nation_id) values (nxt, n);
    end loop;
  end if;
end $$;

-- 新しい国を作る（首都は、ほかの首都から遠い空きマス）
create or replace function public._kb_new_nation(p_name text) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_cap int; nid bigint;
begin
  select l.i into v_cap from kb_land l
   where not exists (select 1 from kb_cells c where c.i = l.i)
   order by (select coalesce(min(_kb_d2(l.i, n2.cap)), 99999) from kb_nations n2 where n2.cap is not null) desc, random()
   limit 1;
  if v_cap is null then raise exception 'map full'; end if;
  insert into kb_nations(name, cap) values (p_name, v_cap) returning id into nid;
  insert into kb_cells(i, nation_id) values (v_cap, nid);
  return nid;
end $$;

create or replace function public._kb_ensure_nation(p_id text) returns bigint
language plpgsql security definer set search_path = public as $$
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

-- 戦争を終わらせて、勝った国が負けた国の領域の30%を得る
create or replace function public._kb_war_finish(p_war bigint) returns void
language plpgsql security definer set search_path = public as $$
declare w kb_wars; win_n bigint; los_n bigint; win_cap int; los_cap int; los_cnt int; n int; win text;
begin
  select * into w from kb_wars where id = p_war for update;
  if not found or w.status in ('done','cancelled','expired') then return; end if;
  win := case when w.pa > w.pb then 'att' when w.pb > w.pa then 'def' else 'draw' end;
  n := 0;
  if win <> 'draw' then
    win_n := case when win = 'att' then w.att_nation else w.def_nation end;
    los_n := case when win = 'att' then w.def_nation else w.att_nation end;
    select cap into win_cap from kb_nations where id = win_n;
    select cap into los_cap from kb_nations where id = los_n;
    if win_cap is not null and los_cap is not null then
      select count(*) into los_cnt from kb_cells where nation_id = los_n;
      n := floor(los_cnt * 0.30)::int;
      if n < 1 and los_cnt > 1 then n := 1; end if;
      n := least(n, los_cnt - 1);
      if n > 0 then
        update kb_cells set nation_id = win_n where i in (
          select i from kb_cells where nation_id = los_n and i <> los_cap order by _kb_d2(i, win_cap), i limit n);
        get diagnostics n = row_count;
        update kb_nations set delta = delta + n where id = win_n;
        update kb_nations set delta = delta - n where id = los_n;
        perform _kb_rebalance(win_n);
        perform _kb_rebalance(los_n);
      end if;
    end if;
  end if;
  update kb_wars set status = 'done', winner = win, loot = n, finished_at = now() where id = p_war;
end $$;
