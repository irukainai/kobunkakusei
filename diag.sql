select calls, round(mean_exec_time) mean_ms, round(max_exec_time) max_ms, left(regexp_replace(query, '\s+', ' ', 'g'), 90) q
  from pg_stat_statements where query ilike '%kb\_%' order by max_exec_time desc limit 15;
select name, now() - last_seen ago from kb_players order by last_seen desc nulls last limit 8;
select n.id, n.name, (select count(*) from kb_cells c where c.nation_id = n.id) cur,
       greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta) tgt, array_length(n.ex,1) ex
  from kb_nations n where exists (select 1 from kb_players p where p.nation_id = n.id)
   and (select count(*) from kb_cells c where c.nation_id = n.id) <> greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta);
select count(*) from kb_players where nation_id is null or nation_id not in (select id from kb_nations);
select count(*) nations_without_cap from kb_nations n where cap is null and exists (select 1 from kb_players p where p.nation_id = n.id);
