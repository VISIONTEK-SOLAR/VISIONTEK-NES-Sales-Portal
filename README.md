# Existing Supabase database

The VISIONTEK NES Supabase project has already been configured with product master, warehouse locations, opening stock ledger entries, and the `inventory_balances` view in the guided setup.

Do not rerun an old schema or seed script against the existing project. This folder intentionally contains no migration SQL. The Phase 1 website reads the existing `public.inventory_balances` view only.

Before publishing to employees, verify authenticated SELECT access and RLS policies for the view and its underlying tables. Never expose a service-role or secret key in the website.
