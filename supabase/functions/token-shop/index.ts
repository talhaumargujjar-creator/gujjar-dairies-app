// Token App: the owner sets the one shared shop login (phone number or a name, and a password).
// Checks the caller itself: only a signed-in owner gets past the first lines. Replacing the login
// removes the old account, so every device signed in with it has to sign in again.
import { createClient } from 'npm:@supabase/supabase-js@2';
const H = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, apikey, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const out = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { ...H, 'Content-Type': 'application/json' } });
Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: H });
  if (req.method !== 'POST') return out(405, { error: 'method' });
  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false, autoRefreshToken: false } });
  const jwt = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const { data: who } = jwt ? await db.auth.getUser(jwt) : { data: { user: null } };
  if (!who?.user) return out(401, { error: 'login' });
  const { data: m } = await db.from('members').select('role').eq('user_id', who.user.id).maybeSingle();
  if (m?.role !== 'owner') return out(403, { error: 'owner' });
  const b = await req.json().catch(() => ({}));
  const login = typeof b.login === 'string' ? b.login : '', password = typeof b.password === 'string' ? b.password : '';
  if (!/^[a-z0-9][a-z0-9._-]{2,29}$/.test(login)) return out(400, { error: 'name' });
  if (password.length < 6 || password.length > 72) return out(400, { error: 'password' });
  const { data: old, error: e1 } = await db.from('token_shop').select('user_id');
  if (e1) return out(500, { error: 'server' });
  for (const o of old) { const { error } = await db.auth.admin.deleteUser(o.user_id); if (error) return out(500, { error: 'server' }); }
  const { data: n, error: e2 } = await db.auth.admin.createUser({ email: login + '@shop.gujjar-dairies-token.vercel.app', password, email_confirm: true });
  if (e2 || !n.user) return out(e2?.status === 422 ? 409 : 500, { error: e2?.status === 422 ? 'taken' : 'server' });
  // Not a Hisaab App account: drop the 'pending' row the sign-up trigger made.
  const { error: e3 } = await db.from('members').delete().eq('user_id', n.user.id).eq('role', 'pending');
  const { error: e4 } = await db.from('token_shop').insert({ user_id: n.user.id, login });
  if (e3 || e4) { await db.auth.admin.deleteUser(n.user.id); return out(500, { error: 'server' }); }
  return out(200, { login });
});
