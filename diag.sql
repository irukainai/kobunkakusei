-- 調べるだけ（読み取り専用）：広げる処理の各部分の時間
\pset pager off
\timing on
-- _kb_fill の「外とつながる空き地」探し（潮騒の国 31）
with recursive o(i) as (
    select l.i from kb_land l where l.i >= 0 and l.i < 23940 and not exists (select 1 from kb_cells c where c.i = l.i)
       and exists (select 1 from (values (-190), (190), (-1), (1)) d(d)
                     left join kb_land q on q.i = l.i + d.d and q.i < 23940
                     left join kb_cells c on c.i = l.i + d.d
                    where not (d.d in (-190, 190) or (l.i + d.d) / 190 = l.i / 190) or q.i is null or c.nation_id <> 31)
    union
    select l.i from o cross join (values (-190), (190), (-1), (1)) d(d)
      join kb_land l on l.i = o.i + d.d
     where (d.d in (-190, 190) or (o.i + d.d) / 190 = o.i / 190) and l.i < 23940
       and not exists (select 1 from kb_cells c where c.i = l.i))
select count(*) from (select l.i from kb_land l where l.i >= 0 and l.i < 23940 and not exists (select 1 from kb_cells c where c.i = l.i) except select o.i from o) h;
-- _kb_grow の候補（31）
select count(*), min(public._kb_d2(t.i, 2797)) from (select distinct m.i + o.d as i from kb_cells m cross join (values (-190), (190), (-1), (1)) o(d)
  where m.nation_id = 31 and (o.d in (-190, 190) or (m.i + o.d) / 190 = m.i / 190)) t join kb_land l on l.i = t.i where not exists (select 1 from kb_cells c where c.i = t.i);
select count(*), min(public._kb_d2(t.i, 21535)) from (select distinct m.i + o.d as i from kb_cells m cross join (values (-190), (190), (-1), (1)) o(d)
  where m.nation_id = 32 and (o.d in (-190, 190) or (m.i + o.d) / 190 = m.i / 190)) t join kb_land l on l.i = t.i where not exists (select 1 from kb_cells c where c.i = t.i);
select count(*) from kb_land l where l.i < 23940 and not exists (select 1 from kb_cells c where c.i = l.i);
select count(*) free_isles from kb_isles s where not exists (select 1 from kb_buildings b where b.slot = s.id);
select b.owner, b.kind, b.slot, b.rb, (select count(*) from kb_land l where l.isle = b.id) isle_land, (select count(*) from kb_land l join kb_cells c on c.i=l.i where l.isle = b.id) isle_used from kb_buildings b where b.kind='rail';
select public._kb_need_rail(31), public._kb_need_rail(32), public._kb_need_rail(3), public._kb_need_rail(27), public._kb_need_rail(34), public._kb_need_rail(52);
select (select count(*) from kb_cells c where c.i=n.cap and c.nation_id=n.id) cap_ok, n.id from kb_nations n where id in (31,32,3,27,34,52);
