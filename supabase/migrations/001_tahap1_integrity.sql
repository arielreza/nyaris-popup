-- =============================================================================
-- Migration 001: Tahap 1 — Integritas Database & Perhitungan Keuangan (P0)
-- =============================================================================
-- Aman dijalankan di SQL Editor Supabase produksi (idempotent, tanpa menghapus data).
-- Mencakup:
--   1. Composite UNIQUE (event_id, receipt_code) + revisi trigger generate_receipt_code()
--   2. Revisi trigger compute_item_cuts() agar mendukung bagi hasil 0%
--   3. CHECK constraints persentase (0–100%, total <= 100%) & gross_amount > 0
--   4. Index FK dasar & partial unique index anti-duplikat brand/booth per event
--   5. Fungsi RPC atomik create_pos_transaction()
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Composite UNIQUE (event_id, receipt_code) pada tabel transactions
-- -----------------------------------------------------------------------------
ALTER TABLE transactions DROP CONSTRAINT IF EXISTS transactions_receipt_code_key;

DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'transactions_event_receipt_code_unique'
  ) THEN
    ALTER TABLE transactions
      ADD CONSTRAINT transactions_event_receipt_code_unique UNIQUE (event_id, receipt_code);
  END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS idx_transactions_client_tx_id_unique
  ON transactions (client_tx_id)
  WHERE client_tx_id IS NOT NULL;


-- -----------------------------------------------------------------------------
-- 2. CHECK Constraints Integritas Angka & Bagi Hasil (0–100%, total <= 100%)
-- -----------------------------------------------------------------------------
DO $$ BEGIN
  -- events
  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_venue_share_percent_check;
  ALTER TABLE events ADD CONSTRAINT events_venue_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) >= 0 AND COALESCE(venue_share_percent, 0) <= 100);

  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_organizer_share_percent_check;
  ALTER TABLE events ADD CONSTRAINT events_organizer_share_percent_check
    CHECK (COALESCE(organizer_share_percent, 0) >= 0 AND COALESCE(organizer_share_percent, 0) <= 100);

  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_total_share_percent_check;
  ALTER TABLE events ADD CONSTRAINT events_total_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) + COALESCE(organizer_share_percent, 0) <= 100);

  -- tenants
  ALTER TABLE tenants DROP CONSTRAINT IF EXISTS tenants_venue_share_percent_check;
  ALTER TABLE tenants ADD CONSTRAINT tenants_venue_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) >= 0 AND COALESCE(venue_share_percent, 0) <= 100);

  ALTER TABLE tenants DROP CONSTRAINT IF EXISTS tenants_organizer_share_percent_check;
  ALTER TABLE tenants ADD CONSTRAINT tenants_organizer_share_percent_check
    CHECK (COALESCE(organizer_share_percent, 0) >= 0 AND COALESCE(organizer_share_percent, 0) <= 100);

  ALTER TABLE tenants DROP CONSTRAINT IF EXISTS tenants_total_share_percent_check;
  ALTER TABLE tenants ADD CONSTRAINT tenants_total_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) + COALESCE(organizer_share_percent, 0) <= 100);

  -- transactions
  ALTER TABLE transactions DROP CONSTRAINT IF EXISTS transactions_total_amount_check;
  ALTER TABLE transactions ADD CONSTRAINT transactions_total_amount_check
    CHECK (COALESCE(total_amount, 0) >= 0);

  -- transaction_items
  ALTER TABLE transaction_items DROP CONSTRAINT IF EXISTS transaction_items_gross_amount_check;
  ALTER TABLE transaction_items ADD CONSTRAINT transaction_items_gross_amount_check
    CHECK (gross_amount > 0);

  ALTER TABLE transaction_items DROP CONSTRAINT IF EXISTS transaction_items_venue_share_percent_check;
  ALTER TABLE transaction_items ADD CONSTRAINT transaction_items_venue_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) >= 0 AND COALESCE(venue_share_percent, 0) <= 100);

  ALTER TABLE transaction_items DROP CONSTRAINT IF EXISTS transaction_items_organizer_share_percent_check;
  ALTER TABLE transaction_items ADD CONSTRAINT transaction_items_organizer_share_percent_check
    CHECK (COALESCE(organizer_share_percent, 0) >= 0 AND COALESCE(organizer_share_percent, 0) <= 100);

  ALTER TABLE transaction_items DROP CONSTRAINT IF EXISTS transaction_items_total_share_percent_check;
  ALTER TABLE transaction_items ADD CONSTRAINT transaction_items_total_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) + COALESCE(organizer_share_percent, 0) <= 100);
END $$;


-- -----------------------------------------------------------------------------
-- 3. Index FK Dasar & Partial Unique Index Anti-Duplikat Brand / Booth
-- -----------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_tenants_event_id
  ON tenants (event_id);

CREATE INDEX IF NOT EXISTS idx_tenants_master_tenant_id
  ON tenants (master_tenant_id);

CREATE INDEX IF NOT EXISTS idx_transactions_event_created
  ON transactions (event_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_transaction_items_transaction_id
  ON transaction_items (transaction_id);

CREATE INDEX IF NOT EXISTS idx_transaction_items_tenant_id
  ON transaction_items (tenant_id);

CREATE UNIQUE INDEX IF NOT EXISTS idx_master_tenants_name_unique
  ON master_tenants (LOWER(TRIM(name)));

CREATE UNIQUE INDEX IF NOT EXISTS idx_tenants_event_name_unique
  ON tenants (event_id, LOWER(TRIM(name)));

CREATE UNIQUE INDEX IF NOT EXISTS idx_tenants_event_booth_unique
  ON tenants (event_id, LOWER(TRIM(booth_number)))
  WHERE NULLIF(TRIM(booth_number), '') IS NOT NULL;


-- -----------------------------------------------------------------------------
-- 4. Trigger compute_item_cuts(): dukung bagi hasil 0% secara akurat
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION compute_item_cuts()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    -- Fallback legacy HANYA jika kedua kolom split bernilai NULL (0% eksplisit tetap dipertahankan)
    IF NEW.venue_share_percent IS NULL
       AND NEW.organizer_share_percent IS NULL
       AND NEW.share_percent IS NOT NULL
       AND NEW.share_percent > 0 THEN
        NEW.venue_share_percent     := NEW.share_percent;
        NEW.organizer_share_percent := 0.0;
    END IF;

    NEW.venue_share_percent     := COALESCE(NEW.venue_share_percent, 0.0);
    NEW.organizer_share_percent := COALESCE(NEW.organizer_share_percent, 0.0);
    NEW.venue_cut               := ROUND(NEW.gross_amount * (NEW.venue_share_percent / 100.0), 0);
    NEW.organizer_cut           := ROUND(NEW.gross_amount * (NEW.organizer_share_percent / 100.0), 0);
    NEW.share_percent           := NEW.venue_share_percent + NEW.organizer_share_percent;
    NEW.tenant_net              := NEW.gross_amount - NEW.venue_cut - NEW.organizer_cut;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_compute_item_cuts ON transaction_items;
CREATE TRIGGER trg_compute_item_cuts
    BEFORE INSERT OR UPDATE ON transaction_items
    FOR EACH ROW
    EXECUTE FUNCTION compute_item_cuts();


-- -----------------------------------------------------------------------------
-- 5. Trigger generate_receipt_code(): MAX suffix + 1 per event & prefix
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION generate_receipt_code()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_event_name text;
    v_prefix     text;
    v_seq        integer;
BEGIN
    IF NEW.receipt_code IS NULL OR TRIM(NEW.receipt_code) = '' OR UPPER(TRIM(NEW.receipt_code)) = 'AUTO' THEN
        IF NEW.event_id IS NOT NULL THEN
            PERFORM pg_advisory_xact_lock(hashtext('receipt_code:' || NEW.event_id::text));
            SELECT name INTO v_event_name FROM events WHERE id = NEW.event_id;
        ELSE
            PERFORM pg_advisory_xact_lock(hashtext('receipt_code:global'));
        END IF;

        IF v_event_name IS NOT NULL THEN
            v_prefix := UPPER(REGEXP_REPLACE(v_event_name, '[^a-zA-Z0-9]', '', 'g'));
            IF LENGTH(v_prefix) >= 3 THEN
                v_prefix := SUBSTRING(v_prefix FROM 1 FOR 3);
            ELSIF LENGTH(v_prefix) > 0 THEN
                v_prefix := RPAD(v_prefix, 3, 'X');
            ELSE
                v_prefix := 'POS';
            END IF;
        ELSE
            v_prefix := 'POS';
        END IF;

        SELECT COALESCE(
            MAX(SUBSTRING(receipt_code FROM '([0-9]+)$')::integer),
            0
        ) + 1
        INTO v_seq
        FROM transactions
        WHERE event_id IS NOT DISTINCT FROM NEW.event_id
          AND receipt_code ~ ('^' || v_prefix || '-[0-9]+$');

        NEW.receipt_code := v_prefix || '-' || LPAD(v_seq::text, GREATEST(4, LENGTH(v_seq::text)), '0');
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_generate_receipt_code ON transactions;
CREATE TRIGGER trg_generate_receipt_code
    BEFORE INSERT ON transactions
    FOR EACH ROW
    EXECUTE FUNCTION generate_receipt_code();


-- -----------------------------------------------------------------------------
-- 6. Atomic RPC: create_pos_transaction (SECURITY INVOKER)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION create_pos_transaction(
    p_event_id       uuid,
    p_client_tx_id   uuid,
    p_payment_method text,
    p_cash_tendered  numeric DEFAULT NULL,
    p_items          jsonb   DEFAULT '[]'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
    v_event          record;
    v_existing       record;
    v_tx             record;
    v_elem           jsonb;
    v_tenant_id      uuid;
    v_gross          numeric;
    v_total_amount   numeric := 0;
    v_cash_tendered  numeric := NULL;
    v_change_amount  numeric := NULL;
    v_inserted_count integer := 0;
BEGIN
    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'Event wajib dipilih sebelum memproses pembayaran.';
    END IF;

    IF p_payment_method NOT IN ('QRIS', 'CASH') THEN
        RAISE EXCEPTION 'Metode pembayaran tidak valid: %', COALESCE(p_payment_method, 'NULL');
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Keranjang belanja tidak boleh kosong.';
    END IF;

    IF p_client_tx_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('client_tx:' || p_client_tx_id::text));

        SELECT id, receipt_code, created_at, total_amount, cash_tendered, change_amount
        INTO v_existing
        FROM transactions
        WHERE client_tx_id = p_client_tx_id
        LIMIT 1;

        IF FOUND THEN
            RETURN jsonb_build_object(
                'id',             v_existing.id,
                'receipt_code',   v_existing.receipt_code,
                'created_at',     v_existing.created_at,
                'total_amount',   v_existing.total_amount,
                'cash_tendered',  v_existing.cash_tendered,
                'change_amount',  v_existing.change_amount,
                'idempotent_hit', true
            );
        END IF;
    END IF;

    SELECT id, name, status, is_active
    INTO v_event
    FROM events
    WHERE id = p_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event tidak ditemukan.';
    END IF;

    IF UPPER(COALESCE(v_event.status, CASE WHEN COALESCE(v_event.is_active, true) THEN 'ACTIVE' ELSE 'COMPLETED' END)) <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Event "%" sudah berstatus COMPLETED dan tidak dapat menerima transaksi baru.', v_event.name;
    END IF;

    FOR v_elem IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_tenant_id := NULLIF(v_elem->>'tenant_id', '')::uuid;
        v_gross     := (v_elem->>'gross_amount')::numeric;

        IF v_tenant_id IS NULL THEN
            RAISE EXCEPTION 'Item keranjang tidak memiliki tenant yang valid.';
        END IF;

        IF v_gross IS NULL OR v_gross <= 0 THEN
            RAISE EXCEPTION 'Nominal setiap item harus lebih besar dari Rp 0.';
        END IF;

        PERFORM 1
        FROM tenants
        WHERE id = v_tenant_id
          AND event_id = p_event_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Salah satu booth di keranjang sudah tidak terdaftar pada event ini. Silakan perbarui keranjang.';
        END IF;

        v_total_amount := v_total_amount + v_gross;
    END LOOP;

    IF p_payment_method = 'CASH' THEN
        IF p_cash_tendered IS NULL OR p_cash_tendered = 0 THEN
            v_cash_tendered := v_total_amount;
            v_change_amount := 0;
        ELSIF p_cash_tendered < v_total_amount THEN
            RAISE EXCEPTION 'Uang tunai diterima kurang dari total belanja.';
        ELSE
            v_cash_tendered := p_cash_tendered;
            v_change_amount := p_cash_tendered - v_total_amount;
        END IF;
    END IF;

    INSERT INTO transactions (
        event_id,
        receipt_code,
        client_tx_id,
        payment_method,
        total_amount,
        cash_tendered,
        change_amount,
        status
    )
    VALUES (
        p_event_id,
        'AUTO',
        p_client_tx_id,
        p_payment_method,
        v_total_amount,
        v_cash_tendered,
        v_change_amount,
        'COMPLETED'
    )
    RETURNING id, receipt_code, created_at
    INTO v_tx;

    INSERT INTO transaction_items (
        transaction_id,
        tenant_id,
        item_note,
        gross_amount,
        share_percent,
        venue_share_percent,
        organizer_share_percent
    )
    SELECT
        v_tx.id,
        t.id,
        NULLIF(TRIM(COALESCE(elem->>'item_note', '')), ''),
        (elem->>'gross_amount')::numeric,
        COALESCE(t.venue_share_percent, 0) + COALESCE(t.organizer_share_percent, 0),
        COALESCE(t.venue_share_percent, 0),
        COALESCE(t.organizer_share_percent, 0)
    FROM jsonb_array_elements(p_items) AS elem
    JOIN tenants t
      ON t.id = (elem->>'tenant_id')::uuid
     AND t.event_id = p_event_id;

    GET DIAGNOSTICS v_inserted_count = ROW_COUNT;

    IF v_inserted_count <> jsonb_array_length(p_items) THEN
        RAISE EXCEPTION 'Gagal menyimpan seluruh item transaksi. Transaksi dibatalkan.';
    END IF;

    RETURN jsonb_build_object(
        'id',             v_tx.id,
        'receipt_code',   v_tx.receipt_code,
        'created_at',     v_tx.created_at,
        'total_amount',   v_total_amount,
        'cash_tendered',  v_cash_tendered,
        'change_amount',  v_change_amount,
        'idempotent_hit', false
    );
END;
$$;

REVOKE ALL ON FUNCTION create_pos_transaction(uuid, uuid, text, numeric, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION create_pos_transaction(uuid, uuid, text, numeric, jsonb) TO authenticated;

COMMIT;
