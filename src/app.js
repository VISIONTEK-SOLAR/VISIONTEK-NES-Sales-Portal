import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { SUPABASE_URL, SUPABASE_ANON_KEY } from './config.js';

const $ = (id) => document.getElementById(id);
const validConfig = SUPABASE_URL.startsWith('https://') && !SUPABASE_URL.includes('YOUR_PROJECT_REF') && SUPABASE_ANON_KEY && !SUPABASE_ANON_KEY.includes('YOUR_SUPABASE');
let supabase;
let inventoryRows = [];

if (validConfig) {
  supabase = createClient(SUPABASE_URL, SUPABASE_ANON_KEY);
  supabase.auth.getSession().then(({ data: { session } }) => setSession(session));
  supabase.auth.onAuthStateChange((_event, session) => setSession(session));
} else {
  $('login-message').textContent = 'Setup required: copy config.example.js to config.js and enter your Supabase URL and anon/publishable key.';
  $('login-form').querySelector('button').disabled = true;
}

$('login-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  if (!supabase) return;
  $('login-message').textContent = 'Signing in…';
  const { error } = await supabase.auth.signInWithPassword({ email: $('email').value.trim(), password: $('password').value });
  $('login-message').textContent = error ? error.message : '';
});
$('signout-btn').addEventListener('click', async () => { if (supabase) await supabase.auth.signOut(); });
$('refresh-btn').addEventListener('click', loadInventory);
$('search-box').addEventListener('input', renderProductRows);

async function setSession(session) {
  const signedIn = Boolean(session);
  $('login-panel').hidden = signedIn;
  $('dashboard').hidden = !signedIn;
  $('signout-btn').hidden = !signedIn;
  $('session-label').textContent = signedIn ? (session.user.email || 'Signed in') : 'Not signed in';
  if (signedIn) await loadInventory();
}

async function loadInventory() {
  if (!supabase) return;
  $('error-message').textContent = '';
  $('warehouse-rows').innerHTML = '<tr><td colspan="4">Loading inventory…</td></tr>';
  $('product-rows').innerHTML = '<tr><td colspan="6">Loading inventory…</td></tr>';
  const { data, error } = await supabase.from('inventory_balances').select('location_name,product_variant_id,model_name,category,on_hand_qty,reserved_qty').order('location_name').order('model_name');
  if (error) {
    $('error-message').textContent = `Could not load inventory: ${error.message}. Check that authenticated users have SELECT access to inventory_balances and its underlying tables.`;
    $('warehouse-rows').innerHTML = '<tr><td colspan="4">Inventory unavailable.</td></tr>';
    $('product-rows').innerHTML = '<tr><td colspan="6">Inventory unavailable.</td></tr>';
    return;
  }
  inventoryRows = data || [];
  renderDashboard();
  $('last-updated').textContent = `Refreshed ${new Date().toLocaleString()}`;
}

const number = (value) => Number(value || 0);
const fmt = (value) => number(value).toLocaleString('en-IN', { maximumFractionDigits: 2 });
function renderDashboard() {
  const totals = inventoryRows.reduce((acc, row) => { acc.on += number(row.on_hand_qty); acc.res += number(row.reserved_qty); return acc; }, { on: 0, res: 0 });
  const locations = new Map();
  for (const row of inventoryRows) {
    const name = row.location_name || 'Unassigned';
    const current = locations.get(name) || { on: 0, res: 0 };
    current.on += number(row.on_hand_qty); current.res += number(row.reserved_qty); locations.set(name, current);
  }
  $('kpi-onhand').textContent = fmt(totals.on);
  $('kpi-reserved').textContent = fmt(totals.res);
  $('kpi-available').textContent = fmt(totals.on - totals.res);
  $('kpi-locations').textContent = fmt(locations.size);
  $('warehouse-rows').innerHTML = [...locations.entries()].sort((a,b)=>a[0].localeCompare(b[0])).map(([name,v]) => `<tr><td>${escapeHtml(name)}</td><td class="num">${fmt(v.on)}</td><td class="num">${fmt(v.res)}</td><td class="num">${fmt(v.on-v.res)}</td></tr>`).join('') || '<tr><td colspan="4">No inventory records found.</td></tr>';
  renderProductRows();
}
function renderProductRows() {
  const q = ($('search-box').value || '').trim().toLowerCase();
  const rows = inventoryRows.filter(r => [r.location_name,r.category,r.model_name].some(v => String(v || '').toLowerCase().includes(q)));
  $('product-rows').innerHTML = rows.map(r => `<tr><td>${escapeHtml(r.location_name || '')}</td><td>${escapeHtml(r.category || '')}</td><td>${escapeHtml(r.model_name || '')}</td><td class="num">${fmt(r.on_hand_qty)}</td><td class="num">${fmt(r.reserved_qty)}</td><td class="num">${fmt(number(r.on_hand_qty)-number(r.reserved_qty))}</td></tr>`).join('') || '<tr><td colspan="6">No matching inventory records.</td></tr>';
}
function escapeHtml(value) { return String(value).replace(/[&<>"']/g, ch => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[ch])); }
