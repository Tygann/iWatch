-- Disposable local database only; no production/user data. Apply project migrations first.
begin;
insert into auth.users (id,email,aud,role)
select ('00000000-0000-4000-8000-' || lpad(i::text,12,'0'))::uuid,
       'friends-discovery-'||i||'@example.invalid','authenticated','authenticated'
from generate_series(1,15) i;
insert into public.account_profiles(id,display_name)
select ('00000000-0000-4000-8000-' || lpad(i::text,12,'0'))::uuid, 'Fixture '||i
from generate_series(1,15) i;
insert into iwatch_friends.handles(person_id,handle)
select ('00000000-0000-4000-8000-' || lpad(i::text,12,'0'))::uuid,
       case i when 1 then 'ty_self' when 2 then 'ty_abc' when 3 then 'tyxabc' else 'ty_fixture'||lpad(i::text,2,'0') end
from generate_series(1,15) i;
do $test$
declare a constant uuid := '00000000-0000-4000-8000-000000000001';
        b constant uuid := '00000000-0000-4000-8000-000000000002';
        row_json jsonb;
begin
    if has_function_privilege('anon','public.friends_search(text)','execute')
       or has_function_privilege('anon','public.friends_set_discoverability(boolean)','execute')
       or has_table_privilege('authenticated','iwatch_friends.handles','update') then
        raise exception 'Unexpected grants';
    end if;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub',a::text,true);
    perform set_config('request.jwt.claims',jsonb_build_object('sub',a)::text,true);
    if public.friends_discoverability() or exists(select from public.friends_search('Ty')) or exists(select from public.friends_search('T')) then
       raise exception 'Existing profile exposed by default';
    end if;
    if (select id from public.friends_search(' @Ty_AbC ')) is distinct from b then
        raise exception 'Exact fallback failed';
    end if;
    if exists(select from public.friends_search('')) or exists(select from public.friends_search('   '))
       or exists(select from public.friends_search('_')) or exists(select from public.friends_search('%'))
       or exists(select from public.friends_search('ty%'))
       or exists(select from public.friends_search('ty\\')) or exists(select from public.friends_search('ty_self')) then
        raise exception 'Invalid or self lookup';
    end if;
    perform set_config('request.jwt.claim.sub',b::text,true);
    perform set_config('request.jwt.claims',jsonb_build_object('sub',b)::text,true);
    if not public.friends_set_discoverability(true) then raise exception 'Opt-in mutation failed'; end if;
    if not public.friends_discoverability() then raise exception 'Opt-in readback failed'; end if;
    perform set_config('request.jwt.claim.sub',a::text,true);
    perform set_config('request.jwt.claims',jsonb_build_object('sub',a)::text,true);
    select to_jsonb(s) into row_json from public.friends_search('TY_') s;
    if row_json->>'id' is distinct from b::text or
       (select count(*) from jsonb_object_keys(row_json)) <> 3 then raise exception 'literal prefix or narrow projection failed'; end if;
    if (select id from public.friends_search('T')) is distinct from b then raise exception 'One-character search failed'; end if;
    reset role;
    update iwatch_friends.handles set discoverable=true where person_id<>b;
    set local role authenticated;
    if (select count(*) from public.friends_search('t')) <> 10 then raise exception 'Result cap failed'; end if;
    if exists(select from public.friends_search('ty_') where handle='tyxabc') then raise exception 'Underscore wildcard'; end if;
    if (select id from public.friends_search('ty_abc') limit 1) is distinct from b then raise exception 'Exact ranking failed'; end if;
    reset role;
    delete from iwatch_friends.lookup_budget where person_id=a;
    set local role authenticated;
    for i in 1..30 loop perform public.friends_search('z'); end loop;
    begin perform public.friends_search('t'); raise exception 'Lookup limit failed';
    exception when program_limit_exceeded then null; end;
    perform set_config('request.jwt.claim.sub',b::text,true);
    perform set_config('request.jwt.claims',jsonb_build_object('sub',b)::text,true);
    if public.friends_set_discoverability(false) then raise exception 'Opt-out failed'; end if;
    reset role;
    delete from iwatch_friends.lookup_budget where person_id=a;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub',a::text,true);
    perform set_config('request.jwt.claims',jsonb_build_object('sub',a)::text,true);
    if exists(select from public.friends_search('ty_a') where id=b) or exists(select from public.friends_search('t') where id=b) or
       (select id from public.friends_lookup('ty_abc')) is distinct from b or
       (select id from public.friends_search('ty_abc')) is distinct from b then raise exception 'Opt-out/exact fallback failed'; end if;
    if exists(select from public.friends_list()) then raise exception 'Search changed relationship'; end if;
    reset role;
end;
$test$;
rollback;
