-- 0046: menos peticiones al servidor.
--
-- * `pulse(where, detail, room_id, friends_sig, invites_sig, trades_sig)`: UNA llamada que hace lo que antes eran cuatro
--   sondeos sueltos del menú (heartbeat cada 15 s, friends_list cada 8-45 s, my_invites cada 30 s y my_trades cada 60 s).
--   Hace el latido (como heartbeat: presencia, número de invitaciones y de trueques que te han propuesto) y, para cada lista
--   cuya firma pidas (`*_sig` no nulo; "" la primera vez), devuelve su firma nueva y la lista entera SOLO si cambió:
--     {server_time, invites, trades, interval,
--      friends_sig, friends?,        (friends_list(), sin `presence.updated_at` en la firma)
--      invites_sig, invite_list?,    (my_invites())
--      trades_sig,  trade_list?}     (my_trades('open', 60), sin `server_time` en la firma)
--   `interval`: segundos entre pulsos que propone el servidor (server_config.pulse_s, 30 por defecto).
--   El cliente viejo sigue usando heartbeat, friends_list, my_invites y my_trades, que no cambian.
-- * presence_ttl_s pasa de 45 a 75 s (si nadie lo había cambiado): con un pulso cada 30 s se puede perder uno sin salir
--   como desconectado. Durante una partida la Edge Function `match` renueva la presencia en cada consulta (long-polling).

create or replace function public._pulse_sig(p_list jsonb, p_drop text) returns text
language sql immutable set search_path = public, extensions as $$
  select md5(coalesce((
    select jsonb_agg(
             case
               when jsonb_typeof(e) <> 'object' then e
               when p_drop = 'presence.updated_at' and jsonb_typeof(e->'presence') = 'object'
                 then jsonb_set(e, '{presence}', (e->'presence') - 'updated_at')
               when p_drop is not null and p_drop not like '%.%' then e - p_drop
               else e
             end order by o)
      from jsonb_array_elements(case when jsonb_typeof(p_list) = 'array' then p_list else '[]'::jsonb end) with ordinality as x(e, o)
  ), '[]'::jsonb)::text)
$$;

create or replace function public.pulse("where" text, detail text default null, room_id uuid default null,
                                        friends_sig text default null, invites_sig text default null,
                                        trades_sig text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_out  jsonb;
  v_list jsonb;
  v_sig  text;
begin
  if v_me is null then raise exception 'not_authenticated'; end if;
  v_out := public.heartbeat(pulse."where", pulse.detail, pulse.room_id)
           || jsonb_build_object('interval', coalesce((public._cfg('pulse_s'))::text::int, 30));
  if pulse.friends_sig is not null then
    v_list := public.friends_list();
    v_sig := public._pulse_sig(v_list, 'presence.updated_at');
    v_out := v_out || jsonb_build_object('friends_sig', v_sig);
    if v_sig is distinct from pulse.friends_sig then v_out := v_out || jsonb_build_object('friends', v_list); end if;
  end if;
  if pulse.invites_sig is not null then
    v_list := public.my_invites();
    v_sig := public._pulse_sig(v_list, null);
    v_out := v_out || jsonb_build_object('invites_sig', v_sig);
    if v_sig is distinct from pulse.invites_sig then v_out := v_out || jsonb_build_object('invite_list', v_list); end if;
  end if;
  if pulse.trades_sig is not null then
    begin
      v_list := public.my_trades('open', 60);
    exception when undefined_function then v_list := '[]'::jsonb;
    end;
    v_sig := public._pulse_sig(v_list, 'server_time');
    v_out := v_out || jsonb_build_object('trades_sig', v_sig);
    if v_sig is distinct from pulse.trades_sig then v_out := v_out || jsonb_build_object('trade_list', v_list); end if;
  end if;
  return v_out;
end $$;

revoke all on function public._pulse_sig(jsonb, text) from public, anon, authenticated;
revoke all on function public.pulse(text, text, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.pulse(text, text, uuid, text, text, text) to authenticated;

-- presencia: 45 -> 75 s solo si seguía el valor de serie (un ajuste propio se respeta)
update public.server_config set value = '75'::jsonb where key = 'presence_ttl_s' and value::text = '45';
insert into public.server_config(key, value) values ('pulse_s', '30') on conflict (key) do nothing;
