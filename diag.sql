select count(*) off_target, coalesce(sum(tgt - cur), 0) missing from (
  select (select count(*) from kb_cells c where c.nation_id = n.id) cur,
         greatest(1, (select coalesce(sum(_kb_ce(p)),0) from kb_players p where p.nation_id = n.id) + n.delta) tgt
    from kb_nations n where exists (select 1 from kb_players p where p.nation_id = n.id)) z where cur <> tgt;
select exists (select 1 from kb_meta where k = 'catchup-2') catchup2;
