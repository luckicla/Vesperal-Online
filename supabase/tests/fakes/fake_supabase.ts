// Base de datos en memoria con la parte de la API de supabase-js que usan las Edge Functions de torneos (solo pruebas).
// deno-lint-ignore-file no-explicit-any
export type Row = Record<string, any>;

export interface FakeDb {
  tables: Record<string, Row[]>;
  rpcs: Record<string, (args: Record<string, any>) => any>;
  rpcLog: { fn: string; args: Record<string, any> }[];
  failRpc: ((fn: string, args: Record<string, any>) => string | null) | null;
}

export const DB: FakeDb = { tables: {}, rpcs: {}, rpcLog: [], failRpc: null };

export function resetDb(): void {
  DB.tables = {};
  DB.rpcs = {};
  DB.rpcLog = [];
  DB.failRpc = null;
}

// evalúa `col`, `col->k` o `col->>k` (y encadenados) sobre una fila
function path(row: Row, expr: string): any {
  const parts = expr.split(/(->>|->)/);
  let cur: any = row[parts[0]];
  for (let i = 1; i < parts.length; i += 2) {
    const op = parts[i], key = parts[i + 1];
    cur = cur === null || cur === undefined ? null : cur[key];
    if (op === "->>" && cur !== null && cur !== undefined) cur = typeof cur === "object" ? JSON.stringify(cur) : String(cur);
  }
  return cur === undefined ? null : cur;
}

function project(row: Row, cols: string | undefined): Row {
  if (!cols || cols === "*") return structuredClone(row);
  const out: Row = {};
  for (const c of cols.split(",").map((x) => x.trim()).filter(Boolean)) {
    const m = c.match(/^([a-z_0-9]+):(.+)$/i);
    if (m) out[m[1]] = structuredClone(path(row, m[2]));
    else out[c.split(/->/)[0]] = structuredClone(path(row, c));
  }
  return out;
}

class Query {
  private mode: "select" | "update" | "insert" = "select";
  private cols: string | undefined;
  private patch: Row = {};
  private filters: ((r: Row) => boolean)[] = [];
  private single = false;
  private table: string;
  constructor(table: string) { this.table = table; }
  select(cols?: string) { this.cols = cols; return this; }
  update(patch: Row) { this.mode = "update"; this.patch = patch; return this; }
  insert(rows: Row | Row[]) { this.mode = "insert"; this.patch = rows as any; return this; }
  eq(col: string, val: unknown) { this.filters.push((r) => String(path(r, col)) === String(val)); return this; }
  in(col: string, vals: unknown[]) { const s = new Set(vals.map(String)); this.filters.push((r) => s.has(String(path(r, col)))); return this; }
  maybeSingle() { this.single = true; return this; }
  limit() { return this; }
  order() { return this; }
  private run(): { data: any; error: { message: string } | null } {
    const rows = (DB.tables[this.table] ??= []);
    if (this.mode === "insert") {
      const list = Array.isArray(this.patch) ? this.patch : [this.patch];
      for (const r of list) rows.push(structuredClone(r));
      return { data: null, error: null };
    }
    const hit = rows.filter((r) => this.filters.every((f) => f(r)));
    if (this.mode === "update") {
      for (const r of hit) Object.assign(r, structuredClone(this.patch));
    }
    const data = hit.map((r) => project(r, this.cols));
    return { data: this.single ? (data[0] ?? null) : data, error: null };
  }
  then(resolve: (v: any) => unknown, reject?: (e: unknown) => unknown) {
    try { return Promise.resolve(this.run()).then(resolve, reject); } catch (e) { return Promise.reject(e).then(resolve, reject); }
  }
}

export function createClient(_url: string, _key: string, _opts?: unknown) {
  return {
    from: (t: string) => new Query(t),
    rpc: async (fn: string, args: Record<string, any> = {}) => {
      DB.rpcLog.push({ fn, args: structuredClone(args) });
      const fail = DB.failRpc?.(fn, args);
      if (fail) return { data: null, error: { message: fail } };
      const h = DB.rpcs[fn];
      if (!h) return { data: null, error: { message: `rpc ${fn} no existe en el falso` } };
      try { return { data: h(args), error: null }; } catch (e) { return { data: null, error: { message: String((e as Error).message) } }; }
    },
    auth: {
      // en las pruebas el «token» es directamente el id del usuario
      getUser: async (token: string) => ({ data: { user: token ? { id: token } : null }, error: null }),
    },
  };
}
