-- 調べるだけ（読み取り専用）：ベラコキョへの贈り物と、土地の購入
\pset pager off
select name, gift_gold, public._kb_gold(p) as gold_now, bought from kb_players p where name = 'ベラコキョ';
select k from kb_meta where k = 'gift-berakokyo-gold-1';
-- 再実行
