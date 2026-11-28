-- Migration: 20261128_anatomy_3d_widgets.sql
-- 3D model boxes on PDF pages (docs/anatomy_3d/PLAN.md, phases 1-2).
--
-- Additive only: two new tables and one new bucket. Nothing existing is altered,
-- so installed app versions (which never query these tables) and the PDF files
-- students already downloaded keep working exactly as before.
-- Phase 4/5 columns (user_pdf_workspaces.widget_states,
-- pdf_lecture_recordings.widget_events) are intentionally NOT added yet.

-- ── Model library ──────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.anatomy_models (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE,                         -- 'humerus-left'
  title jsonb NOT NULL DEFAULT '{}'::jsonb,          -- {"ar": "...", "en": "..."}
  version integer NOT NULL DEFAULT 1 CHECK (version >= 1),
  glb_path text NOT NULL,                            -- object path inside bucket anatomy-models
  size_bytes integer,
  triangles integer,
  meta jsonb NOT NULL DEFAULT '{}'::jsonb,           -- parts, landmarks, axes, bounds
  poster_path text,
  attribution text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now())
);

-- ── Boxes placed on PDF pages ──────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.pdf_3d_widgets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pdf_id uuid NOT NULL REFERENCES public.slides(id) ON DELETE CASCADE,
  station_id uuid NOT NULL REFERENCES public.slide_stations(id) ON DELETE CASCADE,
  page_number integer NOT NULL CHECK (page_number >= 1),
  x double precision NOT NULL,                       -- PDF points, origin top-left
  y double precision NOT NULL,
  w double precision NOT NULL CHECK (w > 0),
  h double precision NOT NULL CHECK (h > 0),
  model_id uuid NOT NULL REFERENCES public.anatomy_models(id) ON DELETE RESTRICT,
  image_url text,                                    -- null = the 2D image is the PDF itself
  default_mode text NOT NULL DEFAULT '2d' CHECK (default_mode IN ('2d', '3d')),
  title jsonb NOT NULL DEFAULT '{}'::jsonb,
  config jsonb NOT NULL DEFAULT '{}'::jsonb,         -- start_view, labels, steps, quiz ...
  sort_order integer NOT NULL DEFAULT 0,
  is_active boolean NOT NULL DEFAULT true,           -- remote kill switch per box
  created_by uuid REFERENCES public.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now())
);

CREATE INDEX IF NOT EXISTS idx_pdf_3d_widgets_pdf_id ON public.pdf_3d_widgets(pdf_id);
CREATE INDEX IF NOT EXISTS idx_pdf_3d_widgets_station_id ON public.pdf_3d_widgets(station_id);
CREATE INDEX IF NOT EXISTS idx_pdf_3d_widgets_model_id ON public.pdf_3d_widgets(model_id);
CREATE INDEX IF NOT EXISTS idx_pdf_3d_widgets_created_by ON public.pdf_3d_widgets(created_by);

-- ── RLS ────────────────────────────────────────────────────────────────────
ALTER TABLE public.anatomy_models ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pdf_3d_widgets ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Authenticated read anatomy models" ON public.anatomy_models;
CREATE POLICY "Authenticated read anatomy models"
  ON public.anatomy_models FOR SELECT TO authenticated
  USING (true);

DROP POLICY IF EXISTS "Managers insert anatomy models" ON public.anatomy_models;
CREATE POLICY "Managers insert anatomy models"
  ON public.anatomy_models FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE users.id = (SELECT auth.uid())
        AND lower(trim(users.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );

DROP POLICY IF EXISTS "Managers update anatomy models" ON public.anatomy_models;
CREATE POLICY "Managers update anatomy models"
  ON public.anatomy_models FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE users.id = (SELECT auth.uid())
        AND lower(trim(users.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE users.id = (SELECT auth.uid())
        AND lower(trim(users.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );

DROP POLICY IF EXISTS "Managers delete anatomy models" ON public.anatomy_models;
CREATE POLICY "Managers delete anatomy models"
  ON public.anatomy_models FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE users.id = (SELECT auth.uid())
        AND lower(trim(users.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );

DROP POLICY IF EXISTS "Authenticated read pdf 3d widgets" ON public.pdf_3d_widgets;
CREATE POLICY "Authenticated read pdf 3d widgets"
  ON public.pdf_3d_widgets FOR SELECT TO authenticated
  USING (true);

DROP POLICY IF EXISTS "Managers insert pdf 3d widgets" ON public.pdf_3d_widgets;
CREATE POLICY "Managers insert pdf 3d widgets"
  ON public.pdf_3d_widgets FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE users.id = (SELECT auth.uid())
        AND lower(trim(users.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );

DROP POLICY IF EXISTS "Managers update pdf 3d widgets" ON public.pdf_3d_widgets;
CREATE POLICY "Managers update pdf 3d widgets"
  ON public.pdf_3d_widgets FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE users.id = (SELECT auth.uid())
        AND lower(trim(users.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE users.id = (SELECT auth.uid())
        AND lower(trim(users.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );

DROP POLICY IF EXISTS "Managers delete pdf 3d widgets" ON public.pdf_3d_widgets;
CREATE POLICY "Managers delete pdf 3d widgets"
  ON public.pdf_3d_widgets FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.users
      WHERE users.id = (SELECT auth.uid())
        AND lower(trim(users.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );

DROP TRIGGER IF EXISTS set_anatomy_models_updated_at ON public.anatomy_models;
CREATE TRIGGER set_anatomy_models_updated_at
  BEFORE UPDATE ON public.anatomy_models
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS set_pdf_3d_widgets_updated_at ON public.pdf_3d_widgets;
CREATE TRIGGER set_pdf_3d_widgets_updated_at
  BEFORE UPDATE ON public.pdf_3d_widgets
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── Storage: public-read bucket for GLB files ──────────────────────────────
-- Public read is required anyway by CC BY-SA 4.0 (no DRM on model files).
-- Paths are immutable: anatomy-models/<slug>/v<version>/model.glb
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('anatomy-models', 'anatomy-models', true, 15728640,
        ARRAY['model/gltf-binary', 'application/octet-stream', 'image/webp', 'image/png', 'image/jpeg'])
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "Managers insert anatomy-models" ON storage.objects;
CREATE POLICY "Managers insert anatomy-models"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'anatomy-models' AND EXISTS (
      SELECT 1 FROM public.users u
      WHERE u.id = (SELECT auth.uid())
        AND lower(trim(u.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );

DROP POLICY IF EXISTS "Managers update anatomy-models" ON storage.objects;
CREATE POLICY "Managers update anatomy-models"
  ON storage.objects FOR UPDATE TO authenticated
  USING (
    bucket_id = 'anatomy-models' AND EXISTS (
      SELECT 1 FROM public.users u
      WHERE u.id = (SELECT auth.uid())
        AND lower(trim(u.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );

DROP POLICY IF EXISTS "Managers delete anatomy-models" ON storage.objects;
CREATE POLICY "Managers delete anatomy-models"
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'anatomy-models' AND EXISTS (
      SELECT 1 FROM public.users u
      WHERE u.id = (SELECT auth.uid())
        AND lower(trim(u.role::text)) = ANY (ARRAY['admin', 'owner', 'manager'])
    )
  );
