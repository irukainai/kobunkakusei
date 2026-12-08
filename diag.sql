-- 調べるだけ（読み取り専用）：戦争で得た領地の取り分
\pset pager off
select k from kb_meta where k = 'war-wl-1';
select p.name, n.name nation, p.wl, public._kb_share(p) share from kb_players p join kb_nations n on n.id = p.nation_id where p.wl > 0 or p.nation_id in (select nation_id from kb_players group by 1 having count(*) > 1) order by n.name, p.name;
select n.name, n.delta, (select count(*) from kb_cells where nation_id=n.id) cells, (select coalesce(sum(public._kb_ce(q)),0) from kb_players q where q.nation_id=n.id) + n.delta tgt from kb_nations n where id in (select nation_id from kb_players where wl > 0);
