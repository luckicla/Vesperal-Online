-- 0008: permisos de service_role (la clave secreta sb_secret_... de las Edge Functions).
-- En un proyecto nuevo de Supabase las tablas y funciones creadas por una migracion no se conceden solas a service_role
-- (ni a anon ni a authenticated). 0001 ya quita lo de anon y authenticated; aqui se concede lo que necesita el servidor:
-- las Edge Functions `match` y `tournament` leen y escriben matches, match_events, room_members, tournaments...
-- anon y authenticated siguen exactamente como estaban (solo lo que concede 0001 y cada RPC).
grant usage on schema public to service_role;
grant select, insert, update, delete on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;

alter default privileges in schema public grant select, insert, update, delete on tables to service_role;
alter default privileges in schema public grant usage, select on sequences to service_role;
alter default privileges in schema public grant execute on functions to service_role;
