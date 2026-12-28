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
    if v_prefix is null or v_prefix collate "C" !~ '^[a-z0-9][a-z0-9_]{1,23}$' then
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
