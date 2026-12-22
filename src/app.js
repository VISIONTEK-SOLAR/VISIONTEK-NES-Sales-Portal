
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { SUPABASE_URL, SUPABASE_ANON_KEY } from './config.js';

const $ = (id) => document.getElementById(id);

const validConfig =
  SUPABASE_URL.startsWith('https://') &&
  !SUPABASE_URL.includes('YOUR_PROJECT_REF') &&
  SUPABASE_ANON_KEY &&
  !SUPABASE_ANON_KEY.includes('YOUR_SUPABASE');

let supabase = null;
let currentUser = null;
let currentProfile = null;
let inventoryRows = [];
let loading = false;

const number = (value) => Number(value || 0);

const fmt = (value) =>
  number(value).toLocaleString('en-IN', {
    maximumFractionDigits: 2
  });

function showMessage(id, message, isError = false) {
  const element = $(id);
  if (!element) return;

  element.textContent = message;
  element.classList.toggle('error', isError);
}

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (character) => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;'
  })[character]);
}

function setLoadingState(value) {
  loading = value;

  const button = $('refresh-btn');
  if (button) {
    button.disabled = value;
    button.textContent = value ? 'Refreshing…' : 'Refresh data';
  }
}

function clearDashboard() {
  inventoryRows = [];

  $('kpi-onhand').textContent = '—';
  $('kpi-reserved').textContent = '—';
  $('kpi-available').textContent = '—';
  $('kpi-locations').textContent = '—';

  $('warehouse-rows').innerHTML =
    '<tr><td colspan="4">No inventory loaded.</td></tr>';

  $('product-rows').innerHTML =
    '<tr><td colspan="6">No inventory loaded.</td></tr>';

  $('last-updated').textContent = '';
}

function showLogin() {
  $('login-panel').hidden = false;
  $('dashboard').hidden = true;
  $('signout-btn').hidden = true;
  $('session-label').textContent = 'Not signed in';
  clearDashboard();
}

function showDashboard() {
  $('login-panel').hidden = true;
  $('dashboard').hidden = false;
  $('signout-btn').hidden = false;

  const name = currentProfile.full_name || currentUser.email;
  const role = currentProfile.role.toUpperCase();

  $('session-label').textContent = `${name} | ${role}`;
}

async function loadUserProfile(user) {
  const { data, error } = await supabase
    .from('profiles')
    .select('id, full_name, email, role, department, active')
    .eq('id', user.id)
    .maybeSingle();

  if (error) {
    throw new Error(`Unable to verify your user profile: ${error.message}`);
  }

  if (!data) {
    throw new Error(
      'Your login exists, but your VISIONTEK portal profile has not been created. Contact the portal administrator.'
    );
  }

  if (!data.active) {
    throw new Error(
      'Your portal account is inactive. Contact the portal administrator.'
    );
  }

  const allowedRoles = ['admin', 'employee', 'management'];

  if (!allowedRoles.includes(data.role)) {
    throw new Error(
      'Your account has an invalid portal role. Contact the portal administrator.'
    );
  }

  return data;
}

async function setSession(session) {
  if (!session) {
    currentUser = null;
    currentProfile = null;
    showLogin();
    return;
  }

  currentUser = session.user;

  try {
    showMessage('login-message', 'Verifying your portal access…');

    currentProfile = await loadUserProfile(currentUser);

    showDashboard();
    showMessage('login-message', '');

    await loadInventory();
  } catch (error) {
    console.error('Profile verification failed:', error);

    currentUser = null;
    currentProfile = null;

    await supabase.auth.signOut();

    showLogin();
    showMessage('login-message', error.message, true);
  }
}

async function signIn(event) {
  event.preventDefault();

  if (!supabase) return;

  const email = $('email').value.trim();
  const password = $('password').value;

  showMessage('login-message', 'Signing in…');

  const { error } = await supabase.auth.signInWithPassword({
    email,
    password
  });

  if (error) {
    showMessage('login-message', error.message, true);
  }
}

async function signOut() {
  if (!supabase) return;

  const { error } = await supabase.auth.signOut();

  if (error) {
    showMessage('error-message', error.message, true);
  }
}

async function loadInventory() {
  if (!supabase || !currentUser || loading) return;

  setLoadingState(true);
  showMessage('error-message', '');

  $('warehouse-rows').innerHTML =
    '<tr><td colspan="4">Loading inventory…</td></tr>';

  $('product-rows').innerHTML =
    '<tr><td colspan="6">Loading inventory…</td></tr>';

  try {
    const { data, error } = await supabase
      .from('inventory_balances')
      .select(
        'location_name, product_variant_id, model_name, category, on_hand_qty, reserved_qty'
      )
      .order('location_name')
      .order('model_name');

    if (error) {
      throw new Error(error.message);
    }

    inventoryRows = data || [];

    renderDashboard();

    $('last-updated').textContent =
      `Refreshed ${new Date().toLocaleString('en-IN')}`;

  } catch (error) {
    console.error('Inventory loading failed:', error);

    showMessage(
      'error-message',
      `Could not load inventory: ${error.message}`,
      true
    );

    $('warehouse-rows').innerHTML =
      '<tr><td colspan="4">Inventory unavailable.</td></tr>';

    $('product-rows').innerHTML =
      '<tr><td colspan="6">Inventory unavailable.</td></tr>';

  } finally {
    setLoadingState(false);
  }
}

function renderDashboard() {
  const totals = inventoryRows.reduce(
    (acc, row) => {
      acc.on += number(row.on_hand_qty);
      acc.res += number(row.reserved_qty);
      return acc;
    },
    { on: 0, res: 0 }
  );

  const locations = new Map();

  for (const row of inventoryRows) {
    const name = row.location_name || 'Unassigned';

    const current = locations.get(name) || {
      on: 0,
      res: 0
    };

    current.on += number(row.on_hand_qty);
    current.res += number(row.reserved_qty);

    locations.set(name, current);
  }

  $('kpi-onhand').textContent = fmt(totals.on);
  $('kpi-reserved').textContent = fmt(totals.res);
  $('kpi-available').textContent = fmt(totals.on - totals.res);
  $('kpi-locations').textContent = fmt(locations.size);

  $('warehouse-rows').innerHTML =
    [...locations.entries()]
      .sort((a, b) => a[0].localeCompare(b[0]))
      .map(([name, values]) => `
        <tr>
          <td>${escapeHtml(name)}</td>
          <td class="num">${fmt(values.on)}</td>
          <td class="num">${fmt(values.res)}</td>
          <td class="num">${fmt(values.on - values.res)}</td>
        </tr>
      `)
      .join('') ||
    '<tr><td colspan="4">No inventory records found.</td></tr>';

  renderProductRows();
}

function renderProductRows() {
  const search = ($('search-box').value || '')
    .trim()
    .toLowerCase();

  const rows = inventoryRows.filter((row) => {
    const searchableFields = [
      row.location_name,
      row.category,
      row.model_name
    ];

    return searchableFields.some((value) =>
      String(value || '').toLowerCase().includes(search)
    );
  });

  $('product-rows').innerHTML =
    rows.map((row) => {
      const onHand = number(row.on_hand_qty);
      const reserved = number(row.reserved_qty);
      const available = onHand - reserved;

      return `
        <tr>
          <td>${escapeHtml(row.location_name)}</td>
          <td>${escapeHtml(row.category)}</td>
          <td>${escapeHtml(row.model_name)}</td>
          <td class="num">${fmt(onHand)}</td>
          <td class="num">${fmt(reserved)}</td>
          <td class="num">${fmt(available)}</td>
        </tr>
      `;
    }).join('') ||
    '<tr><td colspan="6">No matching inventory records.</td></tr>';
}

function initializeEvents() {
  $('login-form').addEventListener('submit', signIn);
  $('signout-btn').addEventListener('click', signOut);
  $('refresh-btn').addEventListener('click', loadInventory);
  $('search-box').addEventListener('input', renderProductRows);
}

function initializeApp() {
  initializeEvents();

  if (!validConfig) {
    showMessage(
      'login-message',
      'Setup required: check src/config.js and enter your Supabase project URL and browser-safe publishable key.',
      true
    );

    $('login-form').querySelector('button').disabled = true;
    return;
  }

  supabase = createClient(SUPABASE_URL, SUPABASE_ANON_KEY);

  supabase.auth.onAuthStateChange((_event, session) => {
    setTimeout(() => setSession(session), 0);
  });

  supabase.auth.getSession().then(({ data, error }) => {
    if (error) {
      showMessage('login-message', error.message, true);
      return;
    }

    setSession(data.session);
  });
}

initializeApp();
