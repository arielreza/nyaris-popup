-- =============================================================================
-- PopUpPOS — Supabase Database Schema
-- Idempotent: safe to run multiple times
-- Supports 3-Way Revenue Share Split (Venue Share %, Organizer Share %, Tenant Net)
-- =============================================================================

-- ---------------------------------------------------------------------------
-- EXTENSIONS
-- ---------------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS "pgcrypto";   -- gen_random_uuid() on older PG
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";  -- belt-and-suspenders


-- =============================================================================
-- TABLES
-- =============================================================================

-- ---------------------------------------------------------------------------
-- master_tenants (Standalone Brand Directory)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS master_tenants (
    id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    name                    text        NOT NULL,
    category                text,
    instagram               text,
    pic_name                text,
    whatsapp                text,
    bank_name               text,
    bank_account            text,
    bank_holder             text,
    bank_info               text,
    contact_info            text,
    created_at              timestamptz DEFAULT now()
);

-- Safe migration columns for existing master_tenants
ALTER TABLE master_tenants ADD COLUMN IF NOT EXISTS instagram text;
ALTER TABLE master_tenants ADD COLUMN IF NOT EXISTS pic_name text;
ALTER TABLE master_tenants ADD COLUMN IF NOT EXISTS whatsapp text;
ALTER TABLE master_tenants ADD COLUMN IF NOT EXISTS bank_name text;
ALTER TABLE master_tenants ADD COLUMN IF NOT EXISTS bank_account text;
ALTER TABLE master_tenants ADD COLUMN IF NOT EXISTS bank_holder text;

-- ---------------------------------------------------------------------------
-- events
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS events (
    id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    name                    text        NOT NULL,
    venue                   text,
    event_dates             text,
    default_share_percent   numeric     DEFAULT 10.0,
    venue_share_percent     numeric     DEFAULT 10.0,
    organizer_share_percent numeric     DEFAULT 0.0,
    registration_fee        numeric     NOT NULL DEFAULT 0 CHECK (registration_fee >= 0),
    tnc_text                text,
    status                  text        NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'COMPLETED')),
    is_active               boolean     DEFAULT true,
    created_at              timestamptz DEFAULT now()
);

-- Safe migration columns for existing databases
ALTER TABLE events ADD COLUMN IF NOT EXISTS venue_share_percent numeric DEFAULT 10.0;
ALTER TABLE events ADD COLUMN IF NOT EXISTS organizer_share_percent numeric DEFAULT 0.0;
ALTER TABLE events ADD COLUMN IF NOT EXISTS registration_fee numeric NOT NULL DEFAULT 0;
ALTER TABLE events ADD COLUMN IF NOT EXISTS tnc_text text;
ALTER TABLE events ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'ACTIVE';
DO $$ BEGIN
  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_status_check;
  ALTER TABLE events ADD CONSTRAINT events_status_check CHECK (status IN ('ACTIVE', 'COMPLETED'));
  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_registration_fee_check;
  ALTER TABLE events ADD CONSTRAINT events_registration_fee_check CHECK (registration_fee >= 0);
EXCEPTION WHEN OTHERS THEN NULL;
END $$;
DO $$ BEGIN
  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_venue_share_percent_check;
  ALTER TABLE events ADD CONSTRAINT events_venue_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) >= 0 AND COALESCE(venue_share_percent, 0) <= 100);
  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_organizer_share_percent_check;
  ALTER TABLE events ADD CONSTRAINT events_organizer_share_percent_check
    CHECK (COALESCE(organizer_share_percent, 0) >= 0 AND COALESCE(organizer_share_percent, 0) <= 100);
  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_total_share_percent_check;
  ALTER TABLE events ADD CONSTRAINT events_total_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) + COALESCE(organizer_share_percent, 0) <= 100);
END $$;

-- ---------------------------------------------------------------------------
-- tenants
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS tenants (
    id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id                uuid        NOT NULL REFERENCES events(id) ON DELETE CASCADE,
    master_tenant_id        uuid        REFERENCES master_tenants(id) ON DELETE SET NULL,
    name                    text        NOT NULL,
    category                text,
    booth_number            text,
    share_percent           numeric     DEFAULT 10.0,
    venue_share_percent     numeric     DEFAULT 10.0,
    organizer_share_percent numeric     DEFAULT 0.0,
    access_token            uuid        UNIQUE DEFAULT gen_random_uuid(),
    bank_info               text,
    payout_status           text        DEFAULT 'PENDING'
                                        CHECK (payout_status IN ('PENDING', 'SETTLED')),
    created_at              timestamptz DEFAULT now()
);

-- Safe migration columns for existing databases
ALTER TABLE tenants ADD COLUMN IF NOT EXISTS venue_share_percent numeric DEFAULT 10.0;
ALTER TABLE tenants ADD COLUMN IF NOT EXISTS organizer_share_percent numeric DEFAULT 0.0;
ALTER TABLE tenants ADD COLUMN IF NOT EXISTS master_tenant_id uuid REFERENCES master_tenants(id) ON DELETE SET NULL;
DO $$ BEGIN
  ALTER TABLE tenants DROP CONSTRAINT IF EXISTS tenants_venue_share_percent_check;
  ALTER TABLE tenants ADD CONSTRAINT tenants_venue_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) >= 0 AND COALESCE(venue_share_percent, 0) <= 100);
  ALTER TABLE tenants DROP CONSTRAINT IF EXISTS tenants_organizer_share_percent_check;
  ALTER TABLE tenants ADD CONSTRAINT tenants_organizer_share_percent_check
    CHECK (COALESCE(organizer_share_percent, 0) >= 0 AND COALESCE(organizer_share_percent, 0) <= 100);
  ALTER TABLE tenants DROP CONSTRAINT IF EXISTS tenants_total_share_percent_check;
  ALTER TABLE tenants ADD CONSTRAINT tenants_total_share_percent_check
    CHECK (COALESCE(venue_share_percent, 0) + COALESCE(organizer_share_percent, 0) <= 100);
END $$;

-- ---------------------------------------------------------------------------
-- transactions
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS transactions (
    id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id        uuid        REFERENCES events(id),
    receipt_code    text,
    client_tx_id    uuid,
    payment_method  text        CHECK (payment_method IN ('QRIS', 'CASH')),
    total_amount    numeric     DEFAULT 0,
    cash_tendered   numeric(12,2),
    change_amount   numeric(12,2),
    status          text        DEFAULT 'COMPLETED'
                                CHECK (status IN ('COMPLETED', 'VOIDED', 'VOID')),
    void_reason     text,
    voided_at       timestamptz,
    created_at      timestamptz DEFAULT now(),
    CONSTRAINT transactions_event_receipt_code_unique UNIQUE (event_id, receipt_code)
);

-- Safe migration columns and constraints for existing transactions
ALTER TABLE transactions ADD COLUMN IF NOT EXISTS cash_tendered numeric(12,2);
ALTER TABLE transactions ADD COLUMN IF NOT EXISTS change_amount numeric(12,2);
ALTER TABLE transactions ADD COLUMN IF NOT EXISTS void_reason text;
ALTER TABLE transactions ADD COLUMN IF NOT EXISTS voided_at timestamptz;
ALTER TABLE transactions ADD COLUMN IF NOT EXISTS client_tx_id uuid;
CREATE UNIQUE INDEX IF NOT EXISTS idx_transactions_client_tx_id_unique ON transactions (client_tx_id) WHERE client_tx_id IS NOT NULL;
ALTER TABLE transactions DROP CONSTRAINT IF EXISTS transactions_receipt_code_key;
DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'transactions_event_receipt_code_unique'
  ) THEN
    ALTER TABLE transactions ADD CONSTRAINT transactions_event_receipt_code_unique UNIQUE (event_id, receipt_code);
  END IF;
END $$;
DO $$ BEGIN
  ALTER TABLE transactions DROP CONSTRAINT IF EXISTS transactions_status_check;
  ALTER TABLE transactions ADD CONSTRAINT transactions_status_check CHECK (status IN ('COMPLETED', 'VOIDED', 'VOID'));
  ALTER TABLE transactions DROP CONSTRAINT IF EXISTS transactions_total_amount_check;
  ALTER TABLE transactions ADD CONSTRAINT transactions_total_amount_check CHECK (COALESCE(total_amount, 0) >= 0);
EXCEPTION WHEN OTHERS THEN NULL;
END $$;

-- ---------------------------------------------------------------------------
-- transaction_items
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS transaction_items (
    id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    transaction_id          uuid        NOT NULL REFERENCES transactions(id) ON DELETE CASCADE,
    tenant_id               uuid        REFERENCES tenants(id),
    item_note               text,
    gross_amount            numeric     NOT NULL,
    share_percent           numeric     NOT NULL DEFAULT 10.0,
    venue_share_percent     numeric     DEFAULT 0.0,
    organizer_share_percent numeric     DEFAULT 0.0,
    venue_cut               numeric     DEFAULT 0.0,
    organizer_cut           numeric     DEFAULT 0.0,
    tenant_net              numeric,
    created_at              timestamptz DEFAULT now()
);

-- Safe migration columns for existing databases
ALTER TABLE transaction_items ADD COLUMN IF NOT EXISTS venue_share_percent numeric DEFAULT 0.0;
ALTER TABLE transaction_items ADD COLUMN IF NOT EXISTS organizer_share_percent numeric DEFAULT 0.0;
ALTER TABLE transaction_items ADD COLUMN IF NOT EXISTS venue_cut numeric DEFAULT 0.0;
DO $$ BEGIN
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


-- =============================================================================
-- INDEXES (Foreign Keys & Anti-Duplicate Guards)
-- =============================================================================
CREATE INDEX IF NOT EXISTS idx_tenants_event_id ON tenants (event_id);
CREATE INDEX IF NOT EXISTS idx_tenants_master_tenant_id ON tenants (master_tenant_id);
CREATE INDEX IF NOT EXISTS idx_transactions_event_created ON transactions (event_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_transaction_items_transaction_id ON transaction_items (transaction_id);
CREATE INDEX IF NOT EXISTS idx_transaction_items_tenant_id ON transaction_items (tenant_id);

CREATE UNIQUE INDEX IF NOT EXISTS idx_master_tenants_name_unique
    ON master_tenants (LOWER(TRIM(name)));
CREATE UNIQUE INDEX IF NOT EXISTS idx_tenants_event_name_unique
    ON tenants (event_id, LOWER(TRIM(name)));
CREATE UNIQUE INDEX IF NOT EXISTS idx_tenants_event_booth_unique
    ON tenants (event_id, LOWER(TRIM(booth_number)))
    WHERE NULLIF(TRIM(booth_number), '') IS NOT NULL;


-- =============================================================================
-- TRIGGER: auto-compute venue_cut, organizer_cut, and tenant_net (3-Way Split)
-- =============================================================================

CREATE OR REPLACE FUNCTION compute_item_cuts()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    -- Backwards compatibility ONLY when both split columns are NULL (explicit 0% is preserved)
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

-- Drop old trigger if exists, then recreate (idempotent)
DROP TRIGGER IF EXISTS trg_compute_item_cuts ON transaction_items;

CREATE TRIGGER trg_compute_item_cuts
    BEFORE INSERT OR UPDATE ON transaction_items
    FOR EACH ROW
    EXECUTE FUNCTION compute_item_cuts();


-- =============================================================================
-- TRIGGER: Sequential Collision-Free Receipt Code (<PREFIX>-0001 per Event)
-- =============================================================================
-- Locks per event using pg_advisory_xact_lock and derives the next sequential
-- number from MAX existing numeric suffix for (event_id, prefix) instead of
-- COUNT(*) + 1, preventing collisions across events or after deleting voids.
-- =============================================================================

CREATE OR REPLACE FUNCTION generate_receipt_code()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_event_name text;
    v_prefix     text;
    v_seq        integer;
BEGIN
    -- Only generate if NEW.receipt_code is NULL, empty, or 'AUTO'
    IF NEW.receipt_code IS NULL OR TRIM(NEW.receipt_code) = '' OR UPPER(TRIM(NEW.receipt_code)) = 'AUTO' THEN
        -- Concurrency-safe advisory transaction lock scoped per event
        IF NEW.event_id IS NOT NULL THEN
            PERFORM pg_advisory_xact_lock(hashtext('receipt_code:' || NEW.event_id::text));
            SELECT name INTO v_event_name FROM events WHERE id = NEW.event_id;
        ELSE
            PERFORM pg_advisory_xact_lock(hashtext('receipt_code:global'));
        END IF;

        -- Extract prefix (first 3 alphanumeric uppercase chars), fallback to 'POS'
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

        -- Use MAX numeric suffix + 1 for this event & prefix (safe against deletions)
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


-- =============================================================================
-- ATOMIC RPC: create_pos_transaction (SECURITY INVOKER)
-- =============================================================================
-- Saves transaction header and all transaction_items inside a single atomic
-- PostgreSQL transaction with idempotency via p_client_tx_id.
-- Uses authoritative revenue-share percentages from the tenants table.
-- =============================================================================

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

    -- Idempotency check (concurrency-safe per client_tx_id)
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

    -- Verify target event exists and is active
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

    -- Validate all cart items and calculate authoritative total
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

    -- Validate cash tendered & change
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

    -- 1. Insert transaction header (trigger assigns sequential receipt_code)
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

    -- 2. Insert all transaction items atomically using authoritative tenant share %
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


-- =============================================================================
-- ROW LEVEL SECURITY (Strict Lockdown: Authenticated CRUD only, Anon via RPC)
-- =============================================================================

ALTER TABLE master_tenants    ENABLE ROW LEVEL SECURITY;
ALTER TABLE events            ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenants           ENABLE ROW LEVEL SECURITY;
ALTER TABLE transactions      ENABLE ROW LEVEL SECURITY;
ALTER TABLE transaction_items ENABLE ROW LEVEL SECURITY;

-- 1. Drop all permissive anon policies (zero direct table access for anon)
DROP POLICY IF EXISTS anon_all_master_tenants ON master_tenants;
DROP POLICY IF EXISTS anon_all_events ON events;
DROP POLICY IF EXISTS anon_all_tenants ON tenants;
DROP POLICY IF EXISTS anon_all_transactions ON transactions;
DROP POLICY IF EXISTS anon_all_transaction_items ON transaction_items;

-- 2. Grant full CRUD exclusively to authenticated users (Staff / Admin)
DROP POLICY IF EXISTS authenticated_all_master_tenants ON master_tenants;
CREATE POLICY authenticated_all_master_tenants ON master_tenants
  FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS authenticated_all_events ON events;
CREATE POLICY authenticated_all_events ON events
  FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS authenticated_all_tenants ON tenants;
CREATE POLICY authenticated_all_tenants ON tenants
  FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS authenticated_all_transactions ON transactions;
CREATE POLICY authenticated_all_transactions ON transactions
  FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS authenticated_all_transaction_items ON transaction_items;
CREATE POLICY authenticated_all_transaction_items ON transaction_items
  FOR ALL TO authenticated USING (true) WITH CHECK (true);


-- =============================================================================
-- REALTIME PUBLICATION
-- =============================================================================

-- Create publication if it doesn't exist yet (Supabase usually pre-creates it)
DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime'
  ) THEN
    CREATE PUBLICATION supabase_realtime;
  END IF;
END $$;

-- Add tables to the publication (idempotent — safe if already added)
DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'master_tenants'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE master_tenants;
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'transactions'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE transactions;
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'transaction_items'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE transaction_items;
  END IF;
END $$;


-- =============================================================================
-- TOKEN-SCOPED RPC: get_tenant_portal_by_token (SECURITY DEFINER)
-- =============================================================================
-- Safely provides tenant portal access to anon without granting table access.
-- Returns ONLY the single tenant matching p_token, its parent event, its items,
-- and aggregated totals. Never exposes other tenants.
-- =============================================================================

CREATE OR REPLACE FUNCTION get_tenant_portal_by_token(p_token uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_tenant      record;
    v_event       record;
    v_tenant_json jsonb;
    v_event_json  jsonb;
    v_items_json  jsonb;
    v_totals_json jsonb;
BEGIN
    -- Look up tenant by access_token
    SELECT
        t.id,
        t.event_id,
        t.name,
        t.category,
        t.booth_number,
        COALESCE(t.share_percent, 10.0) AS share_percent,
        COALESCE(t.venue_share_percent, 10.0) AS venue_share_percent,
        COALESCE(t.organizer_share_percent, 0.0) AS organizer_share_percent,
        t.bank_info,
        t.payout_status,
        t.access_token,
        t.created_at
    INTO v_tenant
    FROM tenants t
    WHERE t.access_token = p_token;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('error', 'Tenant not found');
    END IF;

    -- Look up parent event
    SELECT
        e.id,
        e.name,
        e.venue,
        e.event_dates,
        e.is_active,
        e.created_at
    INTO v_event
    FROM events e
    WHERE e.id = v_tenant.event_id;

    -- Build tenant profile JSON
    v_tenant_json := jsonb_build_object(
        'id',                      v_tenant.id,
        'event_id',                v_tenant.event_id,
        'name',                    v_tenant.name,
        'category',                v_tenant.category,
        'booth_number',            v_tenant.booth_number,
        'share_percent',           v_tenant.share_percent,
        'venue_share_percent',     v_tenant.venue_share_percent,
        'venue_share_pct',         v_tenant.venue_share_percent,
        'organizer_share_percent', v_tenant.organizer_share_percent,
        'eo_share_pct',            v_tenant.organizer_share_percent,
        'bank_info',               v_tenant.bank_info,
        'payout_status',           v_tenant.payout_status,
        'portal_token',            v_tenant.access_token,
        'created_at',              v_tenant.created_at
    );

    -- Build event profile JSON
    v_event_json := jsonb_build_object(
        'id',          v_event.id,
        'name',        v_event.name,
        'venue',       v_event.venue,
        'event_dates', v_event.event_dates,
        'status',      CASE WHEN v_event.is_active THEN 'ACTIVE' ELSE 'INACTIVE' END,
        'is_active',   COALESCE(v_event.is_active, true),
        'created_at',  v_event.created_at
    );

    -- Build items array enriched with transaction metadata, cuts and audit details
    SELECT COALESCE(jsonb_agg(to_jsonb(item_row)), '[]'::jsonb)
    INTO v_items_json
    FROM (
        SELECT
            ti.id,
            ti.item_note,
            ti.gross_amount,
            COALESCE(ti.share_percent, 0) AS share_percent,
            COALESCE(ti.venue_share_percent, 0) AS venue_share_percent,
            COALESCE(ti.organizer_share_percent, 0) AS organizer_share_percent,
            COALESCE(ti.venue_cut, 0) AS venue_cut,
            COALESCE(ti.organizer_cut, 0) AS organizer_cut,
            (COALESCE(ti.venue_cut, 0) + COALESCE(ti.organizer_cut, 0)) AS total_combined_cut,
            ti.tenant_net,
            ti.created_at,
            t.receipt_code,
            t.payment_method,
            t.created_at  AS transaction_created_at,
            t.status       AS transaction_status,
            t.void_reason,
            t.voided_at
        FROM transaction_items ti
        JOIN transactions t ON t.id = ti.transaction_id
        WHERE ti.tenant_id = v_tenant.id
        ORDER BY t.created_at DESC
    ) item_row;

    -- Build totals for completed transactions only
    SELECT jsonb_build_object(
        'total_gross',          COALESCE(SUM(ti.gross_amount), 0),
        'total_venue_cut',      COALESCE(SUM(ti.venue_cut), 0),
        'total_organizer_cut',  COALESCE(SUM(ti.organizer_cut), 0),
        'total_combined_cut',   COALESCE(SUM(COALESCE(ti.venue_cut, 0) + COALESCE(ti.organizer_cut, 0)), 0),
        'total_net',            COALESCE(SUM(ti.tenant_net), 0)
    )
    INTO v_totals_json
    FROM transaction_items ti
    JOIN transactions t ON t.id = ti.transaction_id
    WHERE ti.tenant_id = v_tenant.id
      AND t.status = 'COMPLETED';

    RETURN jsonb_build_object(
        'tenant', v_tenant_json,
        'event',  v_event_json,
        'items',  v_items_json,
        'totals', v_totals_json
    );
END;
$$;

-- Grant EXECUTE permission to anon and authenticated
GRANT EXECUTE ON FUNCTION get_tenant_portal_by_token(uuid) TO anon, authenticated;

-- Backwards-compatible get_tenant_portal_data
CREATE OR REPLACE FUNCTION get_tenant_portal_data(p_token uuid)
RETURNS json
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT get_tenant_portal_by_token(p_token)::json;
$$;

GRANT EXECUTE ON FUNCTION get_tenant_portal_data(uuid) TO anon, authenticated;


-- =============================================================================
-- IDEMPOTENT BACKFILL: Sync existing tenants into master_tenants
-- =============================================================================
-- Automatically copies any existing tenants rows that are not yet in
-- master_tenants (matched case-insensitively by LOWER(TRIM(name))),
-- carrying over name, category, and bank_info.
-- Then links all tenants with null master_tenant_id to their master record.
-- =============================================================================

DO $$
BEGIN
  -- 1. Insert distinct brands from tenants that do not exist yet in master_tenants
  INSERT INTO master_tenants (name, category, bank_info)
  SELECT DISTINCT ON (LOWER(TRIM(t.name)))
    TRIM(t.name) AS name,
    t.category,
    t.bank_info
  FROM tenants t
  WHERE NOT EXISTS (
    SELECT 1
    FROM master_tenants mt
    WHERE LOWER(TRIM(mt.name)) = LOWER(TRIM(t.name))
  )
  ORDER BY LOWER(TRIM(t.name)), t.created_at DESC;

  -- 2. Link any unlinked tenants to their corresponding master_tenants row
  UPDATE tenants t
  SET master_tenant_id = mt.id
  FROM master_tenants mt
  WHERE t.master_tenant_id IS NULL
    AND LOWER(TRIM(t.name)) = LOWER(TRIM(mt.name));
END $$;


-- =============================================================================
-- SERVER-SIDE ADMIN / SUPERVISOR PIN SECURITY (pgcrypto + SECURITY DEFINER)
-- =============================================================================
-- Protected configuration table storing bcrypt-hashed Admin/Supervisor PIN.
-- Direct SELECT/INSERT/UPDATE/DELETE is completely revoked from anon & authenticated.
-- Verification and Void authorization execute exclusively via SECURITY DEFINER RPCs.
-- =============================================================================

CREATE TABLE IF NOT EXISTS app_settings (
    key         text        PRIMARY KEY,
    value_hash  text        NOT NULL,
    updated_at  timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE app_settings ENABLE ROW LEVEL SECURITY;

-- Zero direct table access for public / anon / authenticated roles
DROP POLICY IF EXISTS anon_all_app_settings ON app_settings;
DROP POLICY IF EXISTS authenticated_all_app_settings ON app_settings;
REVOKE ALL ON TABLE app_settings FROM PUBLIC, anon, authenticated;

-- Seed initial default PIN ('000000') ONLY if admin_pin_hash does not exist yet.
-- IMPORTANT: Immediately change the PIN in Supabase SQL Editor for production!
DO $$
BEGIN
    SET LOCAL search_path = public, extensions;
    INSERT INTO app_settings (key, value_hash, updated_at)
    VALUES ('admin_pin_hash', crypt('000000', gen_salt('bf', 10)), now())
    ON CONFLICT (key) DO NOTHING;
END $$;

-- -----------------------------------------------------------------------------
-- RPC: verify_admin_pin(p_pin text) -> boolean
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION verify_admin_pin(p_pin text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_hash text;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Autentikasi staf diperlukan.';
    END IF;

    IF p_pin IS NULL OR TRIM(p_pin) = '' THEN
        RETURN false;
    END IF;

    SELECT value_hash
    INTO v_hash
    FROM app_settings
    WHERE key = 'admin_pin_hash';

    IF NOT FOUND OR v_hash IS NULL THEN
        RETURN false;
    END IF;

    RETURN crypt(p_pin, v_hash) = v_hash;
END;
$$;

REVOKE ALL ON FUNCTION verify_admin_pin(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION verify_admin_pin(text) TO authenticated;

-- -----------------------------------------------------------------------------
-- RPC: void_transaction_with_pin(p_transaction_id uuid, p_pin text, p_reason text)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION void_transaction_with_pin(
    p_transaction_id uuid,
    p_pin            text,
    p_reason         text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_is_valid boolean;
    v_tx       record;
    v_reason   text;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Autentikasi staf diperlukan.';
    END IF;

    IF p_transaction_id IS NULL THEN
        RETURN jsonb_build_object(
            'success', false,
            'code',    'INVALID_INPUT',
            'error',   'ID transaksi tidak valid.'
        );
    END IF;

    v_is_valid := verify_admin_pin(p_pin);
    IF NOT COALESCE(v_is_valid, false) THEN
        RETURN jsonb_build_object(
            'success', false,
            'code',    'INVALID_PIN',
            'error',   'PIN Supervisor / Admin salah!'
        );
    END IF;

    SELECT id, receipt_code, status
    INTO v_tx
    FROM transactions
    WHERE id = p_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'success', false,
            'code',    'NOT_FOUND',
            'error',   'Transaksi tidak ditemukan.'
        );
    END IF;

    IF v_tx.status IN ('VOID', 'VOIDED') THEN
        RETURN jsonb_build_object(
            'success', false,
            'code',    'ALREADY_VOID',
            'error',   'Transaksi ini sudah pernah di-void.'
        );
    END IF;

    v_reason := COALESCE(NULLIF(TRIM(p_reason), ''), 'Voided by supervisor');

    UPDATE transactions
    SET
        status      = 'VOIDED',
        void_reason = v_reason,
        voided_at   = now()
    WHERE id = p_transaction_id;

    RETURN jsonb_build_object(
        'success',      true,
        'id',           v_tx.id,
        'receipt_code', v_tx.receipt_code,
        'status',       'VOIDED',
        'void_reason',  v_reason
    );
END;
$$;

REVOKE ALL ON FUNCTION void_transaction_with_pin(uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION void_transaction_with_pin(uuid, text, text) TO authenticated;


-- =============================================================================
-- TENANT PUBLIC APPLICATIONS & ADMIN CURATION
-- =============================================================================
-- Public applicants submit via SECURITY DEFINER RPC into tenant_applications only.
-- Master directory upsert + lineup tenant insertion occur atomically upon Admin approval.
-- =============================================================================

CREATE TABLE IF NOT EXISTS tenant_applications (
    id                    uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id              uuid        NOT NULL REFERENCES events(id) ON DELETE CASCADE,
    brand_name            text        NOT NULL,
    category              text        NOT NULL,
    instagram             text,
    pic_name              text        NOT NULL,
    whatsapp              text        NOT NULL,
    bank_info             text,
    portfolio_url         text,
    special_needs         text,
    status                text        NOT NULL DEFAULT 'PENDING'
                                      CHECK (status IN ('PENDING', 'APPROVED', 'PAID', 'REJECTED')),
    admin_notes           text,
    assigned_booth_number text,
    master_tenant_id      uuid        REFERENCES master_tenants(id) ON DELETE SET NULL,
    tenant_id             uuid        REFERENCES tenants(id) ON DELETE SET NULL,
    created_at            timestamptz DEFAULT now(),
    reviewed_at           timestamptz
);

CREATE INDEX IF NOT EXISTS idx_tenant_applications_event_status
    ON tenant_applications (event_id, status, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_tenant_applications_event_created
    ON tenant_applications (event_id, created_at DESC);

ALTER TABLE tenant_applications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS anon_all_tenant_applications ON tenant_applications;
REVOKE ALL ON TABLE tenant_applications FROM PUBLIC, anon;

DROP POLICY IF EXISTS authenticated_all_tenant_applications ON tenant_applications;
CREATE POLICY authenticated_all_tenant_applications ON tenant_applications
    FOR ALL TO authenticated USING (true) WITH CHECK (true);

DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'tenant_applications'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE tenant_applications;
  END IF;
END $$;

-- -----------------------------------------------------------------------------
-- RPC 1: get_open_events_for_application() -> public active events list
-- -----------------------------------------------------------------------------
DROP FUNCTION IF EXISTS get_open_events_for_application();
CREATE OR REPLACE FUNCTION get_open_events_for_application()
RETURNS TABLE (
    id                    uuid,
    name                  text,
    event_dates           text,
    venue                 text,
    registration_fee      numeric,
    default_venue_cut_pct numeric,
    default_eo_cut_pct    numeric,
    tnc_text              text
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
    SELECT
        e.id,
        e.name,
        e.event_dates,
        e.venue,
        COALESCE(e.registration_fee, 0) AS registration_fee,
        COALESCE(e.venue_share_percent, 10) AS default_venue_cut_pct,
        COALESCE(e.organizer_share_percent, 0) AS default_eo_cut_pct,
        e.tnc_text
    FROM events e
    WHERE UPPER(COALESCE(e.status, CASE WHEN COALESCE(e.is_active, true) THEN 'ACTIVE' ELSE 'COMPLETED' END)) = 'ACTIVE'
    ORDER BY e.created_at DESC;
$$;

REVOKE ALL ON FUNCTION get_open_events_for_application() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION get_open_events_for_application() TO anon, authenticated;

-- -----------------------------------------------------------------------------
-- RPC 2: submit_tenant_application(...) -> public submission (status PENDING)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION submit_tenant_application(
    p_event_id      uuid,
    p_brand_name    text,
    p_category      text,
    p_instagram     text DEFAULT NULL,
    p_pic_name      text DEFAULT NULL,
    p_whatsapp      text DEFAULT NULL,
    p_bank_info     text DEFAULT NULL,
    p_portfolio_url text DEFAULT NULL,
    p_special_needs text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_event      record;
    v_brand      text;
    v_category   text;
    v_pic        text;
    v_wa         text;
    v_ig         text;
    v_app_id     uuid;
BEGIN
    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'Event wajib dipilih.';
    END IF;

    v_brand    := NULLIF(TRIM(COALESCE(p_brand_name, '')), '');
    v_category := NULLIF(TRIM(COALESCE(p_category, '')), '');
    v_pic      := NULLIF(TRIM(COALESCE(p_pic_name, '')), '');
    v_wa       := NULLIF(TRIM(COALESCE(p_whatsapp, '')), '');
    v_ig       := NULLIF(REGEXP_REPLACE(TRIM(COALESCE(p_instagram, '')), '^@+', ''), '');

    IF v_brand IS NULL THEN
        RAISE EXCEPTION 'Nama brand wajib diisi.';
    END IF;
    IF v_category IS NULL THEN
        RAISE EXCEPTION 'Kategori usaha wajib dipilih.';
    END IF;
    IF v_pic IS NULL THEN
        RAISE EXCEPTION 'Nama PIC wajib diisi.';
    END IF;
    IF v_wa IS NULL THEN
        RAISE EXCEPTION 'Nomor WhatsApp PIC wajib diisi.';
    END IF;

    SELECT id, name, status, is_active
    INTO v_event
    FROM events
    WHERE id = p_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event tidak ditemukan.';
    END IF;

    IF UPPER(COALESCE(v_event.status, CASE WHEN COALESCE(v_event.is_active, true) THEN 'ACTIVE' ELSE 'COMPLETED' END)) <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Pendaftaran untuk event "%" sudah ditutup.', v_event.name;
    END IF;

    -- Prevent accidental duplicate active application for same brand on same event
    IF EXISTS (
        SELECT 1
        FROM tenant_applications
        WHERE event_id = p_event_id
          AND LOWER(TRIM(brand_name)) = LOWER(v_brand)
          AND status IN ('PENDING', 'APPROVED', 'PAID')
    ) THEN
        RAISE EXCEPTION 'Brand "%" sudah terdaftar pada event ini. Hubungi panitia via WhatsApp jika perlu mengubah data.', v_brand;
    END IF;

    INSERT INTO tenant_applications (
        event_id,
        brand_name,
        category,
        instagram,
        pic_name,
        whatsapp,
        bank_info,
        portfolio_url,
        special_needs,
        status
    )
    VALUES (
        p_event_id,
        v_brand,
        v_category,
        v_ig,
        v_pic,
        v_wa,
        NULLIF(TRIM(COALESCE(p_bank_info, '')), ''),
        NULLIF(TRIM(COALESCE(p_portfolio_url, '')), ''),
        NULLIF(TRIM(COALESCE(p_special_needs, '')), ''),
        'PENDING'
    )
    RETURNING id INTO v_app_id;

    RETURN jsonb_build_object(
        'id',         v_app_id,
        'status',     'PENDING',
        'event_name', v_event.name
    );
END;
$$;

REVOKE ALL ON FUNCTION submit_tenant_application(uuid, text, text, text, text, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION submit_tenant_application(uuid, text, text, text, text, text, text, text, text) TO anon, authenticated;

-- -----------------------------------------------------------------------------
-- RPC 3: approve_tenant_application(...) -> atomic curation approval (admin only)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION approve_tenant_application(
    p_application_id uuid,
    p_booth_number   text,
    p_venue_cut_pct  numeric,
    p_eo_cut_pct     numeric,
    p_admin_notes    text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_app            record;
    v_booth          text;
    v_clean_ig       text;
    v_master_id      uuid;
    v_master_bank    text;
    v_contact_info   text;
    v_tenant         record;
    v_total_share    numeric;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Autentikasi staf/admin diperlukan.';
    END IF;

    IF p_application_id IS NULL THEN
        RAISE EXCEPTION 'ID pendaftaran tidak valid.';
    END IF;

    v_booth := NULLIF(TRIM(COALESCE(p_booth_number, '')), '');
    IF v_booth IS NULL THEN
        RAISE EXCEPTION 'Nomor/Kode Booth wajib diisi saat menyetujui pendaftar.';
    END IF;

    IF p_venue_cut_pct IS NULL OR p_eo_cut_pct IS NULL
       OR p_venue_cut_pct < 0 OR p_venue_cut_pct > 100
       OR p_eo_cut_pct < 0 OR p_eo_cut_pct > 100
       OR (p_venue_cut_pct + p_eo_cut_pct) > 100 THEN
        RAISE EXCEPTION 'Persentase bagi hasil tidak valid (masing-masing 0–100%% dan total maksimal 100%%).';
    END IF;

    v_total_share := p_venue_cut_pct + p_eo_cut_pct;

    -- Lock application row for atomic transition
    SELECT *
    INTO v_app
    FROM tenant_applications
    WHERE id = p_application_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Data pendaftaran tidak ditemukan.';
    END IF;

    IF v_app.status <> 'PENDING' THEN
        RAISE EXCEPTION 'Pendaftaran ini sudah diproses dengan status "%".', v_app.status;
    END IF;

    -- Ensure booth number is not already taken in this event
    IF EXISTS (
        SELECT 1
        FROM tenants
        WHERE event_id = v_app.event_id
          AND LOWER(TRIM(COALESCE(booth_number, ''))) = LOWER(v_booth)
    ) THEN
        RAISE EXCEPTION 'Nomor/Kode Booth "%" sudah digunakan oleh booth lain di event ini.', v_booth;
    END IF;

    -- Ensure brand is not already in this event lineup
    IF EXISTS (
        SELECT 1
        FROM tenants
        WHERE event_id = v_app.event_id
          AND LOWER(TRIM(name)) = LOWER(TRIM(v_app.brand_name))
    ) THEN
        RAISE EXCEPTION 'Brand "%" sudah terdaftar di lineup event ini.', v_app.brand_name;
    END IF;

    v_clean_ig := NULLIF(REGEXP_REPLACE(TRIM(COALESCE(v_app.instagram, '')), '^@+', ''), '');

    -- Upsert / match master_tenants by LOWER(TRIM(name)) or LOWER(TRIM(instagram))
    SELECT id, bank_info
    INTO v_master_id, v_master_bank
    FROM master_tenants
    WHERE LOWER(TRIM(name)) = LOWER(TRIM(v_app.brand_name))
       OR (
           v_clean_ig IS NOT NULL
           AND LOWER(REGEXP_REPLACE(TRIM(COALESCE(instagram, '')), '^@+', '')) = LOWER(v_clean_ig)
       )
    ORDER BY
        CASE WHEN LOWER(TRIM(name)) = LOWER(TRIM(v_app.brand_name)) THEN 0 ELSE 1 END,
        created_at ASC
    LIMIT 1;

    v_contact_info := TRIM(BOTH ' • ' FROM CONCAT_WS(' • ',
        NULLIF(TRIM(COALESCE(v_app.pic_name, '')), ''),
        CASE WHEN NULLIF(TRIM(COALESCE(v_app.whatsapp, '')), '') IS NOT NULL THEN 'WA: ' || TRIM(v_app.whatsapp) END,
        CASE WHEN v_clean_ig IS NOT NULL THEN 'IG: @' || v_clean_ig END
    ));

    IF v_master_id IS NULL THEN
        INSERT INTO master_tenants (
            name,
            category,
            instagram,
            pic_name,
            whatsapp,
            bank_info,
            contact_info
        )
        VALUES (
            TRIM(v_app.brand_name),
            TRIM(v_app.category),
            v_clean_ig,
            NULLIF(TRIM(COALESCE(v_app.pic_name, '')), ''),
            NULLIF(TRIM(COALESCE(v_app.whatsapp, '')), ''),
            NULLIF(TRIM(COALESCE(v_app.bank_info, '')), ''),
            NULLIF(v_contact_info, '')
        )
        RETURNING id, bank_info INTO v_master_id, v_master_bank;
    ELSE
        -- Enrich missing contact/bank info on existing master record without overwriting filled fields
        UPDATE master_tenants
        SET
            instagram    = COALESCE(NULLIF(TRIM(instagram), ''), v_clean_ig),
            pic_name     = COALESCE(NULLIF(TRIM(pic_name), ''), NULLIF(TRIM(COALESCE(v_app.pic_name, '')), '')),
            whatsapp     = COALESCE(NULLIF(TRIM(whatsapp), ''), NULLIF(TRIM(COALESCE(v_app.whatsapp, '')), '')),
            bank_info    = COALESCE(NULLIF(TRIM(bank_info), ''), NULLIF(TRIM(COALESCE(v_app.bank_info, '')), '')),
            contact_info = COALESCE(NULLIF(TRIM(contact_info), ''), NULLIF(v_contact_info, ''))
        WHERE id = v_master_id
        RETURNING bank_info INTO v_master_bank;
    END IF;

    -- Insert approved tenant into event lineup (access_token generated automatically)
    INSERT INTO tenants (
        event_id,
        master_tenant_id,
        name,
        category,
        booth_number,
        share_percent,
        venue_share_percent,
        organizer_share_percent,
        bank_info,
        payout_status
    )
    VALUES (
        v_app.event_id,
        v_master_id,
        TRIM(v_app.brand_name),
        TRIM(v_app.category),
        v_booth,
        v_total_share,
        p_venue_cut_pct,
        p_eo_cut_pct,
        COALESCE(NULLIF(TRIM(COALESCE(v_app.bank_info, '')), ''), NULLIF(TRIM(COALESCE(v_master_bank, '')), ''), ''),
        'PENDING'
    )
    RETURNING id, access_token INTO v_tenant;

    -- Mark application APPROVED with linkage
    UPDATE tenant_applications
    SET
        status                = 'APPROVED',
        assigned_booth_number = v_booth,
        master_tenant_id      = v_master_id,
        tenant_id             = v_tenant.id,
        admin_notes           = COALESCE(NULLIF(TRIM(COALESCE(p_admin_notes, '')), ''), admin_notes),
        reviewed_at           = now()
    WHERE id = p_application_id;

    RETURN jsonb_build_object(
        'application_id',   p_application_id,
        'tenant_id',        v_tenant.id,
        'master_tenant_id', v_master_id,
        'portal_token',     v_tenant.access_token,
        'booth_number',     v_booth
    );
END;
$$;

REVOKE ALL ON FUNCTION approve_tenant_application(uuid, text, numeric, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION approve_tenant_application(uuid, text, numeric, numeric, text) TO authenticated;

