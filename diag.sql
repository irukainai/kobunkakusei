-- 調べるだけ（読み取り専用）：450両の贈り物（2回目）
\pset pager off
select k from kb_meta where k like 'gift-all-450%';
select column_default from information_schema.columns where table_name='kb_players' and column_name='gift_gold';
select name, gift_gold, public._kb_gold(p) as gold_now from kb_players p where created_at > '2026-12-07 04:00+00' order by created_at;
