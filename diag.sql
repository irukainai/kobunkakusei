-- 調べるだけ（読み取り専用）：地図（面積と目標）と、読み込みの時間
\pset pager off
select now();
select n.id, n.name, n.cap, n.ex, (select count(*) from kb_cells where nation_id=n.id) cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta tgt,
  (select string_agg(q.name||':'||public._kb_share(q), ',') from kb_players q where q.nation_id=n.id) members
 from kb_nations n where exists (select 1 from kb_players q where q.nation_id=n.id) order by cells desc;
select count(*) orphan_cells from kb_cells c where not exists (select 1 from kb_players q where q.nation_id = c.nation_id);
select calls, round(mean_exec_time) mean_ms, round(max_exec_time) max_ms, left(regexp_replace(query,'\s+',' ','g'),60) q from extensions.pg_stat_statements where query like '%pgrst%' order by max_exec_time desc limit 8;
select txt, created_at from kb_log order by id desc limit 15;
