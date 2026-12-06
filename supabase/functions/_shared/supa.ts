// Clientes de Supabase y autenticación de la persona que llama.
import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2.45.4";
import { HttpError } from "./cors.ts";

let admin: SupabaseClient | null = null;

// Clave secreta (sb_secret_...) de las funciones. Los secretos propios no pueden empezar por SUPABASE_,
// así que el despliegue la guarda como SB_SECRET_KEY. Si no está, se usan las que inyecta Supabase.
function secretKey(): string | undefined {
  const own = Deno.env.get("SB_SECRET_KEY");
  if (own) return own;
  try {
    const dict = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    const first = dict.default ?? Object.values(dict)[0];
    if (typeof first === "string" && first) return first;
  } catch (_e) { /* sin diccionario de claves */ }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
}

// Cliente con la clave secreta (salta RLS): solo se usa tras comprobar quién es el usuario y a qué sala pertenece.
// Las claves nuevas (sb_...) no son JWT: van solo en la cabecera `apikey`. supabase-js también las pone en
// `Authorization: Bearer`, así que esa cabecera se quita cuando lleva la propia clave; las peticiones con el
// token de un usuario (auth.getUser(token)) no se tocan.
export function adminClient(): SupabaseClient {
  if (admin) return admin;
  const url = Deno.env.get("SUPABASE_URL");
  const key = secretKey();
  if (!url || !key) throw new Error("faltan SUPABASE_URL o la clave secreta (SB_SECRET_KEY)");
  const plainFetch: typeof fetch = (input, init) => {
    if (key.startsWith("sb_")) {
      const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
      if (headers.get("Authorization") === `Bearer ${key}`) headers.delete("Authorization");
      return fetch(input, { ...init, headers });
    }
    return fetch(input, init);
  };
  admin = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { fetch: plainFetch },
  });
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

// Devuelve el id del usuario del token «Authorization: Bearer <access_token>». La puerta de enlace no lo comprueba
// (verify_jwt = false, porque no admite las claves nuevas): se valida aquí contra Supabase Auth
// (y se recuerda 60 s para no consultar en cada sondeo de 1 s).
export async function authUser(req: Request): Promise<string> {
  const header = req.headers.get("Authorization") ?? "";
  const token = header.replace(/^Bearer\s+/i, "").trim();
  // Solo vale el access_token de un usuario (JWT); las claves sb_... no son sesiones.
  if (!token || token.startsWith("sb_")) throw new HttpError(401, "not_authenticated");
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
