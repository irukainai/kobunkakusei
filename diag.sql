select (select count(*) from kb_land) land, (select count(*) from kb_land where i >= 221160) bad_land, (select count(*) from kb_isles) isles,
       (select count(*) from kb_buildings where kind='rail') rails, (select count(*) from kb_cells) cells,
       exists(select 1 from kb_meta where k='worldmap-1') done;
select count(*) nations, count(*) filter (where cur <> tgt) off_target, sum(cur) cur, sum(tgt) tgt, count(*) filter (where array_length(ex,1) > 0) with_ex
  from (select n.id, n.ex, (select count(*) from kb_cells c where c.nation_id = n.id) cur,
               greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta) tgt
          from kb_nations n where exists (select 1 from kb_players p where p.nation_id = n.id)) z;
select n.name, n.cap % 760 x, n.cap / 760 y, (select count(*) from kb_cells c where c.nation_id = n.id) cells from kb_nations n where n.cap is not null order by 4 desc limit 12;
select to_id, txt, created_at from kb_log where txt like '🚆%' order by id;
