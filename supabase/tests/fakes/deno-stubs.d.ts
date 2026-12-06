// Declaraciones mínimas para comprobar los tipos de las Edge Functions con tsc (sin Deno ni red).
declare const Deno: { env: { get(k: string): string | undefined }; serve(h: (r: Request) => Promise<Response>): void };
declare module "npm:@supabase/supabase-js@2.45.4" {
  export interface SupabaseClient {
    from(t: string): any;
    rpc(fn: string, args?: Record<string, unknown>): Promise<{ data: any; error: { message: string } | null }>;
    auth: { getUser(token: string): Promise<{ data: { user: { id: string } | null }; error: unknown }> };
  }
  export function createClient(url: string, key: string, opts?: unknown): SupabaseClient;
}
declare module "npm:wasmoon@1.16.0" {
  export class LuaFactory { constructor(); createEngine(): Promise<any>; }
}
