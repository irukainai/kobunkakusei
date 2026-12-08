-- 調べるだけ（読み取り専用）：ベラコキョの国が広がっているか
\pset pager off
select now(), (select count(*) from kb_cells where nation_id=32) as cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=32) + delta as tgt, ex from kb_nations where id=32;
select max(last_seen) from kb_players;
-- Tue Dec  8 08:56:28 UTC 2026
