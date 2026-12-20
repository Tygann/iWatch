-- Apply to a disposable local database after migrations; fixtures roll back.
begin;
insert into auth.users (id, email, aud, role) values
    ('00000000-0000-4000-8000-000000000a01', 'card-owner@example.invalid', 'authenticated', 'authenticated'),
    ('00000000-0000-4000-8000-000000000b02', 'card-scanner-b@example.invalid', 'authenticated', 'authenticated'),
    ('00000000-0000-4000-8000-000000000c03', 'card-scanner-c@example.invalid', 'authenticated', 'authenticated');
insert into public.account_profiles (id, display_name) values
    ('00000000-0000-4000-8000-000000000a01', 'Card Owner'),
    ('00000000-0000-4000-8000-000000000b02', 'First Scanner'),
    ('00000000-0000-4000-8000-000000000c03', 'Second Scanner');

do $test$
declare
    a constant uuid := '00000000-0000-4000-8000-000000000a01';
    b constant uuid := '00000000-0000-4000-8000-000000000b02';
    c constant uuid := '00000000-0000-4000-8000-000000000c03';
    old_code text;
    new_code text;
    expiring_invite text;
    request_b uuid;
    request_c uuid;
begin
    if has_function_privilege('anon', 'public.friends_card()', 'EXECUTE')
       or has_function_privilege('anon', 'public.friends_regenerate_card()', 'EXECUTE')
       or has_function_privilege('anon', 'public.friends_preview_card(text)', 'EXECUTE')
       or has_function_privilege('anon', 'public.friends_request_card(text,uuid)', 'EXECUTE')
       or has_table_privilege('authenticated', 'iwatch_friends.cards', 'SELECT')
       or has_table_privilege('authenticated', 'iwatch_friends.cards', 'UPDATE') then
        raise exception 'Unexpected raw or anonymous card access';
    end if;

    set local role authenticated;
    perform set_config('request.jwt.claim.sub', a::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', a)::text, true);
    perform public.friends_set_handle('old_owner_handle');
    select token into old_code from public.friends_card();
    select token into expiring_invite from public.friends_create_invite();
    if old_code is null or old_code !~ '^[a-f0-9]{32}$' or old_code = replace(a::text, '-', '')
       or old_code = expiring_invite or (select token from public.friends_card()) is distinct from old_code
       or exists (select from public.friends_preview_card(old_code)) then
        raise exception 'Card is not properly opaque, stable, distinct, or self-filtered';
    end if;

    perform set_config('request.jwt.claim.sub', b::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', b)::text, true);
    perform public.friends_set_handle('first_scanner');
    if (select id from public.friends_preview_card(upper(old_code))) is distinct from a or
       exists (select from public.friends_preview_invite(old_code)) or
       exists (select from public.friends_preview_card(expiring_invite)) then
        raise exception 'Case-insensitive resolution or token-purpose separation failed';
    end if;
    if public.friends_request_card(old_code, c) is not null then
        raise exception 'Card request trusted the wrong matched account';
    end if;
    request_b := public.friends_request_card(old_code, a);
    if request_b is null or (select direction from public.friends_list() where id = request_b) is distinct from 'outgoing'
       or public.friends_request_card(old_code, a) is distinct from request_b then
        raise exception 'Card request was not pending/idempotent';
    end if;
    begin
        perform public.friends_history(a);
        raise exception 'A scanner read watch history before acceptance';
    exception when insufficient_privilege then null;
    end;

    perform set_config('request.jwt.claim.sub', a::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', a)::text, true);
    perform public.friends_set_handle('new_owner_handle');
    if (select token from public.friends_card()) is distinct from old_code then
        raise exception 'Changing the handle changed the card';
    end if;
    -- The first QR request still requires an explicit acceptance from the owner.
    if (select direction from public.friends_list() where id = request_b) is distinct from 'incoming' then
        raise exception 'QR request was auto-accepted';
    end if;
    perform public.friends_respond(request_b, true);

    perform set_config('request.jwt.claim.sub', c::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', c)::text, true);
    perform public.friends_set_handle('OLD_OWNER_HANDLE');
    if (select id from public.friends_preview_card(old_code)) is distinct from a
       or (select handle from public.friends_preview_card(old_code)) is distinct from 'new_owner_handle' then
        raise exception 'A transferred old username retargeted the exported card';
    end if;
    request_c := public.friends_request_card(old_code, a);
    if request_c is null or request_c = request_b or
       (select direction from public.friends_list() where id = request_c) is distinct from 'outgoing' then
        raise exception 'A QR already used by someone else did not remain reusable';
    end if;

    perform set_config('request.jwt.claim.sub', a::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', a)::text, true);
    select token into new_code from public.friends_regenerate_card();
    if new_code is null or new_code = old_code or
       (select direction from public.friends_list() where id = request_b) is distinct from 'friend' or
       (select direction from public.friends_list() where id = request_c) is distinct from 'incoming' then
        raise exception 'Reset did not retire only the old code';
    end if;

    perform set_config('request.jwt.claim.sub', c::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', c)::text, true);
    if exists (select from public.friends_preview_card(old_code)) or
       public.friends_request_card(old_code, a) is not null or
       (select id from public.friends_preview_card(new_code)) is distinct from a or
       (select id from public.friends_preview_invite(expiring_invite)) is distinct from a then
        raise exception 'Rotation failed to isolate old card/new card/one-use invite';
    end if;

    reset role;
    delete from auth.users where id = a;
    set local role authenticated;
    if exists (select from public.friends_preview_card(new_code)) or
       public.friends_request_card(new_code, a) is not null then
        raise exception 'Deleting the owning account did not revoke its card';
    end if;
end;
$test$;
rollback;
