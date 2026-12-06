// Clientes de Supabase y autenticación de la persona que llama.
import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2.45.4";
import { HttpError } from "./cors.ts";

let admin: SupabaseClient | null = null;

// Cliente con la clave de servicio (salta RLS): solo se usa tras comprobar quién es el usuario y a qué sala pertenece.
export function adminClient(): SupabaseClient {
  if (admin) return admin;
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) throw new Error("faltan SUPABASE_URL o SUPABASE_SERVICE_ROLE_KEY");
  admin = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  return admin;
}

const cache = new Map<string, { id: string; until: number }>();

function jwtExp(token: string): number {
  try {
    const part = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const payload = JSON.parse(atob(part + "=".repeat((4 - (part.length % 4)) % 4)));
    return typeof payload.exp === "number" ? payload.exp * 1000 : 0;
  } catch (_e) {
    return 0;
  }
}

// Devuelve el id del usuario del token «Authorization: Bearer ...». Se valida contra Supabase Auth
// (y se recuerda 60 s para no consultar en cada sondeo de 1 s).
export async function authUser(req: Request): Promise<string> {
  const header = req.headers.get("Authorization") ?? "";
  const token = header.replace(/^Bearer\s+/i, "").trim();
  if (!token) throw new HttpError(401, "not_authenticated");
  const now = Date.now();
  const hit = cache.get(token);
  if (hit && hit.until > now) return hit.id;
  const { data, error } = await adminClient().auth.getUser(token);
  if (error || !data.user) throw new HttpError(401, "not_authenticated");
  const exp = jwtExp(token);
  cache.set(token, { id: data.user.id, until: Math.min(now + 60_000, exp > 0 ? exp : now + 60_000) });
  if (cache.size > 500) {
    for (const [k, v] of cache) if (v.until <= now) cache.delete(k);
  }
  return data.user.id;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function requireUuid(value: unknown, code = "invalid_id"): string {
  if (typeof value !== "string" || !UUID.test(value)) throw new HttpError(400, code);
  return value.toLowerCase();
}
