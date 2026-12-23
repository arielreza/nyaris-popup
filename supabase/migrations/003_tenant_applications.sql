-- =============================================================================
-- Migration 003: Modul Pendaftaran Tenant Publik & Kurasi Admin
-- =============================================================================
-- Aman dijalankan di SQL Editor Supabase produksi (idempotent, tanpa menghapus data).
-- Mencakup:
--   1. Tabel tenant_applications + index + RLS + Realtime publication
--   2. RPC get_open_events_for_application() (anon & authenticated)
--   3. RPC submit_tenant_application(...) (anon & authenticated)
--   4. RPC approve_tenant_application(...) (authenticated only, atomik)
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Tabel tenant_applications
-- -----------------------------------------------------------------------------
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

-- RLS: Zero direct access for anon; full CRUD for authenticated staff/admin
ALTER TABLE tenant_applications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS anon_all_tenant_applications ON tenant_applications;
REVOKE ALL ON TABLE tenant_applications FROM PUBLIC, anon;

DROP POLICY IF EXISTS authenticated_all_tenant_applications ON tenant_applications;
CREATE POLICY authenticated_all_tenant_applications ON tenant_applications
    FOR ALL TO authenticated USING (true) WITH CHECK (true);

-- Realtime publication (idempotent)
DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'tenant_applications'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE tenant_applications;
  END IF;
END $$;


-- -----------------------------------------------------------------------------
-- 2. RPC: get_open_events_for_application()
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION get_open_events_for_application()
RETURNS TABLE (
    id          uuid,
    name        text,
    event_dates text,
    venue       text
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
    SELECT e.id, e.name, e.event_dates, e.venue
    FROM events e
    WHERE UPPER(COALESCE(e.status, CASE WHEN COALESCE(e.is_active, true) THEN 'ACTIVE' ELSE 'COMPLETED' END)) = 'ACTIVE'
    ORDER BY e.created_at DESC;
$$;

REVOKE ALL ON FUNCTION get_open_events_for_application() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION get_open_events_for_application() TO anon, authenticated;


-- -----------------------------------------------------------------------------
-- 3. RPC: submit_tenant_application(...)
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
-- 4. RPC: approve_tenant_application(...) — Atomic Curation Approval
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

    IF EXISTS (
        SELECT 1
        FROM tenants
        WHERE event_id = v_app.event_id
          AND LOWER(TRIM(COALESCE(booth_number, ''))) = LOWER(v_booth)
    ) THEN
        RAISE EXCEPTION 'Nomor/Kode Booth "%" sudah digunakan oleh booth lain di event ini.', v_booth;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM tenants
        WHERE event_id = v_app.event_id
          AND LOWER(TRIM(name)) = LOWER(TRIM(v_app.brand_name))
    ) THEN
        RAISE EXCEPTION 'Brand "%" sudah terdaftar di lineup event ini.', v_app.brand_name;
    END IF;

    v_clean_ig := NULLIF(REGEXP_REPLACE(TRIM(COALESCE(v_app.instagram, '')), '^@+', ''), '');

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

COMMIT;
