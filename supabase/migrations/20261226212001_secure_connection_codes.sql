-- Connection codes came from random(), which is predictable. gen_random_uuid() draws from the
-- server's cryptographic generator: take eight of its fully random bytes (bytes 6 and 8 carry the
-- version and variant). The alphabet has 32 letters, so a byte modulo 32 is unbiased.
create or replace function public.connection_code_value()
returns text language plpgsql volatile set search_path = '' as $$
declare alphabet constant text := '23456789ABCDEFGHJKLMNPQRSTUVWXYZ'; result text := '';
  v_bytes bytea := uuid_send(gen_random_uuid()); i integer;
begin
  foreach i in array array[0,1,2,3,4,5,10,11] loop
    result := result || substr(alphabet, 1 + get_byte(v_bytes, i) % length(alphabet), 1);
  end loop;
  return result;
end;
$$;
