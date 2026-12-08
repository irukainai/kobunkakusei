-- 調べるだけ（読み取り専用）：時間制限と、関数ごとの実行時間
\pset pager off
select rolname, rolconfig from pg_roles where rolname in ('anon','authenticated','authenticator','postgres');
select calls, round(mean_exec_time) as mean_ms, round(max_exec_time) as max_ms, left(regexp_replace(query,'\s+',' ','g'),90) q
  from extensions.pg_stat_statements where query ilike '%kb_me%' or query ilike '%kb_world%' or query ilike '%kb_buy_land%' order by max_exec_time desc limit 15;
