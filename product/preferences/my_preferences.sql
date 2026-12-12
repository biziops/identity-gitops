begin;
set local lock_timeout='4s';
grant create on schema api to biziops_preferences_owner;
set local role biziops_preferences_owner;
create or replace function api.my_preferences(
  action text, entry_id uuid default null, preference text default null, setting text default null
) returns jsonb language plpgsql security definer set search_path=pg_catalog,pg_temp as $$
declare
  item biziops_prefs.entries%rowtype;
  choices constant jsonb := '@CHOICES@';
begin
  if not biziops_prefs.active_subject() then
    raise sqlstate 'PT403' using message='inactive subject';
  end if;
  if action='capabilities' then return choices; end if;
  if action='list' then
    return (select coalesce(jsonb_agg(jsonb_build_object('id',id,'preference',kind,'setting',value)
             order by kind),'[]'::jsonb) from biziops_prefs.entries where choices ? kind);
  end if;
  if action='create' and entry_id is null then
    if (choices -> preference ? setting) is not true then
      raise sqlstate 'PT400' using message='unsupported preference';
    end if;
    insert into biziops_prefs.entries(subject,kind,value) values(api.current_user_id(),preference,setting)
      on conflict(subject,kind) do nothing returning * into item;
    if not found then raise sqlstate 'PT409' using message='preference exists'; end if;
  elsif action in ('read','update','delete') and entry_id is not null then
    select * into item from biziops_prefs.entries where id=entry_id and choices ? kind for update;
    if not found then raise sqlstate 'PT404' using message='preference not found'; end if;
    if action='update' then
      if (choices -> item.kind ? setting) is not true then
        raise sqlstate 'PT400' using message='unsupported setting';
      end if;
      update biziops_prefs.entries set value=setting where id=entry_id returning * into item;
    elsif action='delete' then
      delete from biziops_prefs.entries where id=entry_id;
    end if;
  else
    raise sqlstate 'PT400' using message='invalid request';
  end if;
  return jsonb_build_object('id',item.id,'preference',item.kind,'setting',item.value);
end $$;
revoke all on function api.my_preferences(text,uuid,text,text) from public,anon,service_role;
grant execute on function api.my_preferences(text,uuid,text,text) to authenticated;
reset role;
revoke create on schema api from biziops_preferences_owner;
notify pgrst,'reload schema';
commit;
