-- Run only against a disposable local database after applying project migrations.
-- All fixture accounts, mutations and privileges are scoped to this transaction.
begin;

insert into auth.users (id, email, aud, role) values
    ('00000000-0000-4000-8000-0000000000a1', 'friends-a@example.invalid', 'authenticated', 'authenticated'),
    ('00000000-0000-4000-8000-0000000000b2', 'friends-b@example.invalid', 'authenticated', 'authenticated'),
    ('00000000-0000-4000-8000-0000000000c3', 'friends-c@example.invalid', 'authenticated', 'authenticated'),
    ('00000000-0000-4000-8000-0000000000d4', 'friends-d@example.invalid', 'authenticated', 'authenticated');

insert into public.account_profiles (id, display_name) values
    ('00000000-0000-4000-8000-0000000000a1', 'Same Display Name'),
    ('00000000-0000-4000-8000-0000000000b2', 'Same Display Name'),
    ('00000000-0000-4000-8000-0000000000c3', 'Third Account'),
    ('00000000-0000-4000-8000-0000000000d4', 'Fourth Account');

do $test$
declare
    a constant uuid := '00000000-0000-4000-8000-0000000000a1';
    b constant uuid := '00000000-0000-4000-8000-0000000000b2';
    c constant uuid := '00000000-0000-4000-8000-0000000000c3';
    d constant uuid := '00000000-0000-4000-8000-0000000000d4';
    movie constant jsonb := '[{"media_kind":"movie","tmdb_id":1,"season":0,"episode":0,"watched_at":"2026-12-18T18:00:00Z"}]';
    episode constant jsonb := '[{"media_kind":"episode","tmdb_id":2,"season":1,"episode":2,"watched_at":"2026-12-19T18:00:00Z"}]';
    request_ab uuid;
    request_ac uuid;
    token_a text;
    token_expired text;
    card record;
begin
    if has_function_privilege('anon', 'public.friends_lookup(text)', 'EXECUTE')
       or has_function_privilege('anon', 'public.friends_history(uuid,integer)', 'EXECUTE')
       or has_function_privilege('authenticated', 'iwatch_friends.add_request(uuid,uuid,text)', 'EXECUTE')
       or has_table_privilege('authenticated', 'iwatch_friends.links', 'SELECT')
       or has_table_privilege('authenticated', 'iwatch_friends.watched', 'SELECT')
       or has_table_privilege('authenticated', 'iwatch_friends.relationships', 'UPDATE')
       or exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname like 'friends_%' and p.prosecdef) then
        raise exception 'Unexpected direct/anonymous/privileged API grant';
    end if;

    set local role anon;
    begin
        perform public.friends_lookup('alice_01');
        raise exception 'Anon invocation unexpectedly allowed';
    exception when insufficient_privilege then null;
    end;
    reset role;

    set local role authenticated;
    perform set_config('request.jwt.claim.sub', b::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', b, 'is_anonymous', true)::text, true);
    begin
        perform public.friends_set_handle('anon_handle');
        raise exception 'An anonymous auth account bypassed verification';
    exception when insufficient_privilege then null;
    end;
    perform set_config('request.jwt.claims', jsonb_build_object('sub', b)::text, true);
    if exists(select from public.friends_me()) then raise exception 'Unexpected initialized handle'; end if;
    select * into card from public.friends_set_handle('  @Bob_02  ');
    if card.id is distinct from b or card.handle is distinct from 'bob_02'
       or card.display_name is distinct from 'Same Display Name' then
        raise exception 'Handle creation returned the wrong public card';
    end if;

    perform set_config('request.jwt.claim.sub', a::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', a)::text, true);
    perform public.friends_set_handle('Alice_01');
    begin
        perform public.friends_set_handle('BOB_02');
        raise exception 'Canonical handle uniqueness failed';
    exception when unique_violation then null;
    end;
    begin
        perform public.friends_set_handle('not valid');
        raise exception 'Invalid handle unexpectedly allowed';
    exception when invalid_parameter_value then null;
    end;
    if exists (select from public.friends_lookup('bob')) then raise exception 'Prefix lookup exposed a person'; end if;
    if (select id from public.friends_lookup('@BoB_02')) is distinct from b then
        raise exception 'Exact case-insensitive lookup failed';
    end if;
    if exists (select from public.account_profiles p where p.id = b) then
        raise exception 'Legacy raw profile RLS changed';
    end if;
    begin
        perform public.friends_publish_history(movie, a);
        raise exception 'Publication granted without friends';
    exception when insufficient_privilege then null;
    end;

    if public.friends_request('bob_02', c) is not null or exists (select from public.friends_list()) then
        raise exception 'Stale handle match created a request for the wrong account';
    end if;
    request_ab := public.friends_request('@BoB_02', b);
    if request_ab is null or (select direction from public.friends_list() where id = request_ab) <> 'outgoing'
       or public.friends_request('bob_02', b) is distinct from request_ab then
        raise exception 'Request state, or idempotency, failed';
    end if;
    begin
        perform public.friends_respond(request_ab, true);
        raise exception 'Requester accepted own request';
    exception when insufficient_privilege then null;
    end;
    begin
        perform public.friends_history(b);
        raise exception 'Pending requester read history';
    exception when insufficient_privilege then null;
    end;

    perform set_config('request.jwt.claim.sub', b::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', b)::text, true);
    if (select direction from public.friends_list() where id = request_ab) <> 'incoming'
       or public.friends_request('alice_01', a) is distinct from request_ab then
        raise exception 'Reciprocal request did not converge onto incoming';
    end if;
    begin
        perform public.friends_history(a);
        raise exception 'Pending recipient read history';
    exception when insufficient_privilege then null;
    end;
    perform public.friends_respond(request_ab, true);
    perform public.friends_publish_history(episode || episode, b);
    begin
        perform public.friends_publish_history(movie, a);
        raise exception 'Stale-account publication unexpectedly accepted';
    exception when insufficient_privilege then null;
    end;

    perform set_config('request.jwt.claim.sub', a::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', a)::text, true);
    if (select direction from public.friends_list() where id = request_ab) <> 'friend' or
       (select count(*) from public.friends_history(b)) <> 1 or
       (select tmdb_id from public.friends_history(b)) <> 2 then
        raise exception 'Accepted history or exact deduplication failed';
    end if;
    perform public.friends_publish_history(movie, a);
    begin
        perform public.friends_publish_history('[{"media_kind":"movie","tmdb_id":-1}]', a);
        raise exception 'Malformed snapshot unexpectedly published';
    exception when check_violation or not_null_violation then null;
    end;

    select token into token_a from public.friends_create_invite();
    if token_a is null or token_a !~ '^[0-9a-f]{32}$' or
       (select token from public.friends_create_invite()) is distinct from token_a then
        raise exception 'Active invite was malformed or unstable';
    end if;
    if exists (select from public.friends_preview_invite(token_a)) then
        raise exception 'Owner can preview self via invite';
    end if;
    perform set_config('request.jwt.claim.sub', c::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', c)::text, true);
    perform public.friends_set_handle('charlie_03');
    if (select id from public.friends_preview_invite(upper(token_a))) is distinct from a then
        raise exception 'Invite did not show owner’s minimal public card';
    end if;
    begin
        perform public.friends_history(a);
        raise exception 'Unrelated signed-in viewer read history';
    exception when insufficient_privilege then null;
    end;
    request_ac := public.friends_request_invite(token_a);
    if request_ac is null or (select direction from public.friends_list() where id = request_ac) <> 'outgoing'
       or exists (select from public.friends_preview_invite(token_a)) then
        raise exception 'Invite did not create only a pending request or was reusable';
    end if;
    begin
        perform public.friends_history(a);
        raise exception 'Invite redemption granted history before acceptance';
    exception when insufficient_privilege then null;
    end;

    perform set_config('request.jwt.claim.sub', d::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', d)::text, true);
    perform public.friends_set_handle('delta_04');
    begin
        perform public.friends_request_invite(token_a);
        raise exception 'Forwarded already-used invite unexpectedly succeeded';
    exception when invalid_parameter_value then null;
    end;
    begin
        perform public.friends_respond(request_ac, true);
        raise exception 'Unrelated account accepted a request';
    exception when insufficient_privilege then null;
    end;
    begin
        perform public.friends_remove(request_ab);
        raise exception 'Unrelated account removed a friendship';
    exception when insufficient_privilege then null;
    end;

    perform set_config('request.jwt.claim.sub', a::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', a)::text, true);
    perform public.friends_respond(request_ac, true);
    select token into token_expired from public.friends_create_invite();
    reset role;
    update iwatch_friends.links set expires_at = statement_timestamp() - interval '1 day' where owner_id = a;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub', d::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', d)::text, true);
    if exists (select from public.friends_preview_invite(token_expired)) then
        raise exception 'Expired invite preview returned a person';
    end if;
    begin
        perform public.friends_request_invite(token_expired);
        raise exception 'Expired invite unexpectedly accepted';
    exception when invalid_parameter_value then null;
    end;

    perform set_config('request.jwt.claim.sub', b::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', b)::text, true);
    if (select tmdb_id from public.friends_history(a)) <> 1 then
        raise exception 'Invalid replacement damaged previously published history';
    end if;
    perform public.friends_remove(request_ab);
    begin
        perform public.friends_history(a);
        raise exception 'Former friend still read history after removal';
    exception when insufficient_privilege then null;
    end;

    perform set_config('request.jwt.claim.sub', a::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', a)::text, true);
    begin
        perform public.friends_history(b);
        raise exception 'History still visible to the other direction after removal';
    exception when insufficient_privilege then null;
    end;

    perform set_config('request.jwt.claim.sub', c::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', c)::text, true);
    if (select tmdb_id from public.friends_history(a)) <> 1 then
        raise exception 'Remaining friend lost history prematurely';
    end if;
    perform public.friends_remove(request_ac);

    reset role;
    delete from iwatch_friends.lookup_budget where person_id = d;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub', d::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', d)::text, true);
    for attempt in 1..30 loop
        if public.friends_request('missing_user', c) is not null then
            raise exception 'Unknown handle unexpectedly created a request';
        end if;
    end loop;
    begin
        perform public.friends_lookup('bob_02');
        raise exception 'Lookup quota was bypassed by misses';
    exception when program_limit_exceeded then null;
    end;
    reset role;
    if exists (select from iwatch_friends.watched where person_id in (a, b, c)) then
        raise exception 'Last friend removal did not clear snapshots';
    end if;

    set local role authenticated;
    perform set_config('request.jwt.claim.sub', a::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', a)::text, true);
    request_ab := public.friends_request('bob_02', b);
    perform set_config('request.jwt.claim.sub', b::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', b)::text, true);
    perform public.friends_respond(request_ab, true);
    perform public.friends_publish_history(episode, b);
    reset role;
    delete from auth.users where id = a;
    if exists (select from iwatch_friends.relationships where a in (person_low, person_high)) or
       exists (select from iwatch_friends.watched where person_id in (a, b)) or
       exists (select from iwatch_friends.links where owner_id = a) or
       exists (select from iwatch_friends.handles where person_id = a) then
        raise exception 'Account deletion left social data behind';
    end if;
end;
$test$;

rollback;
