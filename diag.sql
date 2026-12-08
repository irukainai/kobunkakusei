-- 調べるだけ（読み取り専用）：取り消しのあと、カルテルの国が戻っているか
\pset pager off
select now(), n.id, n.name, (select count(*) from kb_cells where nation_id=n.id) as cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + delta as tgt from kb_nations n where id in (3,32);
select id, n, created_at, undone from kb_landbuys order by id desc limit 3;
