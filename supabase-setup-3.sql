-- 【3/3】古文単語 御前問答：Supabase 設定。1→2→3 の順に、1つずつ SQL Editor に貼って Run してください（何度実行しても大丈夫）。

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
