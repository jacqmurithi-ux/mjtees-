import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const migration = await readFile(new URL('../supabase/migrations/20261120195854_custom_job_quick_sales.sql', import.meta.url), 'utf8');
const bundleMigration = await readFile(new URL('../supabase/migrations/20261121183000_custom_job_bundle_quick_sales.sql', import.meta.url), 'utf8');
const vinylBundleMigration = await readFile(new URL('../supabase/migrations/20261121211000_custom_job_bundle_vinyl_addons.sql', import.meta.url), 'utf8');
const vinylAddon = await readFile(new URL('../src/VinylAddonCalculator.tsx', import.meta.url), 'utf8');
const vinylIntegrationTest = await readFile(new URL('../supabase/tests/custom_job_bundle_vinyl.test.sql', import.meta.url), 'utf8');
const operations = await readFile(new URL('../src/Operations.tsx', import.meta.url), 'utf8');

test('custom job Quick Sale accepts a one-off price without creating a catalogue standard price', () => {
  assert.match(migration, /owner_create_custom_job_quick_sale/);
  assert.match(migration, /'Custom jobs','shop_1','job_costed'/);
  assert.match(migration, /one_off_custom_job/);
  assert.match(migration, /'transaction_type','custom_job'/);
  assert.match(migration, /'one_off_price',true/);
  assert.match(migration, /'agreed_unit_price',round\(p_agreed_price,2\)/);
  assert.match(migration, /- 'catalogue_standard_price'/);
  assert.doesNotMatch(migration, /'catalogue_standard_price'\s*,\s*round\(p_agreed_price,2\)/);
});

test('custom job invoice retains description, dimensions, method and costing profile without a temporary catalogue reference', () => {
  assert.match(migration, /set description=v_label[\s\S]*item_type='custom_production'/);
  assert.match(migration, /'description',btrim\(p_description\)/);
  assert.match(migration, /'dimensions',btrim\(p_dimensions\)/);
  assert.match(migration, /'production_method',p_production_method/);
  assert.match(migration, /'profile_id',p_costing_profile_id/);
  assert.match(migration, /- 'catalogue_item_id'[\s\S]*- 'catalogue_item_name'/);
  assert.match(migration, /details=\(coalesce\(details,'\{\}'::jsonb\)-'catalogue_item_id'\)/);
  assert.match(migration, /delete from public\.catalogue_item_methods[\s\S]*delete from public\.catalogue_items/);
});

test('custom job Quick Sale enforces whole-number quantities in the database', () => {
  assert.match(migration, /p_quantity<>trunc\(p_quantity\)/);
  assert.match(migration, /Quantity must be a whole number greater than zero/);
});

test('custom job Quick Sale retains costing, payment and margin controls in the UI', () => {
  assert.match(operations, /customDimensions/);
  assert.match(operations, /customProfileId/);
  assert.match(operations, /owner_create_custom_job_bundle_quick_sale/);
  assert.match(operations, /p_dimensions:customDimensions\.trim\(\)/);
  assert.match(operations, /p_costing_profile_id:customProfileId/);
  assert.match(operations, /p_allow_below_floor:quickBelowFloor/);
  assert.match(operations, /p_payment_amount:paid/);
  assert.match(operations, /Custom job — costing required/);
});


test('custom job bundle creates one invoice with separate catalogue lines and one combined payment', () => {
  assert.match(bundleMigration, /owner_create_custom_job_bundle_quick_sale/);
  assert.match(bundleMigration, /owner_create_custom_job_quick_sale\(/);
  assert.match(bundleMigration, /owner_create_quick_sale\(/);
  assert.match(bundleMigration, /update public\.sales_invoice_items[\s\S]*set invoice_id=v_invoice/);
  assert.match(bundleMigration, /delete from public\.sales_invoices[\s\S]*id=v_temp_invoice/);
  assert.match(bundleMigration, /sum\(line_total\)/);
  assert.match(bundleMigration, /insert into public\.payments/);
  assert.match(bundleMigration, /insert into public\.payment_allocations[\s\S]*v_invoice,v_paid/);
  assert.match(bundleMigration, /v_paid>v_total/);
  assert.match(bundleMigration, /revoke all on function public\.owner_create_custom_job_bundle_quick_sale[\s\S]*from public,anon/);
  assert.match(operations, /Optional catalogue products \/ services/);
  assert.match(operations, /p_catalogue_lines:quickAddonLines\.map/);
  assert.match(operations, /Estimated combined sale total/);
});


test('custom job bundle processes vinyl add-ons through the canonical stock-consuming RPC', () => {
  assert.match(vinylBundleMigration, /owner_create_vinyl_sticker_quick_sale/);
  assert.match(vinylBundleMigration, /from public\.stock_items[\s\S]*for update/);
  assert.match(vinylBundleMigration, /ceil\(\(\(v_area\*v_quantity\)\/\(v_roll_width\*39\.37\)\)\*1000000\)\/1000000/);
  assert.match(vinylBundleMigration, /p_payment_amount=>0/);
  assert.match(vinylBundleMigration, /set entity_id=v_invoice[\s\S]*bundle_addon_index/);
  assert.match(vinylBundleMigration, /Exactly one combined payment/);
  assert.match(vinylBundleMigration, /insert into public\.payments/);
  assert.match(vinylBundleMigration, /insert into public\.payment_allocations/);
});

test('vinyl add-on UI captures dimensions, stock colour, roll width and direct costs', () => {
  assert.match(operations, /import VinylAddonCalculator from '\.\/VinylAddonCalculator'/);
  assert.match(operations, /<VinylAddonCalculator line=\{line\} onChange=\{update\}/);
  assert.match(operations, /vinyl_length_inches:/);
  assert.match(operations, /vinyl_stock_item_id:/);
  assert.match(vinylAddon, /Sticker length \(inches\)/);
  assert.match(vinylAddon, /Sticker width \(inches\)/);
  assert.match(vinylAddon, /Roll width \(inches\)/);
  assert.match(vinylAddon, /Vinyl colour \/ stock item/);
  assert.match(vinylAddon, /Cutting \/ weeding labour per piece/);
  assert.match(vinylAddon, /Transfer tape per piece/);
  assert.match(vinylAddon, /Application labour per piece/);
});

test('database integration test covers successful sale, insufficient stock and transaction rollback', () => {
  assert.match(vinylIntegrationTest, /successful mixed-supply custom job and vinyl add-ons/);
  assert.match(vinylIntegrationTest, /insufficient stock on a later add-on rejects the complete bundle/);
  assert.match(vinylIntegrationTest, /earlier successful vinyl deduction is fully rolled back/);
  assert.match(vinylIntegrationTest, /failed bundle leaves no payment record/);
});
