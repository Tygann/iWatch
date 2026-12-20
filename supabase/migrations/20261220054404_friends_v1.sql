-- iWatch Friends v1. Keep the existing account profile and personal library private.
-- Only the explicit RPCs in public are a Data API surface; this schema is not exposed.
create schema iwatch_friends;
revoke all on schema iwatch_friends from public, anon, authenticated;
grant usage on schema iwatch_friends to authenticated;

create table iwatch_friends.handles (
    person_id uuid primary key references public.account_profiles(id) on delete cascade,
    handle text collate "C" not null unique
        check (handle ~ '^[a-z0-9][a-z0-9_]{2,23}$')
);
create table iwatch_friends.links (
    owner_id uuid primary key references iwatch_friends.handles(person_id) on delete cascade,
    token text collate "C" not null unique check (token ~ '^[a-f0-9]{32}$'),
    expires_at timestamptz not null
);
create table iwatch_friends.relationships (
    id uuid primary key default gen_random_uuid(),
    person_low uuid not null references iwatch_friends.handles(person_id) on delete cascade,
    person_high uuid not null references iwatch_friends.handles(person_id) on delete cascade,
    requester_id uuid not null,
    created_at timestamptz not null default now(),
    accepted_at timestamptz,
    unique (person_low, person_high),
    check (person_low < person_high),
    check (requester_id in (person_low, person_high))
);
create index relationships_person_high_idx on iwatch_friends.relationships(person_high);
create table iwatch_friends.request_budget (
    person_id uuid not null references iwatch_friends.handles(person_id) on delete cascade,
    day_utc date not null,
    attempts smallint not null check (attempts between 1 and 30),
    primary key (person_id, day_utc)
);
create table iwatch_friends.lookup_budget (
    person_id uuid primary key references public.account_profiles(id) on delete cascade,
    minute_utc timestamptz not null,
    attempts smallint not null check (attempts between 1 and 30)
);
create table iwatch_friends.watched (
    person_id uuid not null references iwatch_friends.handles(person_id) on delete cascade,
    media_kind text not null check (media_kind in ('movie', 'episode')),
    tmdb_id integer not null check (tmdb_id > 0),
    season integer not null,
    episode integer not null,
    watched_at timestamptz not null check (isfinite(watched_at)),
    primary key (person_id, media_kind, tmdb_id, season, episode, watched_at),
    check ((media_kind = 'movie' and season = 0 and episode = 0) or
           (media_kind = 'episode' and season >= 0 and episode > 0))
);
create index watched_person_recency_idx on iwatch_friends.watched(person_id, watched_at desc);

alter table iwatch_friends.handles enable row level security;
alter table iwatch_friends.links enable row level security;
alter table iwatch_friends.relationships enable row level security;
alter table iwatch_friends.request_budget enable row level security;
alter table iwatch_friends.lookup_budget enable row level security;
alter table iwatch_friends.watched enable row level security;
revoke all on all tables in schema iwatch_friends from public, anon, authenticated;

-- Deny all direct writes. These read policies are defense in depth; authenticated
-- users do not have table privileges. The RPCs also check the relationship themselves.
create policy relationship_participant on iwatch_friends.relationships for select to authenticated
    using ((select auth.uid()) in (person_low, person_high));
create policy watched_owner_or_friend on iwatch_friends.watched for select to authenticated
    using (person_id = (select auth.uid()) or exists (
        select 1 from iwatch_friends.relationships r
        where r.person_low = least(watched.person_id, (select auth.uid()))
          and r.person_high = greatest(watched.person_id, (select auth.uid()))
          and r.accepted_at is not null
    ));

create function iwatch_friends.actor() returns uuid
language plpgsql stable set search_path = '' as $$
declare
    v_actor uuid := auth.uid();
begin
    if v_actor is null or coalesce(auth.jwt() ->> 'is_anonymous', 'false') = 'true'
        or not exists (select 1 from public.account_profiles p where p.id = v_actor) then
        raise exception using errcode = '42501', message = 'An iWatch account profile is required.';
    end if;
    return v_actor;
end;
$$;

create function iwatch_friends.normalize_handle(p_handle text) returns text
language sql immutable strict set search_path = '' as $$
    select lower(regexp_replace(btrim(p_handle), '^@', '') collate "C");
$$;

create function iwatch_friends.require_handle(p_actor uuid) returns void
language plpgsql stable set search_path = '' as $$
begin
    if not exists (select 1 from iwatch_friends.handles h where h.person_id = p_actor) then
        raise exception using errcode = '42501', message = 'Choose a username before adding friends.';
    end if;
end;
$$;

-- Serialize consent, relationship deletion and snapshots against the relevant
-- account rows. Always acquire two account locks in the same UUID order.
create function iwatch_friends.lock_accounts(p_one uuid, p_two uuid) returns void
language plpgsql volatile set search_path = '' as $$
begin
    perform 1 from public.account_profiles p where p.id in (p_one, p_two)
    order by p.id for update;
end;
$$;

create function iwatch_friends.me() returns table(id uuid, handle text, display_name text)
language sql stable security definer set search_path = '' as $$
    select p.id, h.handle, p.display_name
    from public.account_profiles p join iwatch_friends.handles h on h.person_id = p.id
    where p.id = iwatch_friends.actor();
$$;

create function iwatch_friends.set_handle(p_handle text)
returns table(id uuid, handle text, display_name text)
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_handle text := iwatch_friends.normalize_handle(p_handle);
begin
    if v_handle is null or v_handle collate "C" !~ '^[a-z0-9][a-z0-9_]{2,23}$' then
        raise exception using errcode = '22023', message = 'Use 3–24 letters, numbers or underscores. Start with a letter or number.';
    end if;
    insert into iwatch_friends.handles (person_id, handle) values (v_actor, v_handle)
        on conflict (person_id) do update set handle = excluded.handle;
    return query select * from iwatch_friends.me();
end;
$$;

create function iwatch_friends.consume_lookup(p_actor uuid) returns void
language plpgsql volatile set search_path = '' as $$
declare
    v_minute timestamptz := date_trunc('minute', statement_timestamp());
begin
    insert into iwatch_friends.lookup_budget as budget (person_id, minute_utc, attempts)
    values (p_actor, v_minute, 1)
    on conflict (person_id) do update
        set attempts = case when budget.minute_utc = v_minute then budget.attempts + 1 else 1 end,
            minute_utc = v_minute
        where budget.minute_utc <> v_minute or budget.attempts < 30;
    if not found then
        raise exception using errcode = '54000', message = 'Too many friend lookups. Try again shortly.';
    end if;
end;
$$;

create function iwatch_friends.lookup(p_handle text)
returns table(id uuid, handle text, display_name text)
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_handle text := iwatch_friends.normalize_handle(p_handle);
begin
    perform iwatch_friends.consume_lookup(v_actor);
    return query select p.id, h.handle, p.display_name
        from iwatch_friends.handles h join public.account_profiles p on p.id = h.person_id
        where h.handle = v_handle and p.id <> v_actor;
end;
$$;

create function iwatch_friends.create_invite() returns table(token text, expires_at timestamptz)
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    perform iwatch_friends.require_handle(v_actor);
    perform iwatch_friends.lock_accounts(v_actor, v_actor);
    return query select l.token, l.expires_at from iwatch_friends.links l
        where l.owner_id = v_actor and l.expires_at > clock_timestamp();
    if found then return; end if;
    return query insert into iwatch_friends.links as l (owner_id, token, expires_at)
    values (v_actor, replace(gen_random_uuid()::text, '-', ''), clock_timestamp() + interval '48 hours')
    on conflict (owner_id) do update set token = excluded.token, expires_at = excluded.expires_at
    returning l.token, l.expires_at;
end;
$$;

create function iwatch_friends.preview_invite(p_token text)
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
          and l.owner_id <> v_actor;
end;
$$;

create function iwatch_friends.add_request(p_actor uuid, p_target uuid, p_token text)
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

create function iwatch_friends.request(p_handle text, p_expected_person uuid) returns uuid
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
    return iwatch_friends.add_request(v_actor, v_target, null);
end;
$$;

create function iwatch_friends.request_invite(p_token text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_target uuid;
    v_token text := lower(p_token collate "C");
begin
    select l.owner_id into v_target from iwatch_friends.links l
        where l.token = v_token and l.expires_at > clock_timestamp();
    return iwatch_friends.add_request(v_actor, v_target, v_token);
end;
$$;

create function iwatch_friends.list()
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
    order by (r.accepted_at is not null), r.created_at desc, r.id;
$$;

create function iwatch_friends.respond(p_id uuid, p_accept boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_low uuid;
    v_high uuid;
begin
    select r.person_low, r.person_high into v_low, v_high from iwatch_friends.relationships r
    where r.id = p_id and v_actor in (r.person_low, r.person_high) and r.requester_id <> v_actor;
    if not found or p_accept is null then
        raise exception using errcode = '42501', message = 'That incoming request is unavailable.';
    end if;
    perform iwatch_friends.lock_accounts(v_low, v_high);
    if p_accept then
        update iwatch_friends.relationships r set accepted_at = coalesce(r.accepted_at, now())
        where r.id = p_id;
    else
        delete from iwatch_friends.relationships r where r.id = p_id and r.accepted_at is null;
    end if;
    if not found then
        raise exception using errcode = '42501', message = 'That incoming request is unavailable.';
    end if;
end;
$$;

create function iwatch_friends.remove(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
    v_low uuid;
    v_high uuid;
begin
    select r.person_low, r.person_high into v_low, v_high from iwatch_friends.relationships r
    where r.id = p_id and v_actor in (r.person_low, r.person_high);
    if not found then
        raise exception using errcode = '42501', message = 'That relationship is unavailable.';
    end if;
    perform iwatch_friends.lock_accounts(v_low, v_high);
    delete from iwatch_friends.relationships r where r.id = p_id;
end;
$$;

create function iwatch_friends.has_friend(p_actor uuid) returns boolean
language sql stable set search_path = '' as $$
    select exists (select 1 from iwatch_friends.relationships r
        where r.accepted_at is not null and p_actor in (r.person_low, r.person_high));
$$;

create function iwatch_friends.clear_last_friend_history() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if old.accepted_at is not null then
        delete from iwatch_friends.watched h
        where h.person_id in (old.person_low, old.person_high)
          and not iwatch_friends.has_friend(h.person_id);
    end if;
    return null;
end;
$$;

create trigger clear_last_friend_history after delete on iwatch_friends.relationships
for each row execute function iwatch_friends.clear_last_friend_history();

create function iwatch_friends.history(p_friend uuid, p_limit integer default 100)
returns table(media_kind text, tmdb_id integer, season integer, episode integer, watched_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    if not exists (select 1 from iwatch_friends.relationships r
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

create function iwatch_friends.publish_history(p_items jsonb, p_expected_owner uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_actor uuid := iwatch_friends.actor();
begin
    if p_expected_owner is distinct from v_actor then
        raise exception using errcode = '42501', message = 'The signed-in account changed.';
    end if;
    if p_items is null or jsonb_typeof(p_items) <> 'array' then
        raise exception using errcode = '22023', message = 'Watch history must be an array.';
    end if;
    if jsonb_array_length(p_items) > 100 or pg_column_size(p_items) > 64000 then
        raise exception using errcode = '22023', message = 'Publish at most 100 watched items at a time.';
    end if;
    perform iwatch_friends.lock_accounts(v_actor, v_actor);
    if not iwatch_friends.has_friend(v_actor) then
        raise exception using errcode = '42501', message = 'An accepted friendship is required to publish watch history.';
    end if;
    delete from iwatch_friends.watched h where h.person_id = v_actor;
    insert into iwatch_friends.watched (person_id, media_kind, tmdb_id, season, episode, watched_at)
        select distinct v_actor, h.media_kind, h.tmdb_id, h.season, h.episode, h.watched_at
        from jsonb_to_recordset(p_items) as h(
            media_kind text, tmdb_id integer, season integer, episode integer, watched_at timestamptz
        );
end;
$$;

-- PostgREST uses the public, security-invoker facade. All intentional elevation
-- lives in this non-exposed schema and each public route validates auth.uid().
create function public.friends_me() returns table(id uuid, handle text, display_name text)
language sql stable security invoker set search_path = '' as $$ select * from iwatch_friends.me(); $$;
create function public.friends_set_handle(p_handle text) returns table(id uuid, handle text, display_name text)
language sql volatile security invoker set search_path = '' as $$ select * from iwatch_friends.set_handle(p_handle); $$;
create function public.friends_lookup(p_handle text) returns table(id uuid, handle text, display_name text)
language sql volatile security invoker set search_path = '' as $$ select * from iwatch_friends.lookup(p_handle); $$;
create function public.friends_create_invite() returns table(token text, expires_at timestamptz)
language sql volatile security invoker set search_path = '' as $$ select * from iwatch_friends.create_invite(); $$;
create function public.friends_preview_invite(p_token text) returns table(id uuid, handle text, display_name text)
language sql volatile security invoker set search_path = '' as $$ select * from iwatch_friends.preview_invite(p_token); $$;
create function public.friends_request(p_handle text, p_expected_person uuid) returns uuid
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.request(p_handle, p_expected_person); $$;
create function public.friends_request_invite(p_token text) returns uuid
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.request_invite(p_token); $$;
create function public.friends_list()
returns table(id uuid, person_id uuid, handle text, display_name text, direction text, created_at timestamptz)
language sql stable security invoker set search_path = '' as $$ select * from iwatch_friends.list(); $$;
create function public.friends_respond(p_id uuid, p_accept boolean) returns void
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.respond(p_id, p_accept); $$;
create function public.friends_remove(p_id uuid) returns void
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.remove(p_id); $$;
create function public.friends_history(p_friend uuid, p_limit integer default 100)
returns table(media_kind text, tmdb_id integer, season integer, episode integer, watched_at timestamptz)
language sql stable security invoker set search_path = '' as $$ select * from iwatch_friends.history(p_friend, p_limit); $$;
create function public.friends_publish_history(p_items jsonb, p_expected_owner uuid) returns void
language sql volatile security invoker set search_path = '' as $$ select iwatch_friends.publish_history(p_items, p_expected_owner); $$;

revoke execute on all functions in schema iwatch_friends from public, anon, authenticated;
grant execute on function
    iwatch_friends.me(), iwatch_friends.set_handle(text), iwatch_friends.lookup(text),
    iwatch_friends.create_invite(), iwatch_friends.preview_invite(text), iwatch_friends.request(text, uuid),
    iwatch_friends.request_invite(text), iwatch_friends.list(), iwatch_friends.respond(uuid, boolean),
    iwatch_friends.remove(uuid), iwatch_friends.history(uuid, integer), iwatch_friends.publish_history(jsonb, uuid)
to authenticated;

revoke execute on function
    public.friends_me(), public.friends_set_handle(text), public.friends_lookup(text),
    public.friends_create_invite(), public.friends_preview_invite(text), public.friends_request(text, uuid),
    public.friends_request_invite(text), public.friends_list(), public.friends_respond(uuid, boolean),
    public.friends_remove(uuid), public.friends_history(uuid, integer), public.friends_publish_history(jsonb, uuid)
from public, anon, authenticated;
grant execute on function
    public.friends_me(), public.friends_set_handle(text), public.friends_lookup(text),
    public.friends_create_invite(), public.friends_preview_invite(text), public.friends_request(text, uuid),
    public.friends_request_invite(text), public.friends_list(), public.friends_respond(uuid, boolean),
    public.friends_remove(uuid), public.friends_history(uuid, integer), public.friends_publish_history(jsonb, uuid)
to authenticated;
