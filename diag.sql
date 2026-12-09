-- 調べるだけ（読み取り専用）：直したあとの地図
\pset pager off
select k from kb_meta where k = 'catchup-1';
select n.id, n.name, (select count(*) from kb_cells where nation_id=n.id) cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta tgt, public._kb_need_rail(n.id) need_rail
 from kb_nations n where exists (select 1 from kb_players q where q.nation_id=n.id)
  and (select count(*) from kb_cells where nation_id=n.id) <> (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta order by id;
select txt, created_at from kb_log where created_at > now() - interval '10 minutes' order by id desc limit 10;
select count(*) free_main from kb_land l where l.i < 23940 and not exists (select 1 from kb_cells c where c.i = l.i);
