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

-- 古い戦争の後始末
create or replace function public._kb_war_expire() returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  update kb_wars set status = 'cancelled' where (status = 'lobby' and created_at < now() - interval '3 minutes')
                                              or (status = 'att_play' and created_at < now() - interval '10 minutes');
  update kb_wars set status = 'expired' where status = 'open' and created_at < now() - interval '24 hours';
  for r in select id from kb_wars where status = 'live' and q_start < now() - interval '10 minutes' loop
    perform _kb_war_finish(r.id);
  end loop;
end $$;

-- リアルタイム戦：時間切れなら次の問題へ、終わっていれば決着
create or replace function public._kb_war_tick(p_war bigint) returns void
language plpgsql security definer set search_path = public as $$
declare w kb_wars;
begin
  select * into w from kb_wars where id = p_war for update;
  if not found or w.status <> 'live' then return; end if;
  if w.cur < 10 and w.pa < 6 and w.pb < 6 and clock_timestamp() > w.q_start + interval '12 seconds' then
    update kb_wars set cur = cur + 1, q_start = clock_timestamp() + interval '1500 milliseconds' where id = p_war;
    select * into w from kb_wars where id = p_war;
  end if;
  if w.cur >= 10 or w.pa >= 6 or w.pb >= 6 then perform _kb_war_finish(p_war); end if;
end $$;

create or replace function public._kb_war_view(p kb_players, p_war bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare w kb_wars;
begin
  select * into w from kb_wars where id = p_war;
  if not found then return null; end if;
  return jsonb_build_object(
    'id', w.id, 'mode', w.mode, 'status', w.status, 'seed', w.seed, 'pool_max', w.pool_max, 'nq', 10,
    'att_nation', w.att_nation, 'def_nation', w.def_nation, 'att_name', w.att_name, 'def_name', w.def_name,
    'att_pname', w.att_pname, 'def_pname', w.def_pname,
    'side', case when p.id = w.att_player then 'a' when p.id = w.def_player then 'b'
                 when p.nation_id = w.att_nation then 'ta' when p.nation_id = w.def_nation then 'tb' else null end,
    'cur', w.cur, 'pa', w.pa, 'pb', w.pb, 'ans', w.ans,
    'ms_to_start', case when w.q_start is null then null else round(extract(epoch from (w.q_start - clock_timestamp())) * 1000)::int end,
    'winner', w.winner, 'loot', w.loot);
end $$;

-- ---------- 記録の保存（単語数も受け取り、国の面積を更新） ----------
drop function if exists public.kb_save(text,text,int,int,bigint,jsonb);
drop function if exists public.kb_save(text,text,int,int,bigint,jsonb,int);
create or replace function public.kb_save(
  p_id text, p_ph text, p_rank int, p_correct int, p_rank_at bigint, p_data jsonb, p_solved int default 0, p_best int default 0
) returns boolean
language plpgsql security definer set search_path = public as $$
declare rk int := greatest(0, least(coalesce(p_rank,0), 99));
        ct int := greatest(0, least(coalesce(p_correct,0), 999999));
        sv int := greatest(0, least(coalesce(p_solved,0), 1000000));
        bt int := greatest(0, least(coalesce(p_best,0), 99));
        nid bigint;
begin
  if pg_column_size(p_data) > 100000 then return false; end if;
  update kb_players
     set rank = rk, correct_total = ct, score = rk::bigint*1000000 + ct, solved = greatest(solved, sv),
         best_rank = greatest(best_rank, rk, bt),
         rank_at = coalesce(p_rank_at, rank_at), data = coalesce(p_data,'{}'::jsonb), updated_at = now()
   where id = p_id and ph = p_ph;
  if not found then return false; end if;
  begin
    nid := _kb_ensure_nation(p_id);
    perform _kb_rebalance(nid);
  exception when others then null;   -- 地図の更新に失敗しても、記録の保存は成功にする
  end;
  return true;
end $$;

-- アカウント削除
create or replace function public.kb_delete(p_id text, p_ph text) returns boolean
language plpgsql security definer set search_path = public as $$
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
create or replace function public.kb_top(p_limit int default 50)
returns table(id text, name text, rank int, correct_total int, score bigint, rank_at bigint)
language sql security definer set search_path = public stable as $$
  select id, name, rank, correct_total, score, rank_at
    from kb_players
   order by score desc, rank_at asc
   limit greatest(1, least(coalesce(p_limit,50), 100));
$$;

-- ---------- 地図 ----------
create or replace function public.kb_land_mask() returns text
language sql security definer set search_path = public stable as $$
  select string_agg(case when l.i is null then '0' else '1' end, '' order by g.i)
    from generate_series(0, 2399) g(i) left join kb_land l on l.i = g.i;
$$;

create or replace function public.kb_world() returns jsonb
language sql security definer set search_path = public stable as $$
  select jsonb_build_object(
    'nations', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'name', n.name, 'cap', n.cap,
        'cells', (select count(*) from kb_cells c where c.nation_id = n.id),
        'solved', (select coalesce(sum(p.solved),0) from kb_players p where p.nation_id = n.id),
        'members', (select coalesce(jsonb_agg(p.name order by p.name), '[]'::jsonb) from kb_players p where p.nation_id = n.id)
      ) order by n.id) from kb_nations n), '[]'::jsonb),
    'cells', coalesce((select jsonb_agg(jsonb_build_array(c.i, c.nation_id)) from kb_cells c), '[]'::jsonb));
$$;

-- 自分の国・招待・戦争
create or replace function public.kb_me(p_id text, p_ph text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p kb_players; nid bigint; res jsonb;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  nid := _kb_ensure_nation(p_id);
  select * into p from kb_players where id = p_id;
  perform _kb_rebalance(nid);
  select jsonb_build_object(
    'nation', (select jsonb_build_object('id', n.id, 'name', n.name, 'delta', n.delta,
        'cells', (select count(*) from kb_cells c where c.nation_id = n.id),
        'members', (select jsonb_agg(jsonb_build_object('name', q.name, 'solved', q.solved, 'best', q.best_rank, 'cells', q.solved / 100 + _kb_bonus(q.best_rank)) order by q.name)
                      from kb_players q where q.nation_id = n.id)) from kb_nations n where n.id = nid),
    'invites', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'nation', n.name, 'from', v.from_pname) order by v.id)
                from kb_invites v join kb_nations n on n.id = v.from_nation
               where v.to_id = p_id and v.created_at > now() - interval '3 days'), '[]'::jsonb),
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
language plpgsql security definer set search_path = public as $$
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
  return 'ok';
end $$;

create or replace function public.kb_accept(p_id text, p_ph text, p_invite bigint) returns text
language plpgsql security definer set search_path = public as $$
declare p kb_players; v kb_invites; old bigint;
begin
  p := _kb_auth(p_id, p_ph);
  select * into v from kb_invites where id = p_invite and to_id = p_id and created_at > now() - interval '3 days';
  if not found then return 'gone'; end if;
  if not exists (select 1 from kb_nations where id = v.from_nation) then delete from kb_invites where id = v.id; return 'gone'; end if;
  if (select count(*) from kb_players where nation_id = v.from_nation) >= 8 then return 'full'; end if;
  old := p.nation_id;
  update kb_players set nation_id = v.from_nation where id = p_id;
  delete from kb_invites where to_id = p_id;
  if old is not null and old <> v.from_nation then
    if exists (select 1 from kb_players where nation_id = old) then perform _kb_rebalance(old);
    else delete from kb_nations where id = old; end if;
  end if;
  perform _kb_rebalance(v.from_nation);
  return 'ok';
end $$;

create or replace function public.kb_decline(p_id text, p_ph text, p_invite bigint) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _kb_auth(p_id, p_ph);
  delete from kb_invites where id = p_invite and to_id = p_id;
  return true;
end $$;

create or replace function public.kb_leave(p_id text, p_ph text) returns text
language plpgsql security definer set search_path = public as $$
declare p kb_players; old bigint; nid bigint;
begin
  p := _kb_auth(p_id, p_ph);
  old := p.nation_id;
  if old is null or (select count(*) from kb_players where nation_id = old) < 2 then return 'alone'; end if;
  if exists (select 1 from kb_wars where status in ('lobby','att_play','open','live') and (att_nation = old or def_nation = old)) then return 'war'; end if;
  nid := _kb_new_nation(p.name || 'の国');
  update kb_players set nation_id = nid where id = p_id;
  perform _kb_rebalance(old);
  perform _kb_rebalance(nid);
  return 'ok';
end $$;

-- ---------- 戦争 ----------
-- 宣戦。mode は live（リアルタイム）か async（非同期）
create or replace function public.kb_war_declare(p_id text, p_ph text, p_target bigint, p_mode text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p kb_players; nid bigint; tn kb_nations; mn kb_nations; pm int; wid bigint;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  if p_mode not in ('live','async') then return jsonb_build_object('err','mode'); end if;
  nid := _kb_ensure_nation(p_id);
  select * into tn from kb_nations where id = p_target;
  if not found then return jsonb_build_object('err','nonation'); end if;
  if tn.id = nid then return jsonb_build_object('err','self'); end if;
  select * into mn from kb_nations where id = nid;
  if exists (select 1 from kb_wars where status in ('lobby','att_play','open','live') and att_nation = nid) then return jsonb_build_object('err','busy'); end if;
  if exists (select 1 from kb_wars where status in ('lobby','att_play','open','live')
              and ((att_nation = nid and def_nation = tn.id) or (att_nation = tn.id and def_nation = nid))) then return jsonb_build_object('err','already'); end if;
  if exists (select 1 from kb_wars where status = 'done' and finished_at > now() - interval '30 minutes'
              and ((att_nation = nid and def_nation = tn.id) or (att_nation = tn.id and def_nation = nid))) then return jsonb_build_object('err','cooldown'); end if;
  select least(p.rank, coalesce(max(rank), 0)) into pm from kb_players where nation_id = tn.id;
  insert into kb_wars(mode, att_nation, def_nation, att_name, def_name, att_player, att_pname, seed, pool_max, status)
  values (p_mode, nid, tn.id, mn.name, tn.name, p.id, p.name, floor(random()*2147483646)::int + 1, greatest(0, coalesce(pm,0)),
          case when p_mode = 'live' then 'lobby' else 'att_play' end)
  returning id into wid;
  return jsonb_build_object('war', _kb_war_view(p, wid));
end $$;

-- リアルタイム戦に、守る側として参戦
create or replace function public.kb_war_join(p_id text, p_ph text, p_war bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p kb_players; w kb_wars; a kb_players;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  select * into w from kb_wars where id = p_war for update;
  if not found or w.mode <> 'live' or w.status <> 'lobby' or p.nation_id is distinct from w.def_nation then
    return jsonb_build_object('err','gone');
  end if;
  select * into a from kb_players where id = w.att_player;
  update kb_wars set def_player = p.id, def_pname = p.name, status = 'live', cur = 0,
         pool_max = greatest(0, least(coalesce(a.rank,0), p.rank)),
         q_start = clock_timestamp() + interval '4 seconds',
         ans = (select jsonb_agg('{"w":null,"a":false,"b":false}'::jsonb) from generate_series(1,10))
   where id = p_war;
  return jsonb_build_object('war', _kb_war_view(p, p_war));
end $$;

create or replace function public.kb_war_state(p_id text, p_ph text, p_war bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p kb_players;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  perform _kb_war_tick(p_war);
  return _kb_war_view(p, p_war);
end $$;

-- リアルタイム戦：1問ぶんの答え（早い者勝ち）
create or replace function public.kb_war_answer(p_id text, p_ph text, p_war bigint, p_q int, p_ok boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p kb_players; w kb_wars; side text; cell jsonb;
begin
  p := _kb_auth(p_id, p_ph);
  select * into w from kb_wars where id = p_war for update;
  if not found then return null; end if;
  side := case when p.id = w.att_player then 'a' when p.id = w.def_player then 'b' else null end;
  if w.status = 'live' and side is not null and p_q = w.cur and w.cur < 10 and clock_timestamp() >= w.q_start then
    cell := w.ans -> w.cur;
    if (cell ->> side)::boolean is not true and cell ->> 'w' is null then
      if p_ok then
        update kb_wars set ans = jsonb_set(jsonb_set(ans, array[cur::text,'w'], to_jsonb(side)), array[cur::text,side], 'true'::jsonb),
               pa = pa + case when side = 'a' then 1 else 0 end, pb = pb + case when side = 'b' then 1 else 0 end,
               cur = cur + 1, q_start = clock_timestamp() + interval '1500 milliseconds'
         where id = p_war;
      else
        update kb_wars set ans = jsonb_set(ans, array[cur::text,side], 'true'::jsonb) where id = p_war;
        select * into w from kb_wars where id = p_war;
        if (w.ans -> w.cur ->> 'a')::boolean and (w.ans -> w.cur ->> 'b')::boolean then
          update kb_wars set cur = cur + 1, q_start = clock_timestamp() + interval '1500 milliseconds' where id = p_war;
        end if;
      end if;
    end if;
  end if;
  perform _kb_war_tick(p_war);
  return _kb_war_view(p, p_war);
end $$;

-- 非同期戦：10問ぶんの結果 [[正解か, ミリ秒], ...] を出す（攻める側が先、守る側があと）
create or replace function public.kb_war_submit(p_id text, p_ph text, p_war bigint, p_res jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p kb_players; w kb_wars; k int; a jsonb; d jsonb; pa_ int := 0; pb_ int := 0; aok boolean; dok boolean; am int; dm int;
begin
  p := _kb_auth(p_id, p_ph);
  perform _kb_war_expire();
  if jsonb_typeof(p_res) <> 'array' or jsonb_array_length(p_res) <> 10 then return jsonb_build_object('err','bad'); end if;
  select * into w from kb_wars where id = p_war for update;
  if not found or w.mode <> 'async' then return jsonb_build_object('err','gone'); end if;
  if w.status = 'att_play' and p.id = w.att_player then
    update kb_wars set att_res = p_res, status = 'open', created_at = now() where id = p_war;
  elsif w.status = 'open' and p.nation_id = w.def_nation then
    update kb_wars set def_res = p_res, def_player = p.id, def_pname = p.name where id = p_war;
    a := w.att_res; d := p_res;
    for k in 0 .. 9 loop
      aok := coalesce((a -> k ->> 0)::boolean, false); dok := coalesce((d -> k ->> 0)::boolean, false);
      am := coalesce((a -> k ->> 1)::int, 12000); dm := coalesce((d -> k ->> 1)::int, 12000);
      if aok and (not dok or am < dm) then pa_ := pa_ + 1;
      elsif dok and (not aok or dm < am) then pb_ := pb_ + 1; end if;
    end loop;
    update kb_wars set pa = pa_, pb = pb_ where id = p_war;
    perform _kb_war_finish(p_war);
  else
    return jsonb_build_object('err','gone');
  end if;
  return jsonb_build_object('war', _kb_war_view(p, p_war));
end $$;

-- 非同期戦の詳細（問題の種 seed などを知るため）
create or replace function public.kb_war_get(p_id text, p_ph text, p_war bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p kb_players; w kb_wars;
begin
  p := _kb_auth(p_id, p_ph);
  select * into w from kb_wars where id = p_war;
  if not found or (w.att_nation is distinct from p.nation_id and w.def_nation is distinct from p.nation_id) then return null; end if;
  return jsonb_build_object('war', _kb_war_view(p, p_war),
    'att_res', case when w.status = 'done' then w.att_res end, 'def_res', case when w.status = 'done' then w.def_res end);
end $$;

-- ---------- 公開する関数（内部の道具は公開しない） ----------
revoke all on function public._kb_d2(int,int), public._kb_auth(text,text), public._kb_rebalance(bigint), public._kb_new_nation(text),
  public._kb_ensure_nation(text), public._kb_war_finish(bigint), public._kb_war_expire(), public._kb_war_tick(bigint),
  public._kb_war_view(public.kb_players, bigint), public._kb_bonus(int) from public, anon, authenticated;

grant execute on function public.kb_login(text,text,text,int,bigint,jsonb) to anon;
grant execute on function public.kb_get(text,text) to anon;
grant execute on function public.kb_save(text,text,int,int,bigint,jsonb,int,int) to anon;
grant execute on function public.kb_delete(text,text) to anon;
grant execute on function public.kb_top(int) to anon;
grant execute on function public.kb_land_mask() to anon;
grant execute on function public.kb_world() to anon;
grant execute on function public.kb_me(text,text) to anon;
grant execute on function public.kb_invite(text,text,text) to anon;
grant execute on function public.kb_accept(text,text,bigint) to anon;
grant execute on function public.kb_decline(text,text,bigint) to anon;
grant execute on function public.kb_leave(text,text) to anon;
grant execute on function public.kb_war_declare(text,text,bigint,text) to anon;
grant execute on function public.kb_war_join(text,text,bigint) to anon;
grant execute on function public.kb_war_state(text,text,bigint) to anon;
grant execute on function public.kb_war_answer(text,text,bigint,int,boolean) to anon;
grant execute on function public.kb_war_submit(text,text,bigint,jsonb) to anon;
grant execute on function public.kb_war_get(text,text,bigint) to anon;
