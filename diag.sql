-- 調べるだけ（読み取り専用）：本土を広げたあと
\pset pager off
select k from kb_meta where k = 'mainland-2';
select count(*) land_main, count(*) filter (where not exists (select 1 from kb_cells c where c.i = l.i)) free_main from kb_land l where l.i < 23940;
select n.id, n.name, (select count(*) from kb_cells where nation_id=n.id) cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta tgt, n.ex, public._kb_need_rail(n.id) need_rail
 from kb_nations n where exists (select 1 from kb_players q where q.nation_id=n.id)
  and (cardinality(n.ex) > 0 or (select count(*) from kb_cells where nation_id=n.id) <> (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta) order by id;
select txt, count(*) from kb_log where created_at > now() - interval '30 minutes' group by txt order by 2 desc limit 10;
