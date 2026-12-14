select n.id, n.name, (select count(*) from kb_cells c where c.nation_id = n.id) cur,
       greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta) tgt, n.delta, array_length(n.ex, 1) ex
  from kb_nations n where exists (select 1 from kb_players p where p.nation_id = n.id)
   and (select count(*) from kb_cells c where c.nation_id = n.id) <> greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta);
select p.name, _kb_ce(p) ce, p.bought, p.gift, p.wl, p.solved from kb_players p order by 2 desc limit 6;
select count(*) free_land from kb_land l where not exists (select 1 from kb_cells c where c.i = l.i);
