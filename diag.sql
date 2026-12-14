select (select count(*) from kb_land) land, (select max(i) from kb_land) maxi, exists (select 1 from kb_meta where k = 'worldmap-2') done;
select count(*) nations, count(*) filter (where cur <> tgt) off_target, sum(cur) cur from (
  select (select count(*) from kb_cells c where c.nation_id = n.id) cur,
         greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta) tgt
    from kb_nations n where exists (select 1 from kb_players p where p.nation_id = n.id)) z;
select n.name, n.cap % 1000 x, n.cap / 1000 y, (select count(*) from kb_cells c where c.nation_id = n.id) cells from kb_nations n where n.cap is not null order by 4 desc limit 6;
