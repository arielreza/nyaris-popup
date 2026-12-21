-- =============================================================================
-- Migration 002: Tahap 2 — Hardening Keamanan & PIN Server-Side (P0–P1)
-- =============================================================================
-- Aman dijalankan di SQL Editor Supabase produksi (idempotent, tanpa menghapus data).
-- Mencakup:
--   1. Mengaktifkan ekstensi pgcrypto
--   2. Tabel terproteksi app_settings (RLS aktif, 0 akses untuk anon/authenticated)
--   3. Seed hash bcrypt PIN Admin awal (ganti '000000' sebelum Run atau via UPDATE setelahnya)
--   4. RPC SECURITY DEFINER: verify_admin_pin(p_pin text)
--   5. RPC SECURITY DEFINER: void_transaction_with_pin(p_transaction_id uuid, p_pin text, p_reason text)
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Pastikan ekstensi pgcrypto aktif
-- -----------------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS "pgcrypto";


-- -----------------------------------------------------------------------------
-- 2. Tabel konfigurasi keamanan terproteksi (app_settings)
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS app_settings (
    key         text        PRIMARY KEY,
    value_hash  text        NOT NULL,
    updated_at  timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE app_settings ENABLE ROW LEVEL SECURITY;

-- Pastikan tidak ada akses langsung dari publik, anon, maupun authenticated
DROP POLICY IF EXISTS anon_all_app_settings ON app_settings;
DROP POLICY IF EXISTS authenticated_all_app_settings ON app_settings;
REVOKE ALL ON TABLE app_settings FROM PUBLIC, anon, authenticated;


-- -----------------------------------------------------------------------------
-- 3. Seed hash PIN Admin (bcrypt) jika belum ada
--    PENTING: Ganti '000000' di bawah ini dengan PIN 6-digit produksi Anda
--    sebelum menekan tombol Run, atau perbarui via query UPDATE setelah migrasi.
-- -----------------------------------------------------------------------------
DO $$
BEGIN
    SET LOCAL search_path = public, extensions;
    INSERT INTO app_settings (key, value_hash, updated_at)
    VALUES ('admin_pin_hash', crypt('000000', gen_salt('bf', 10)), now())
    ON CONFLICT (key) DO NOTHING;
END $$;


-- -----------------------------------------------------------------------------
-- 4. RPC SECURITY DEFINER: verify_admin_pin(p_pin text)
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
-- 5. RPC SECURITY DEFINER: void_transaction_with_pin(p_transaction_id, p_pin, p_reason)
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

COMMIT;
