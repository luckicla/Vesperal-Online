-- Vesperal Online · 0055 · La carta s4_jester se llama ahora «Milo» (el id no cambia). Idempotente.
update public.card_catalog set name = 'Milo' where id = 's4_jester' and name is distinct from 'Milo';
