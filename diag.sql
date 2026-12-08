-- 調べるだけ（読み取り専用）：地図を戻したあと
\pset pager off
select k from kb_meta where k = 'restore-0848-1';
select n.id, n.name, n.cap, n.ex, (select count(*) from kb_cells where nation_id=n.id) cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + delta tgt from kb_nations n order by id;
select txt, created_at from kb_log where created_at > '2026-12-08 09:00+00' and (txt like '%🏕%' or txt like '%🗺%') order by id desc limit 10;
