-- Durable, revocable, opaque identifiers for screenshot- and print-friendly
-- iWatch Cards. They are not one-use links and never grant friendship or history.
create table iwatch_friends.cards (
    person_id uuid primary key references iwatch_friends.handles(person_id) on delete cascade,
    token text collate "C" not null unique check (token ~ '^[a-f0-9]{32}$')
);

alter table iwatch_friends.cards enable row level security;
revoke all on iwatch_friends.cards from public, anon, authenticated;

create function iwatch_friends.card(p_rotate boolean) returns table(token text)
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    perform iwatch_friends.require_handle(v_actor);
    perform iwatch_friends.lock_accounts(v_actor, v_actor);
    if not p_rotate then
        return query select c.token from iwatch_friends.cards c where c.person_id = v_actor;
        if found then return; end if;
    end if;
    return query insert into iwatch_friends.cards as c (person_id, token)
        values (v_actor, replace(gen_random_uuid()::text, '-', ''))
        on conflict (person_id) do update set token = excluded.token
        returning c.token;
end;
$$;

create function iwatch_friends.preview_card(p_token text)
returns table(id uuid, handle text, display_name text)
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    perform iwatch_friends.consume_lookup(v_actor);
    return query select p.id, h.handle, p.display_name
        from iwatch_friends.cards c
        join iwatch_friends.handles h on h.person_id = c.person_id
        join public.account_profiles p on p.id = c.person_id
        where c.token = lower(p_token collate "C") and c.person_id <> v_actor;
end;
$$;

create function iwatch_friends.request_card(p_token text, p_expected_person uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_target uuid;
    v_token text := lower(p_token collate "C");
begin
    perform iwatch_friends.consume_lookup(v_actor);
    select c.person_id into v_target from iwatch_friends.cards c where c.token = v_token;
    if v_target is null or v_target = v_actor or v_target is distinct from p_expected_person then
        return null;
    end if;
    -- Rotation and redemption lock the same account row, so even a scan
    -- already in progress cannot create a request with a superseded code.
    perform iwatch_friends.lock_accounts(v_actor, v_target);
    if not exists (select 1 from iwatch_friends.cards c where c.person_id = v_target and c.token = v_token) then
        return null;
    end if;
    return iwatch_friends.add_request(v_actor, v_target, null);
end;
$$;

create function public.friends_card() returns table(token text)
language sql volatile security invoker set search_path = '' as $$ select * from iwatch_friends.card(false); $$;
create function public.friends_regenerate_card() returns table(token text)
language sql volatile security invoker set search_path = '' as $$ select * from iwatch_friends.card(true); $$;
create function public.friends_preview_card(p_token text) returns table(id uuid, handle text, display_name text)
language sql volatile security invoker set search_path = '' as $$ select * from iwatch_friends.preview_card(p_token); $$;
create function public.friends_request_card(p_token text, p_expected_person uuid) returns uuid
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.request_card(p_token, p_expected_person); $$;

revoke execute on function iwatch_friends.card(boolean), iwatch_friends.preview_card(text),
    iwatch_friends.request_card(text, uuid) from public, anon, authenticated;
grant execute on function iwatch_friends.card(boolean), iwatch_friends.preview_card(text),
    iwatch_friends.request_card(text, uuid) to authenticated;
revoke execute on function public.friends_card(), public.friends_regenerate_card(),
    public.friends_preview_card(text), public.friends_request_card(text, uuid) from public, anon, authenticated;
grant execute on function public.friends_card(), public.friends_regenerate_card(),
    public.friends_preview_card(text), public.friends_request_card(text, uuid) to authenticated;
