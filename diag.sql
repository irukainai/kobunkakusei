select n.id, n.name, (select count(*) from kb_cells c where c.nation_id = n.id) cur,
       greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta) tgt
  from kb_nations n where exists (select 1 from kb_players p where p.nation_id = n.id)
   and (select count(*) from kb_cells c where c.nation_id = n.id) <> greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta);
select name, now() - last_seen ago from kb_players order by last_seen desc nulls last limit 5;
select pg_get_functiondef('_kb_grow(bigint,int,boolean)'::regprocedure) like '%materialized%' new_grow;
