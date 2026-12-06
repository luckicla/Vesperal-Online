const FAKE = new URL("./fake_supabase.ts", import.meta.url).href;
export async function resolve(specifier, context, next) {
  if (specifier.startsWith("npm:@supabase/supabase-js")) return { url: FAKE, shortCircuit: true };
  return next(specifier, context);
}
