{ ==============================================================================
  uDatabaseSchema.pas — DDL-skema, triggers og indekser (ren data-unit)
  SRS-POS-LZR-2026-V1.3 · [DB-TAB-001..008] [DB-TRG-001] [NFR-PRF-001]

  Under-unit ([ARK-MOD-001]) til uDatabase. Indeholder ordret de CREATE-
  sætninger, som kravspecifikationen foreskriver, samt de to uforanderligheds-
  triggers trg_ej_prevent_update og trg_ej_prevent_delete på
  electronic_journal og ydelsesindekser til vareopslag (< 50 ms).
  Alle sætninger bruger IF NOT EXISTS og er dermed idempotente.
  ============================================================================== }
unit uDatabaseSchema;

{$mode objfpc}{$H+}

interface

{ ------------------------------------------------------------------------------
  DDL-skema — ordret efter kravspecifikationen [DB-TAB-001..008].
  ------------------------------------------------------------------------------ }
const
  DDL_TABLES: array[0..13] of String = (
    { [DB-TAB-001] users }
    'CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'username TEXT NOT NULL UNIQUE, full_name TEXT NOT NULL, role TEXT NOT NULL ' +
    'CHECK(role IN (''rvVolunteer'',''rvManager'',''rvAdmin'',''rvTechnician'')), ' +
    'password_hash TEXT NOT NULL, password_salt TEXT NOT NULL, pin_hash TEXT NULL, ' +
    'totp_secret TEXT NULL, totp_enabled INTEGER NOT NULL DEFAULT 0, ' +
    'login_qr_token_hash TEXT NULL, is_active INTEGER NOT NULL DEFAULT 1, ' +
    'created_at TEXT NOT NULL)',
    { [DB-TAB-002] events + event_products }
    'CREATE TABLE IF NOT EXISTS events (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'name TEXT NOT NULL, event_date TEXT NOT NULL, location TEXT NULL, ' +
    'is_active INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS event_products (' +
    'event_id INTEGER NOT NULL REFERENCES events(id) ON DELETE CASCADE, ' +
    'product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE, ' +
    'button_color TEXT NOT NULL DEFAULT ''#2563EB'', shortcut_key INTEGER NOT NULL DEFAULT 0, ' +
    'sort_order INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (event_id, product_id))',
    { [DB-TAB-003] products + product_recipes }
    'CREATE TABLE IF NOT EXISTS products (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'sku TEXT NOT NULL UNIQUE, barcode_raw TEXT NULL, name TEXT NOT NULL, ' +
    'category TEXT NOT NULL, product_type TEXT NOT NULL ' +
    'CHECK(product_type IN (''stocked'',''recipe'',''combo'')), ' +
    'requires_kitchen INTEGER NOT NULL DEFAULT 0, price_incl_vat INTEGER NOT NULL, ' +
    'vat_rate REAL NOT NULL DEFAULT 0.25, deposit_amount_incl_vat INTEGER NOT NULL DEFAULT 0, ' +
    'accounting_account_no INTEGER NOT NULL DEFAULT 1000, stock_qty REAL NOT NULL DEFAULT 0, ' +
    'reorder_threshold REAL NOT NULL DEFAULT 0, button_color TEXT NOT NULL DEFAULT ''#1E40AF'', ' +
    'shortcut_f_key INTEGER NOT NULL DEFAULT 0, is_active INTEGER NOT NULL DEFAULT 1)',
    'CREATE TABLE IF NOT EXISTS product_recipes (' +
    'parent_product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE, ' +
    'component_product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE RESTRICT, ' +
    'quantity_required REAL NOT NULL, PRIMARY KEY (parent_product_id, component_product_id))',
    { [DB-TAB-004] product_modifiers + kitchen_orders }
    'CREATE TABLE IF NOT EXISTS product_modifiers (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'category TEXT NOT NULL, label TEXT NOT NULL, extra_price_ore INTEGER NOT NULL DEFAULT 0)',
    'CREATE TABLE IF NOT EXISTS kitchen_orders (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'terminal_id TEXT NOT NULL, order_no TEXT NOT NULL, receipt_no TEXT NOT NULL, ' +
    'items_summary TEXT NOT NULL, status TEXT NOT NULL ' +
    'CHECK(status IN (''RECEIVED'',''PREPARING'',''READY'',''DELIVERED'')), ' +
    'created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
    { [DB-TAB-005] stock_movements }
    'CREATE TABLE IF NOT EXISTS stock_movements (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'product_id INTEGER NOT NULL REFERENCES products(id), movement_type TEXT NOT NULL ' +
    'CHECK(movement_type IN (''sale'',''restock'',''waste'',''staff'',''count_adjustment'')), ' +
    'qty_change REAL NOT NULL, reference_id TEXT NOT NULL, note TEXT NULL, ' +
    'user_id INTEGER NOT NULL REFERENCES users(id), created_at TEXT NOT NULL)',
    { [DB-TAB-006] electronic_journal (append-only) }
    'CREATE TABLE IF NOT EXISTS electronic_journal (entry_id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'terminal_id TEXT NOT NULL DEFAULT ''K1'', event_type TEXT NOT NULL CHECK(event_type IN (' +
    '''SALE'',''REFUND'',''VOID'',''Z_REPORT'',''X_REPORT'',''CASH_IN'',''CASH_OUT'',' +
    '''DRAWER_OPEN'',''TRAINING_SALE'',''PROFORMA_PRINT'',''TIME_ADJUST'')), ' +
    'is_training INTEGER NOT NULL DEFAULT 0, receipt_no TEXT NOT NULL UNIQUE, ' +
    'refund_of_receipt_no TEXT NULL, buyer_company_name TEXT NULL, buyer_cvr TEXT NULL, ' +
    'payment_method TEXT NULL, total_incl_vat_ore INTEGER NOT NULL DEFAULT 0, ' +
    'total_vat_ore INTEGER NOT NULL DEFAULT 0, total_deposit_ore INTEGER NOT NULL DEFAULT 0, ' +
    'cash_paid_ore INTEGER NOT NULL DEFAULT 0, mobilepay_paid_ore INTEGER NOT NULL DEFAULT 0, ' +
    'mobilepay_fee_ore INTEGER NOT NULL DEFAULT 0, event_id INTEGER NULL REFERENCES events(id), ' +
    'user_id INTEGER NOT NULL REFERENCES users(id), timestamp TEXT NOT NULL, ' +
    'payload_json TEXT NOT NULL, prev_entry_hash TEXT NOT NULL, payload_hash TEXT NOT NULL, ' +
    'signature TEXT NOT NULL, certificate_serial TEXT NOT NULL)',
    { [DB-TAB-007] z_reports }
    'CREATE TABLE IF NOT EXISTS z_reports (z_report_no INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'z_report_code TEXT NOT NULL UNIQUE, terminal_id TEXT NOT NULL DEFAULT ''K1'', ' +
    'opened_at TEXT NOT NULL, closed_at TEXT NOT NULL, event_id INTEGER NULL REFERENCES events(id), ' +
    'event_name TEXT NOT NULL, opening_float_ore INTEGER NOT NULL DEFAULT 0, ' +
    'total_sales_incl_vat_ore INTEGER NOT NULL DEFAULT 0, total_vat_ore INTEGER NOT NULL DEFAULT 0, ' +
    'total_deposit_ore INTEGER NOT NULL DEFAULT 0, sales_cash_ore INTEGER NOT NULL DEFAULT 0, ' +
    'sales_mobilepay_ore INTEGER NOT NULL DEFAULT 0, mobilepay_fees_ore INTEGER NOT NULL DEFAULT 0, ' +
    'cash_in_ore INTEGER NOT NULL DEFAULT 0, cash_out_ore INTEGER NOT NULL DEFAULT 0, ' +
    'counted_cash_ore INTEGER NOT NULL DEFAULT 0, cash_difference_ore INTEGER NOT NULL DEFAULT 0, ' +
    'difference_note TEXT NULL, journal_entry_id INTEGER NOT NULL REFERENCES electronic_journal(entry_id), ' +
    'exported_to_accounting_at TEXT NULL, exported_system TEXT NULL)',
    { [DB-TAB-008] expenses, attachments, receipt_templates, audit_log, app_settings }
    'CREATE TABLE IF NOT EXISTS expenses (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'event_id INTEGER NULL REFERENCES events(id), user_id INTEGER NOT NULL REFERENCES users(id), ' +
    'paid_by_name TEXT NOT NULL, description TEXT NOT NULL, amount_incl_vat_ore INTEGER NOT NULL, ' +
    'vat_ore INTEGER NOT NULL, account_no INTEGER NOT NULL, attachment_id INTEGER NULL, ' +
    'exported_at TEXT NULL, created_at TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS attachments (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'ref_type TEXT NOT NULL, ref_id TEXT NOT NULL, file_path TEXT NOT NULL, ' +
    'sha256_hash TEXT NOT NULL, fiscal_year INTEGER NOT NULL, created_at TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS receipt_templates (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'name TEXT NOT NULL, logo_path TEXT NULL, logo_dither_threshold INTEGER NOT NULL DEFAULT 128, ' +
    'logo_contrast INTEGER NOT NULL DEFAULT 0, header_text TEXT NOT NULL, footer_text TEXT NOT NULL, ' +
    'return_policy_text TEXT NOT NULL, print_return_barcode INTEGER NOT NULL DEFAULT 1, ' +
    'campaign_qr_data TEXT NULL, campaign_qr_text TEXT NULL, ' +
    'font_size TEXT NOT NULL DEFAULT ''rfsNormal'', line_spacing_px INTEGER NOT NULL DEFAULT 4, ' +
    'show_sku INTEGER NOT NULL DEFAULT 1, multiline_item_details INTEGER NOT NULL DEFAULT 0, ' +
    'show_per_item_vat INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS audit_log (id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'user_id INTEGER NULL, action TEXT NOT NULL, details TEXT NOT NULL, created_at TEXT NOT NULL)'
  );

  DDL_SETTINGS =
    'CREATE TABLE IF NOT EXISTS app_settings (setting_key TEXT PRIMARY KEY, ' +
    'setting_value TEXT NOT NULL)';

  { [DB-TRG-001] Uforanderligheds-triggers + ydelsesindekser [NFR-PRF-001]. }
  DDL_TRIGGERS_INDEXES: array[0..8] of String = (
    'CREATE TRIGGER IF NOT EXISTS trg_ej_prevent_update BEFORE UPDATE ON electronic_journal ' +
    'BEGIN SELECT RAISE(ABORT, ''Electronic journal is append-only''); END',
    'CREATE TRIGGER IF NOT EXISTS trg_ej_prevent_delete BEFORE DELETE ON electronic_journal ' +
    'BEGIN SELECT RAISE(ABORT, ''Electronic journal is append-only''); END',
    'CREATE INDEX IF NOT EXISTS idx_ej_event_type ON electronic_journal(event_type)',
    'CREATE INDEX IF NOT EXISTS idx_ej_timestamp ON electronic_journal(timestamp)',
    'CREATE INDEX IF NOT EXISTS idx_ej_refund_of ON electronic_journal(refund_of_receipt_no)',
    'CREATE INDEX IF NOT EXISTS idx_products_barcode ON products(barcode_raw)',
    'CREATE INDEX IF NOT EXISTS idx_sm_product ON stock_movements(product_id)',
    'CREATE INDEX IF NOT EXISTS idx_ko_status ON kitchen_orders(status)',
    'CREATE INDEX IF NOT EXISTS idx_att_ref ON attachments(ref_type, ref_id)'
  );

implementation

end.
