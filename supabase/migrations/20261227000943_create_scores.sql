-- 難易度別オンラインランキング
-- 登録された得点は順位に関係なくすべて残す。画面に出すのは1人1行（最高得点）の上位100人。
-- 表は外から直接読み書きできない。ゲームは下の2つの関数だけを使う。

create table public.scores (
  id bigint generated always as identity primary key,
  run_id uuid not null unique,              -- 1プレイごとの番号。通信のやり直しによる二重登録を防ぐ
  player_id uuid not null,                  -- ブラウザごとの乱数。本人の順位を出すためだけに使い、他人には返さない
  difficulty text not null check (difficulty in ('beginner', 'easy', 'normal', 'hard', 'nightmare', 'ai')),
  name text not null check (char_length(name) between 1 and 10),
  score integer not null check (score between 1 and 99999999),
  created_at timestamptz not null default now()
);

create index scores_best_idx on public.scores (difficulty, player_id, score desc, created_at, id);

alter table public.scores enable row level security;
revoke all on public.scores from public, anon, authenticated;

-- ランキングの取得。同点なら先に出した人が上
create function public.get_ranking(p_difficulty text, p_player uuid default null, p_score integer default null)
returns json
language sql
stable
security definer
set search_path = ''
as $$
  with best as (
    select distinct on (s.player_id) s.player_id, s.name, s.score, s.created_at, s.id
    from public.scores s
    where s.difficulty = p_difficulty
    order by s.player_id, s.score desc, s.created_at, s.id
  ), ranked as (
    select b.*, row_number() over (order by b.score desc, b.created_at, b.id) as rk
    from best b
  )
  select json_build_object(
    'total', (select count(*) from ranked),
    'top', coalesce((
      select json_agg(json_build_object(
        'rank', r.rk, 'name', r.name, 'score', r.score, 'at', r.created_at,
        'me', coalesce(r.player_id = p_player, false)) order by r.rk)
      from ranked r where r.rk <= 100), '[]'::json),
    'me', (select json_build_object('rank', r.rk, 'name', r.name, 'score', r.score)
           from ranked r where r.player_id = p_player),
    'preview', case when p_score is not null then
      1 + (select count(*) from ranked r where r.score >= p_score and r.player_id is distinct from p_player) end
  );
$$;

-- 得点の登録。登録後の最新ランキングを返す
create function public.submit_score(p_run uuid, p_player uuid, p_difficulty text, p_name text, p_score integer)
returns json
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_name text := btrim(regexp_replace(
    regexp_replace(p_name, '[\u0001-\u001F\u007F-\u009F\u200B-\u200F\u2028-\u202E\u2060-\u206F\uFEFF]', '', 'g'),
    '\s+', ' ', 'g'));
begin
  insert into public.scores (run_id, player_id, difficulty, name, score)
  values (p_run, p_player, p_difficulty, v_name, p_score)
  on conflict (run_id) do nothing;
  return public.get_ranking(p_difficulty, p_player);
end;
$$;

revoke all on function public.get_ranking(text, uuid, integer) from public, anon, authenticated;
revoke all on function public.submit_score(uuid, uuid, text, text, integer) from public, anon, authenticated;
grant execute on function public.get_ranking(text, uuid, integer) to anon;
grant execute on function public.submit_score(uuid, uuid, text, text, integer) to anon;
