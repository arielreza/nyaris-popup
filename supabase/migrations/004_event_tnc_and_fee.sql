-- =============================================================================
-- Migration 004: Transparansi Biaya Registrasi, Skema Bagi Hasil & TnC Event
-- =============================================================================
-- Aman dijalankan di SQL Editor Supabase produksi (idempotent, tanpa menghapus data).
-- Mencakup:
--   1. Tambah kolom registration_fee (numeric NOT NULL DEFAULT 0, CHECK >= 0) & tnc_text (text) pada events
--   2. Perbarui RPC publik get_open_events_for_application() agar ikut mengembalikan
--      registration_fee, default_venue_cut_pct, default_eo_cut_pct, dan tnc_text
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Kolom baru pada tabel events
-- -----------------------------------------------------------------------------
ALTER TABLE events ADD COLUMN IF NOT EXISTS registration_fee numeric NOT NULL DEFAULT 0;
ALTER TABLE events ADD COLUMN IF NOT EXISTS tnc_text text;

DO $$ BEGIN
  ALTER TABLE events DROP CONSTRAINT IF EXISTS events_registration_fee_check;
  ALTER TABLE events ADD CONSTRAINT events_registration_fee_check CHECK (registration_fee >= 0);
END $$;


-- -----------------------------------------------------------------------------
-- 2. Perbarui RPC publik get_open_events_for_application()
--    (DROP terlebih dahulu karena tipe kolom RETURNS TABLE bertambah)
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

COMMIT;
