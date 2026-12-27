-- 世界ランキングを上位100人から上位500人に広げる
-- 表と登録済みの得点は変更しない。関数の引数も権限もそのままなので、公開中の古い画面も動き続ける。
-- 一覧（500行）を返すのはランキング画面を開いたときだけ。プレイ後の順位確認と登録では省き、通信量を増やさない。

create or replace function public.get_ranking(p_difficulty text, p_player uuid default null, p_score integer default null)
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
      from ranked r where r.rk <= 500 and p_score is null), '[]'::json),
    'me', (select json_build_object('rank', r.rk, 'name', r.name, 'score', r.score)
           from ranked r where r.player_id = p_player),
    'preview', case when p_score is not null then
      1 + (select count(*) from ranked r where r.score >= p_score and r.player_id is distinct from p_player) end
  );
$$;

-- 得点の登録。登録後の最新ランキングを返す
create or replace function public.submit_score(p_run uuid, p_player uuid, p_difficulty text, p_name text, p_score integer)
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
  return public.get_ranking(p_difficulty, p_player, p_score);
end;
$$;
