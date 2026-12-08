-- 調べるだけ（読み取り専用）：買い取り（08:48）以後の国の動き
\pset pager off
select id, to_id, txt, created_at from kb_log where created_at > '2026-12-08 08:47:00+00' and (txt like '%🏕%' or txt like '%🏝%' or txt like '%移%' or txt like '%飛び地%') order by id;
select distinct on (txt) txt, created_at from kb_log where created_at > '2026-12-08 08:47:00+00' order by txt, created_at;
select n.id, n.name, n.cap, n.ex, (select count(*) from kb_cells where nation_id=n.id) cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + delta tgt from kb_nations n order by id;
