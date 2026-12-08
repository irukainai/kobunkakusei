-- 調べるだけ（読み取り専用）：国の面積と目標、最近の買い取りとログ
\pset pager off
select n.id, n.name, n.delta, n.cap, n.ex,
  (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta as tgt,
  (select count(*) from kb_cells c where c.nation_id=n.id) as cells,
  (select count(*) from kb_cells c where c.nation_id=n.id and c.i>=23940) as isle_cells,
  (select string_agg(q.name,',') from kb_players q where q.nation_id=n.id) as members
 from kb_nations n order by cells desc;
select id, buyer, bnation, snation, sname, n, cost, created_at, undone from kb_landbuys order by id desc limit 20;
select id, to_id, k, txt, created_at from kb_log order by id desc limit 40;
select count(*) as empty_land from kb_land l where l.i < 23940 and not exists (select 1 from kb_cells c where c.i=l.i);
