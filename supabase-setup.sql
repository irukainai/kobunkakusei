-- 古文単語 御前問答：ランキング用の設定（政経と同じ Supabase に追加する）
-- Supabase の SQL Editor に丸ごと貼って Run するだけ。政経のテーブルには触りません（名前はすべて kb_ で始まります）。
-- 何度実行しても大丈夫です。

create table if not exists public.kb_players (
  id            text primary key,              -- 名前から作った識別子（クライアントで計算）
  name          text   not null,
  ph            text   not null,               -- 合言葉のハッシュ（外には出さない）
  rank          int    not null default 0,
  correct_total int    not null default 0,
  score         bigint not null default 0,     -- rank * 1000000 + 総正解数
  rank_at       bigint not null default 0,     -- その位に着いた時刻(ms)。同点のとき早い方が上
  data          jsonb  not null default '{}'::jsonb,  -- ★・スロット・出会った貴族
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

-- 表を直接読み書きされないようにする（ポリシーを作らない＝anon は何もできない）
alter table public.kb_players enable row level security;
revoke all on public.kb_players from anon, authenticated;

-- ログイン（なければ登録）。status: created / ok / bad
create or replace function public.kb_login(
  p_id text, p_name text, p_ph text, p_rank int, p_rank_at bigint, p_data jsonb
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.kb_players;
begin
  if p_id !~ '^p[0-9a-f]{32}$' or p_ph !~ '^[0-9a-f]{64}$' then return jsonb_build_object('status','bad'); end if;
  if p_name is null or char_length(p_name) < 1 or char_length(p_name) > 12 then return jsonb_build_object('status','bad'); end if;
  select * into r from kb_players where id = p_id;
  if found then
    if r.ph <> p_ph then return jsonb_build_object('status','bad'); end if;
    return jsonb_build_object('status','ok','name',r.name,'rank',r.rank,'correctTotal',r.correct_total,'rankAt',r.rank_at) || r.data;
  end if;
  insert into kb_players(id,name,ph,rank,score,rank_at,data)
  values (p_id, p_name, p_ph, greatest(0,least(coalesce(p_rank,0),99)), greatest(0,least(coalesce(p_rank,0),99))*1000000,
          coalesce(p_rank_at,0), case when pg_column_size(p_data) < 100000 then coalesce(p_data,'{}'::jsonb) else '{}'::jsonb end);
  return jsonb_build_object('status','created','name',p_name,'rank',greatest(0,least(coalesce(p_rank,0),99)),'correctTotal',0,'rankAt',coalesce(p_rank_at,0)) || coalesce(p_data,'{}'::jsonb);
end $$;

-- 自動ログイン用：合言葉が合えば記録を返す
create or replace function public.kb_get(p_id text, p_ph text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.kb_players;
begin
  select * into r from kb_players where id = p_id and ph = p_ph;
  if not found then return null; end if;
  return jsonb_build_object('name',r.name,'rank',r.rank,'correctTotal',r.correct_total,'rankAt',r.rank_at) || r.data;
end $$;

-- 記録の保存
create or replace function public.kb_save(
  p_id text, p_ph text, p_rank int, p_correct int, p_rank_at bigint, p_data jsonb
) returns boolean
language plpgsql security definer set search_path = public as $$
declare rk int := greatest(0, least(coalesce(p_rank,0), 99));
        ct int := greatest(0, least(coalesce(p_correct,0), 999999));
begin
  if pg_column_size(p_data) > 100000 then return false; end if;
  update kb_players
     set rank = rk, correct_total = ct, score = rk::bigint*1000000 + ct,
         rank_at = coalesce(p_rank_at, rank_at), data = coalesce(p_data,'{}'::jsonb), updated_at = now()
   where id = p_id and ph = p_ph;
  return found;
end $$;

-- アカウント削除
create or replace function public.kb_delete(p_id text, p_ph text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  delete from kb_players where id = p_id and ph = p_ph;
  return found;
end $$;

-- ランキング（上位）。合言葉などは返さない
create or replace function public.kb_top(p_limit int default 50)
returns table(id text, name text, rank int, correct_total int, score bigint, rank_at bigint)
language sql security definer set search_path = public stable as $$
  select id, name, rank, correct_total, score, rank_at
    from kb_players
   order by score desc, rank_at asc
   limit greatest(1, least(coalesce(p_limit,50), 100));
$$;

grant execute on function public.kb_login(text,text,text,int,bigint,jsonb) to anon;
grant execute on function public.kb_get(text,text) to anon;
grant execute on function public.kb_save(text,text,int,int,bigint,jsonb) to anon;
grant execute on function public.kb_delete(text,text) to anon;
grant execute on function public.kb_top(int) to anon;
