-- 調べるだけ（読み取り専用）：本土を2倍にしたあと
\pset pager off
select k from kb_meta where k = 'mainland-3';
select count(*) filter (where i < 42940 and isle is null) main_land, count(*) filter (where i between 23940 and 42939 and isle is not null) stray_isle,
       count(*) filter (where i >= 175940 and i < 194940) isle9 from kb_land;
select count(*) free_main from kb_land l where l.i < 42940 and l.isle is null and not exists (select 1 from kb_cells c where c.i = l.i);
select id, ox, oy from kb_isles order by id;
select slot, rb, (select count(*) from kb_cells c join kb_land l on l.i=c.i where l.isle=b.id) owned from kb_buildings b where kind='rail' order by slot;
select n.name, (select count(*) from kb_cells where nation_id=n.id) cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta tgt
 from kb_nations n where exists (select 1 from kb_players q where q.nation_id=n.id)
  and (select count(*) from kb_cells where nation_id=n.id) <> (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta;
select calls, round(mean_exec_time) mean_ms, round(max_exec_time) max_ms from extensions.pg_stat_statements where query like '%pgrst%' order by calls desc limit 5;
