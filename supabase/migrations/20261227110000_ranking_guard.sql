-- 世界ランキングの不正対策
-- 1. プレイ開始時にサーバーが番号を発行し、その番号でしか登録できない（1プレイ1回まで）
-- 2. 開始から登録までの実際の経過時間に対して、あり得ない得点は受け付けない
-- 3. 同じ接続元からの短時間の大量の開始・登録を止める
-- 登録済みの得点は変更しない。
--
-- 上限の決め方：残機が減らない自動プレイで40分測った得点の、どの時点でもおよそ2倍以上になる線。
-- ゲームの得点のバランスを変えたら、score_limits の数字も見直すこと。

create table public.score_limits (
  difficulty text primary key,
  base integer not null,                    -- 開始直後から認める点
  per_second integer not null               -- 1秒ごとに増える上限
);
insert into public.score_limits values
  ('beginner', 60000, 4000), ('easy', 80000, 7000), ('normal', 120000, 10000),
  ('hard', 150000, 16000), ('nightmare', 250000, 27000), ('ai', 150000, 400);

create table public.runs (
  id uuid primary key default gen_random_uuid(),
  difficulty text not null references public.score_limits (difficulty),
  source text,                              -- 接続元を元に戻せない形に変えた値。大量送信を止めるためだけに使う
  started_at timestamptz not null default now(),
  submitted_at timestamptz
);
create index runs_source_idx on public.runs (source, started_at);
create index runs_started_idx on public.runs (started_at);

create table public.guard_secret (
  only_row boolean primary key default true check (only_row),
  salt text not null
);
insert into public.guard_secret (salt) values (gen_random_uuid()::text || gen_random_uuid()::text);

alter table public.score_limits enable row level security;
alter table public.runs enable row level security;
alter table public.guard_secret enable row level security;
revoke all on public.score_limits, public.runs, public.guard_secret from public, anon, authenticated;

-- 接続元のアドレスを、秘密の文字列と混ぜて元に戻せない値にする。アドレスそのものは保存しない
create function public.request_source()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_headers json := nullif(current_setting('request.headers', true), '')::json;
  v_ip text := coalesce(v_headers ->> 'cf-connecting-ip', btrim(split_part(v_headers ->> 'x-forwarded-for', ',', 1)));
begin
  if coalesce(v_ip, '') = '' then return null; end if;
  return encode(sha256(convert_to(v_ip || (select g.salt from public.guard_secret g), 'UTF8')), 'hex');
end;
$$;

-- プレイ開始。{"run": 番号} か {"error": "rate"} を返す
create function public.start_run(p_difficulty text)
returns json
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_source text := public.request_source();
  v_run uuid;
begin
  delete from public.runs r where r.started_at < now() - interval '2 days';
  if v_source is not null and (
    select count(*) from public.runs r
    where r.source = v_source and r.started_at > now() - interval '10 minutes') >= 100 then
    return json_build_object('error', 'rate');
  end if;
  insert into public.runs (difficulty, source) values (p_difficulty, v_source) returning id into v_run;
  return json_build_object('run', v_run);
end;
$$;

-- 得点の登録。断るときは {"error": "run" | "score" | "rate"} を返す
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
  v_run public.runs%rowtype;
  v_max bigint;
begin
  select * into v_run from public.runs r where r.id = p_run for update;
  -- 登録は済んだのに返事が届かず、もう一度送られてきたとき
  if exists (select 1 from public.scores s where s.run_id = p_run and s.player_id = p_player) then
    return public.get_ranking(p_difficulty, p_player, p_score);
  end if;
  if v_run.id is null or v_run.submitted_at is not null or v_run.difficulty is distinct from p_difficulty
     or v_run.started_at < now() - interval '1 day' then
    return json_build_object('error', 'run');
  end if;
  select l.base + l.per_second * least(extract(epoch from now() - v_run.started_at), 14400)::bigint
    into v_max from public.score_limits l where l.difficulty = p_difficulty;
  if p_score is null or p_score < 1 or p_score > v_max then
    return json_build_object('error', 'score');
  end if;
  if v_run.source is not null and (
    select count(*) from public.runs r
    where r.source = v_run.source and r.submitted_at > now() - interval '10 minutes') >= 30 then
    return json_build_object('error', 'rate');
  end if;
  insert into public.scores (run_id, player_id, difficulty, name, score)
  values (p_run, p_player, p_difficulty, v_name, p_score);
  update public.runs r set submitted_at = now() where r.id = p_run;
  return public.get_ranking(p_difficulty, p_player, p_score);
end;
$$;

revoke all on function public.request_source() from public, anon, authenticated;
revoke all on function public.start_run(text) from public, anon, authenticated;
grant execute on function public.start_run(text) to anon;
