-- Disposable local only. Never run on production. All fixture changes rollback.
begin;
insert into auth.users(id,email,aud,role) values
 ('00000000-0000-4000-8000-000000000aa1','block-a@example.invalid','authenticated','authenticated'),
 ('00000000-0000-4000-8000-000000000bb2','block-b@example.invalid','authenticated','authenticated');
insert into public.account_profiles(id,display_name) values
 ('00000000-0000-4000-8000-000000000aa1','Fixture A'),
 ('00000000-0000-4000-8000-000000000bb2','Fixture B');
do $check$
declare a constant uuid := '00000000-0000-4000-8000-000000000aa1';
        b constant uuid := '00000000-0000-4000-8000-000000000bb2';
        rel uuid; code text; card text;
begin
 if has_table_privilege('authenticated','iwatch_friends.blocks','select') or
    has_function_privilege('anon','public.friends_block(text,uuid)','execute') then raise exception 'Public block internals'; end if;
 set local role authenticated;
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a)::text,true);
 perform public.friends_set_handle('ty_sender'); perform public.friends_set_discoverability(true);
 perform set_config('request.jwt.claim.sub',b::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',b)::text,true);
 perform public.friends_set_handle('ty_target'); perform public.friends_set_discoverability(true);
 select token into code from public.friends_create_invite();
 select token into card from public.friends_card();
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a)::text,true);
 rel:=public.friends_request('ty_target',b);
 perform set_config('request.jwt.claim.sub',b::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',b)::text,true);
 perform public.friends_respond(rel,true);
 perform public.friends_publish_history('[{"media_kind":"movie","tmdb_id":1,"season":0,"episode":0,"watched_at":"2026-12-18T18:00:00Z"}]'::jsonb,b);
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a)::text,true);
 if not exists(select from public.friends_history(b)) then raise exception 'Missing accepted history'; end if;
 perform public.friends_block('ty_target',b);
 if (select id from public.friends_blocked_people()) is distinct from b
     or exists(select from public.friends_search('ty'))
     or exists(select from public.friends_lookup('ty_target'))
     or exists(select from public.friends_preview_invite(code))
     or exists(select from public.friends_preview_card(card))
     or public.friends_request('ty_target',b) is not null
     or exists(select from public.friends_list()) then raise exception 'Block not enforced'; end if;
 begin perform public.friends_history(b); raise exception 'Blocked history visible'; exception when insufficient_privilege then null; end;
 begin perform public.friends_request_invite(code); raise exception 'Blocked invite redeemed'; exception when invalid_parameter_value then null; end;
 begin perform public.friends_request_card(card,b); raise exception 'Blocked card redeemed'; exception when invalid_parameter_value then null; end;
 perform set_config('request.jwt.claim.sub',b::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',b)::text,true);
 if exists(select from public.friends_blocked_people()) or exists(select from public.friends_search('ty'))
    or exists(select from public.friends_lookup('ty_sender'))
    or public.friends_request('ty_sender',a) is not null then raise exception 'Reverse block privacy bypass'; end if;
 perform public.friends_unblock(a);
 if exists(select from public.friends_lookup('ty_sender')) then raise exception 'Target removed owner block'; end if;
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a)::text,true);
 perform public.friends_unblock(b);
 if exists(select from public.friends_blocked_people()) or exists(select from public.friends_list())
     or (select id from public.friends_lookup('ty_target')) is distinct from b then raise exception 'Unblock restored relationship or failed'; end if;
 begin perform public.friends_history(b); raise exception 'Unblock restored history'; exception when insufficient_privilege then null; end;
 reset role;
 if exists(select from iwatch_friends.watched where person_id=b) then raise exception 'Last friend snapshot not cleared'; end if;
end
$check$;
rollback;
