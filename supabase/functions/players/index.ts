// Player management: list players, add one, or give one a new secret code.
// Parents manage everyone and choose the hosts. Hosts add friends, and manage only the friends they added.
import { createClient } from "npm:@supabase/supabase-js@2.120.0";

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const WORDS = ("jelly comet bubble puffin candy rocket biscuit panda muffin otter pickle dragon marble tiger waffle koala cosmic " +
  "banana ziggy pebble sunny turtle noodle star melon badger cherry robot sprout penguin toffee whale pancake fox cookie moon " +
  "parrot castle lemon hedgehog planet donut kitten river pumpkin gecko treasure cloud pirate mango wizard squid peach falcon " +
  "snowy hippo ginger lantern acorn puddle velvet").split(" ");
function pick(n: number) { // unbiased random whole number below n
  const max = Math.floor(2 ** 32 / n) * n, a = new Uint32Array(1);
  do crypto.getRandomValues(a); while (a[0] >= max);
  return a[0] % n;
}
const word = () => WORDS[pick(WORDS.length)];
const newCode = () => `${word()}-${word()}-${1000 + pick(9000)}`;
const emailFor = (username: string) => `${username}@players.kirboroni.example`;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "Not allowed" }, 405);
  try {
    const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer /, "");
    const { data: { user } } = await admin.auth.getUser(token);
    if (!user) return reply({ error: "Please sign in." }, 401);
    const { data: me } = await admin.from("players").select("is_parent, is_host").eq("id", user.id).maybeSingle();
    if (!me?.is_parent && !me?.is_host) return reply({ error: "This player can't add other players." }, 403);

    const body = await req.json();
    if (body.action === "list") {
      const all = admin.from("players").select("id, username, is_parent, is_host, added_by, created_at, solo_saves(updated_at)");
      const { data, error } = await (me.is_parent ? all : all.eq("added_by", user.id)).order("created_at");
      if (error) throw error;
      return reply({ parent: me.is_parent, players: data });
    }
    if (body.action === "add") {
      const username = String(body.username ?? "").trim().toLowerCase();
      if (!/^[a-z0-9_-]{3,16}$/.test(username)) return reply({ error: "Use 3 to 16 letters or numbers, with no spaces." }, 400);
      const { data: taken } = await admin.from("players").select("id").eq("username", username).maybeSingle();
      if (taken) return reply({ error: "That name is already taken." }, 409);
      const code = newCode();
      const { data, error } = await admin.auth.admin.createUser({ email: emailFor(username), password: code, email_confirm: true });
      if (error) throw error;
      const { error: e2 } = await admin.from("players").insert({ id: data.user.id, username, added_by: user.id });
      if (e2) { await admin.auth.admin.deleteUser(data.user.id); throw e2; }
      return reply({ username, code });
    }
    if (body.action === "newCode") {
      const { data: p } = await admin.from("players").select("id, username, is_parent, is_host, added_by").eq("id", String(body.id ?? "")).maybeSingle();
      if (!p || (!me.is_parent && (p.added_by !== user.id || p.is_parent || p.is_host))) return reply({ error: "Player not found." }, 404);
      const code = newCode();
      const { error } = await admin.auth.admin.updateUserById(p.id, { password: code });
      if (error) throw error;
      return reply({ username: p.username, code });
    }
    if (body.action === "setHost") {
      if (!me.is_parent) return reply({ error: "Only a parent can change this." }, 403);
      const { data: p, error } = await admin.from("players").update({ is_host: body.on === true })
        .eq("id", String(body.id ?? "")).eq("is_parent", false).select("id").maybeSingle();
      if (error) throw error;
      if (!p) return reply({ error: "Player not found." }, 404);
      return reply({ ok: true });
    }
    return reply({ error: "Unknown request" }, 400);
  } catch (e) {
    console.error(e);
    return reply({ error: "Something went wrong. Please try again." }, 500);
  }
});
