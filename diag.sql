-- 調べるだけ（読み取り専用）：全員450両の贈り物
\pset pager off
select k from kb_meta where k = 'gift-all-450-1';
select name, created_at, gift_gold, public._kb_gold(p) as gold_now from kb_players p order by created_at;
