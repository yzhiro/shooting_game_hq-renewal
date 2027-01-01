-- 大量送信の制限を、IPv6でも逃れられないようにする
-- IPv6では1つの回線が無数のアドレスを使えるため、回線の単位（先頭64ビット）でまとめて数える。IPv4はこれまでどおり
-- 表と登録済みの得点は変更しない。関数の権限もそのまま

create or replace function public.request_source()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_headers json := nullif(current_setting('request.headers', true), '')::json;
  v_ip text := coalesce(v_headers ->> 'cf-connecting-ip', btrim(split_part(v_headers ->> 'x-forwarded-for', ',', 1)));
  v_addr inet;
begin
  if coalesce(v_ip, '') = '' then return null; end if;
  begin
    v_addr := regexp_replace(v_ip, '^::ffff:(\d+\.\d+\.\d+\.\d+)$', '\1', 'i')::inet;
    v_ip := case when family(v_addr) = 6 then network(set_masklen(v_addr, 64))::text else host(v_addr) end;
  exception when others then null;            -- 読めない形のときは、届いた文字列のまま数える
  end;
  return encode(sha256(convert_to(v_ip || (select g.salt from public.guard_secret g), 'UTF8')), 'hex');
end;
$$;
