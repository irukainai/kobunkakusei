-- 調べるだけ（読み取り専用）：国ごとの目標面積と実際の面積
\pset pager off
select n.id, n.delta, x.w as sum_ce, greatest(1, x.w + n.delta) as target,
  (select count(*) from kb_cells c where c.nation_id = n.id) as actual,
  exists (select 1 from kb_cells a cross join (values (-190),(190),(-1),(1)) d(d) join kb_land l on l.i = a.i + d.d
           where a.nation_id = n.id and not exists (select 1 from kb_cells z where z.i = l.i)
             and (d.d in (-190,190) or (a.i + d.d)/190 = a.i/190)) as can_grow,
  x.mem
from kb_nations n
cross join lateral (select coalesce(sum(public._kb_ce(q)),0) w, string_agg(q.name || ':' || public._kb_ce(q) || '(gift ' || q.gift || ')', ', ' order by q.name) mem
                    from kb_players q where q.nation_id = n.id) x
order by n.id;
select count(*) as no_nation from kb_players where nation_id is null;
select (select count(*) from kb_cells) cells_total, (select count(*) from kb_land l where l.i >= 0 and l.i < 23940) land_total;
