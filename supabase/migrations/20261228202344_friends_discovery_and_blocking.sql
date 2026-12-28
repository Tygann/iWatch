-- Additive, opt-in username discovery; no existing accounts become partially enumerable.
alter table iwatch_friends.handles add column discoverable boolean not null default false;

create function iwatch_friends.search(p_prefix text)
returns table(id uuid, handle text, display_name text)
language plpgsql volatile security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_prefix text := iwatch_friends.normalize_handle(p_prefix);
begin
    perform iwatch_friends.require_handle(v_actor);
    if v_prefix is null or v_prefix collate "C" !~ '^[a-z0-9][a-z0-9_]{0,23}$' then
        return;
    end if;
    perform iwatch_friends.consume_lookup(v_actor);
    return query select p.id, h.handle, p.display_name
        from iwatch_friends.handles h join public.account_profiles p on p.id = h.person_id
        where h.person_id <> v_actor
          and (h.handle = v_prefix or (h.discoverable and starts_with(h.handle, v_prefix)))
        order by (h.handle = v_prefix) desc, h.handle
        limit 10;
end;
$$;

create function iwatch_friends.discoverability() returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    perform iwatch_friends.require_handle(v_actor);
    return (select h.discoverable from iwatch_friends.handles h where h.person_id = v_actor);
end;
$$;

create function iwatch_friends.set_discoverability(p_discoverable boolean) returns boolean
language plpgsql volatile security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    perform iwatch_friends.require_handle(v_actor);
    if p_discoverable is null then
        raise exception using errcode = '22023', message = 'Choose a discovery preference.';
    end if;
    update iwatch_friends.handles h set discoverable = p_discoverable where h.person_id = v_actor;
    return p_discoverable;
end;
$$;

create function public.friends_search(p_prefix text)
returns table(id uuid, handle text, display_name text)
language sql volatile security invoker set search_path = '' as $$ select * from iwatch_friends.search(p_prefix); $$;
create function public.friends_discoverability() returns boolean
language sql stable security invoker set search_path = '' as $$ select iwatch_friends.discoverability(); $$;
create function public.friends_set_discoverability(p_discoverable boolean) returns boolean
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.set_discoverability(p_discoverable); $$;
revoke execute on function iwatch_friends.search(text), iwatch_friends.discoverability(), iwatch_friends.set_discoverability(boolean),
    public.friends_search(text), public.friends_discoverability(), public.friends_set_discoverability(boolean)
from public, anon, authenticated;
grant execute on function iwatch_friends.search(text), iwatch_friends.discoverability(), iwatch_friends.set_discoverability(boolean),
    public.friends_search(text), public.friends_discoverability(), public.friends_set_discoverability(boolean)
to authenticated;
-- Stage after discoverability migration, before exposing prefix discovery in released clients.
create table iwatch_friends.blocks (
    owner_id uuid not null references iwatch_friends.handles(person_id) on delete cascade,
    target_id uuid not null references iwatch_friends.handles(person_id) on delete cascade,
    primary key (owner_id,target_id),
    check (owner_id <> target_id)
);
create index blocks_target_idx on iwatch_friends.blocks(target_id);
alter table iwatch_friends.blocks enable row level security;
revoke all on iwatch_friends.blocks from public, anon, authenticated;

create function iwatch_friends.is_blocked(p_one uuid,p_two uuid) returns boolean
language sql stable set search_path = '' as $$
    select exists (select 1 from iwatch_friends.blocks b
        where (b.owner_id=p_one and b.target_id=p_two) or (b.owner_id=p_two and b.target_id=p_one));
$$;
revoke execute on function iwatch_friends.is_blocked(uuid,uuid) from public, anon, authenticated;

create function iwatch_friends.block_person(p_handle text,p_expected_person uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare v_actor uuid := iwatch_friends.actor();
begin
    perform iwatch_friends.require_handle(v_actor);
    if p_expected_person is null or p_expected_person=v_actor then
        raise exception using errcode='22023', message='That account is unavailable.';
    end if;
    perform iwatch_friends.lock_accounts(v_actor,p_expected_person);
    if not exists(select 1 from iwatch_friends.handles h where h.person_id=p_expected_person
          and h.handle=iwatch_friends.normalize_handle(p_handle)) then
        raise exception using errcode='22023', message='That account is unavailable.';
    end if;
    insert into iwatch_friends.blocks(owner_id,target_id) values(v_actor,p_expected_person) on conflict do nothing;
    -- Same transaction and canonical account locks as add_request/respond.
    -- Existing deletion trigger clears last-friend shared snapshots when appropriate.
    delete from iwatch_friends.relationships r
    where r.person_low=least(v_actor,p_expected_person) and r.person_high=greatest(v_actor,p_expected_person);
end;
$$;
create function iwatch_friends.unblock_person(p_person uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare v_actor uuid := iwatch_friends.actor();
begin
    perform iwatch_friends.lock_accounts(v_actor,p_person);
    delete from iwatch_friends.blocks b where b.owner_id=v_actor and b.target_id=p_person;
end;
$$;
create function iwatch_friends.blocked_people() returns table(id uuid,handle text,display_name text)
language sql stable security definer set search_path = '' as $$
    select p.id,h.handle,p.display_name from iwatch_friends.blocks b
      join iwatch_friends.handles h on h.person_id=b.target_id
      join public.account_profiles p on p.id=h.person_id
      where b.owner_id=iwatch_friends.actor() order by h.handle;
$$;
create function public.friends_block(p_handle text,p_expected_person uuid) returns void
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.block_person(p_handle,p_expected_person); $$;
create function public.friends_unblock(p_person uuid) returns void
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.unblock_person(p_person); $$;
create function public.friends_blocked_people() returns table(id uuid,handle text,display_name text)
language sql stable security invoker set search_path = '' as $$ select * from iwatch_friends.blocked_people(); $$;
revoke execute on function iwatch_friends.block_person(text,uuid),iwatch_friends.unblock_person(uuid),iwatch_friends.blocked_people(),
public.friends_block(text,uuid),public.friends_unblock(uuid),public.friends_blocked_people() from public,anon,authenticated;
grant execute on function iwatch_friends.block_person(text,uuid),iwatch_friends.unblock_person(uuid),iwatch_friends.blocked_people(),
public.friends_block(text,uuid),public.friends_unblock(uuid),public.friends_blocked_people() to authenticated;

create or replace function iwatch_friends.lookup(p_handle text)
returns table(id uuid, handle text, display_name text)
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_handle text := iwatch_friends.normalize_handle(p_handle);
begin
    perform iwatch_friends.consume_lookup(v_actor);
    return query select p.id, h.handle, p.display_name
        from iwatch_friends.handles h join public.account_profiles p on p.id = h.person_id
        where h.handle = v_handle and p.id <> v_actor and not iwatch_friends.is_blocked(v_actor,p.id);
end;
$$;
create or replace function iwatch_friends.search(p_prefix text)
returns table(id uuid, handle text, display_name text)
language plpgsql volatile security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_prefix text := iwatch_friends.normalize_handle(p_prefix);
begin
    perform iwatch_friends.require_handle(v_actor);
    if v_prefix is null or v_prefix collate "C" !~ '^[a-z0-9][a-z0-9_]{0,23}$' then
        return;
    end if;
    perform iwatch_friends.consume_lookup(v_actor);
    return query select p.id, h.handle, p.display_name
        from iwatch_friends.handles h join public.account_profiles p on p.id = h.person_id
        where h.person_id <> v_actor and not iwatch_friends.is_blocked(v_actor,h.person_id)
          and (h.handle = v_prefix or (h.discoverable and starts_with(h.handle, v_prefix)))
        order by (h.handle = v_prefix) desc, h.handle
        limit 10;
end;
$$;
create or replace function iwatch_friends.preview_invite(p_token text)
returns table(id uuid, handle text, display_name text)
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    perform iwatch_friends.consume_lookup(v_actor);
    return query select p.id, h.handle, p.display_name
        from iwatch_friends.links l
        join iwatch_friends.handles h on h.person_id = l.owner_id
        join public.account_profiles p on p.id = l.owner_id
        where l.token = lower(p_token collate "C") and l.expires_at > clock_timestamp()
          and l.owner_id <> v_actor and not iwatch_friends.is_blocked(v_actor,l.owner_id);
end;
$$;
create or replace function iwatch_friends.preview_card(p_token text)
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
        where c.token = lower(p_token collate "C") and c.person_id <> v_actor and not iwatch_friends.is_blocked(v_actor,c.person_id);
end;
$$;
create or replace function iwatch_friends.add_request(p_actor uuid, p_target uuid, p_token text)
returns uuid language plpgsql volatile set search_path = '' as $$
declare
    v_request uuid;
    v_day date := (statement_timestamp() at time zone 'UTC')::date;
begin
    perform iwatch_friends.require_handle(p_actor);
    if p_target is null or p_target = p_actor then
        raise exception using errcode = '22023', message = 'That account or invite is unavailable.';
    end if;
    perform iwatch_friends.lock_accounts(p_actor, p_target);
    perform iwatch_friends.require_handle(p_target);
    if iwatch_friends.is_blocked(p_actor,p_target) then
        raise exception using errcode='22023', message='That account or invite is unavailable.';
    end if;

    -- Redemption authorizes only a pending request, never acceptance. Spend the
    -- token inside this transaction after taking the same locks as invite creation.
    if p_token is not null then
        delete from iwatch_friends.links l
        where l.owner_id = p_target and l.token = p_token and l.expires_at > clock_timestamp();
        if not found then
            raise exception using errcode = '22023', message = 'That invite is unavailable or has expired.';
        end if;
    end if;

    select r.id into v_request from iwatch_friends.relationships r
    where r.person_low = least(p_actor, p_target) and r.person_high = greatest(p_actor, p_target);
    if found then return v_request; end if;

    delete from iwatch_friends.request_budget b where b.person_id = p_actor and b.day_utc < v_day;
    insert into iwatch_friends.request_budget as b (person_id, day_utc, attempts)
    values (p_actor, v_day, 1)
    on conflict (person_id, day_utc) do update set attempts = b.attempts + 1 where b.attempts < 30;
    if not found then
        raise exception using errcode = '54000', message = 'You reached today’s friend request limit.';
    end if;
    insert into iwatch_friends.relationships (person_low, person_high, requester_id)
    values (least(p_actor, p_target), greatest(p_actor, p_target), p_actor)
    returning id into v_request;
    return v_request;
end;
$$;
create or replace function iwatch_friends.request(p_handle text, p_expected_person uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_target uuid;
begin
    perform iwatch_friends.consume_lookup(v_actor);
    select h.person_id into v_target from iwatch_friends.handles h
        where h.handle = iwatch_friends.normalize_handle(p_handle);
    -- A miss must commit the lookup budget instead of rolling it back on error.
    if v_target is null or v_target = v_actor or v_target is distinct from p_expected_person then
        return null;
    end if;
    perform iwatch_friends.lock_accounts(v_actor,v_target);
    if iwatch_friends.is_blocked(v_actor,v_target) then return null; end if;
    return iwatch_friends.add_request(v_actor, v_target, null);
end;
$$;
create or replace function iwatch_friends.list()
returns table(id uuid, person_id uuid, handle text, display_name text, direction text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
    with caller as materialized (select iwatch_friends.actor() as actor),
    memberships as (
        select r.*, r.person_high as peer, c.actor from iwatch_friends.relationships r
            join caller c on c.actor = r.person_low
        union all
        select r.*, r.person_low as peer, c.actor from iwatch_friends.relationships r
            join caller c on c.actor = r.person_high
    )
    select r.id, h.person_id, h.handle, p.display_name,
        case when r.accepted_at is not null then 'friend'
             when r.requester_id = r.actor then 'outgoing' else 'incoming' end,
        r.created_at
    from memberships r
    join iwatch_friends.handles h on h.person_id = r.peer
    join public.account_profiles p on p.id = h.person_id
    where not iwatch_friends.is_blocked(r.actor,r.peer)
    order by (r.accepted_at is not null), r.created_at desc, r.id;
$$;
create or replace function iwatch_friends.history(p_friend uuid, p_limit integer default 100)
returns table(media_kind text, tmdb_id integer, season integer, episode integer, watched_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    if iwatch_friends.is_blocked(v_actor,p_friend) or not exists (select 1 from iwatch_friends.relationships r
        where r.person_low = least(v_actor, p_friend) and r.person_high = greatest(v_actor, p_friend)
          and r.accepted_at is not null) then
        raise exception using errcode = '42501', message = 'This watch history is only available to accepted friends.';
    end if;
    return query select h.media_kind, h.tmdb_id, h.season, h.episode, h.watched_at
    from iwatch_friends.watched h where h.person_id = p_friend
    order by h.watched_at desc, h.media_kind, h.tmdb_id, h.season, h.episode
    limit least(100, greatest(1, coalesce(p_limit, 100)));
end;
$$;
-- Account row locks serialize writers without conflicting with FK KEY SHARE locks.
create or replace function iwatch_friends.lock_accounts(p_one uuid, p_two uuid) returns void
language plpgsql volatile set search_path = '' as $$
begin
    perform 1 from public.account_profiles p where p.id in (p_one, p_two)
    order by p.id for no key update;
end;
$$;
