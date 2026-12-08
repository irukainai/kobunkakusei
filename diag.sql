-- 調べるだけ（読み取り専用）：海上鉄道の差額の返金
\pset pager off
select p.name, l.txt, l.created_at from kb_log l join kb_players p on p.id = l.to_id where l.txt like '🚂 海上鉄道が400両に値下げ%' order by p.name;
select p.name, count(*) as rails, min(b.built_at) from kb_buildings b join kb_players p on p.id = b.owner where b.kind = 'rail' group by p.name;
