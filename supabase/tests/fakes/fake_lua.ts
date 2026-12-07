// Motor Lua de pruebas: la misma API que _shared/lua.ts, pero con texlua (Lua 5.3) en un proceso aparte que carga
// headless.lua y las reglas del juego (supabase/tests/lua_server.lua). Variable GAME = carpeta game/ del juego.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import path from "node:path";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "..");
const GAME = process.env.GAME ?? "/home/claude/vesperal/game";
const proc = spawn("texlua", [path.join(ROOT, "supabase/tests/lua_server.lua"), GAME, ROOT], { stdio: ["pipe", "pipe", "inherit"] });
const waiting: ((line: string) => void)[] = [];
createInterface({ input: proc.stdout! }).on("line", (l) => waiting.shift()?.(l));
let chain: Promise<unknown> = Promise.resolve();

export const calls: string[] = [];

export function stopLua(): void {
  proc.stdin!.end();
  proc.kill();
}

export function callLua(fn: string, ...args: string[]): Promise<string> {
  calls.push(fn);
  const line = fn === "act" ? `act\t${args[0]}\t${args[1]}\x01${args[2]}` : `${fn}\t${args[0] ?? ""}\t${args[1] ?? ""}`;
  const next = chain.then(() => new Promise<string>((resolve) => {
    waiting.push(resolve);
    proc.stdin!.write(line + "\n");
  }));
  chain = next.catch(() => undefined);
  return next;
}

export function callLuaIn(): Promise<string> {
  throw new Error("callLuaIn no está en el motor de pruebas");
}

export function luaSourceCommit(): string {
  return "pruebas";
}

export function randomSeed(): number {
  return Math.floor(Math.random() * 2 ** 31);
}
