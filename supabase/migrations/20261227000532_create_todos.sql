-- 接続確認用のテスト表。だれでも読めるが、公開キーでは書き込めない
create table public.todos (
  id bigint generated always as identity primary key,
  title text not null
);

alter table public.todos enable row level security;

create policy "Anyone can read todos"
  on public.todos for select
  to anon, authenticated
  using (true);

revoke all on public.todos from anon, authenticated;
grant select on public.todos to anon;

insert into public.todos (title) values ('烏賊戦線からの接続テスト');
