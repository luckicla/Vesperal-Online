// Cabeceras CORS y respuestas JSON comunes de las Edge Functions.
export const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

// Error con código HTTP y código de máquina (el cliente lee `error`).
export class HttpError extends Error {
  status: number;
  code: string;
  extra: Record<string, unknown>;
  constructor(status: number, code: string, extra: Record<string, unknown> = {}) {
    super(code);
    this.status = status;
    this.code = code;
    this.extra = extra;
  }
}

// Envuelve un manejador: CORS, solo POST, JSON de entrada y errores a JSON.
export function serveJson(handler: (req: Request, body: Record<string, unknown>) => Promise<unknown>) {
  return async (req: Request): Promise<Response> => {
    if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
    try {
      if (req.method !== "POST") throw new HttpError(405, "method_not_allowed");
      let body: Record<string, unknown>;
      try {
        const parsed = await req.json();
        if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("no object");
        body = parsed as Record<string, unknown>;
      } catch (_e) {
        throw new HttpError(400, "invalid_json");
      }
      const out = await handler(req, body);
      return json(out);
    } catch (e) {
      if (e instanceof HttpError) return json({ ok: false, error: e.code, ...e.extra }, e.status);
      console.error("error interno", e);
      // mensaje corto para diagnosticar desde el cliente o el smoke (nunca lleva claves: son errores del motor o de la base)
      const msg = String((e as Error)?.message ?? e).replace(/sb_(secret|publishable)_[A-Za-z0-9_-]+/g, "<clave>").slice(0, 200);
      return json({ ok: false, error: "internal", message: msg }, 500);
    }
  };
}
