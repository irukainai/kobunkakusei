-- 【2/3】古文単語 御前問答：Supabase 設定。1→2→3 の順に、1つずつ SQL Editor に貼って Run してください（何度実行しても大丈夫）。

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
