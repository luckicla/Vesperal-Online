// Redirige `npm:@supabase/supabase-js@...` al falso en memoria (fake_supabase.ts) para probar las Edge Functions con Node.
import { register } from "node:module";
register("./hooks.mjs", import.meta.url);
