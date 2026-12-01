-- 3D track of a recorded PDF lecture (viewer v4 / app build with 3D sync).
-- Additive only: a NEW table. pdf_lecture_recordings, slides and
-- user_pdf_workspaces are not touched, so older app builds are unaffected
-- (they never read this table).
--
-- events: [{t: ms since the lecture start, k: kind, v: value}, ...]
--   k = open {w: widget id, m: inline|floating} | close | mode
--       cam [px,py,pz,tx,ty,tz,fov] | step n | sel landmark id
--       layer {id, visible?, opacity?} | cmd {...viewer command}
--       paint {stroke} | erase [stroke ids]

create table if not exists public.pdf_3d_lecture_tracks (
  id uuid primary key default gen_random_uuid(),
  recording_id uuid not null references public.pdf_lecture_recordings(id) on delete cascade,
  pdf_id text not null,
  events jsonb not null default '[]'::jsonb,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create unique index if not exists pdf_3d_lecture_tracks_recording_idx
  on public.pdf_3d_lecture_tracks (recording_id);

alter table public.pdf_3d_lecture_tracks enable row level security;

-- Whoever can see the lecture recording can read its 3D track (the
-- subquery runs under the recordings table's own RLS).
create policy "3d tracks readable with their recording"
  on public.pdf_3d_lecture_tracks for select
  using (exists (select 1 from public.pdf_lecture_recordings r where r.id = recording_id));

-- Only the lecturer who saved the recording adds / removes its 3D track.
create policy "3d tracks inserted by the recording owner"
  on public.pdf_3d_lecture_tracks for insert
  with check (exists (select 1 from public.pdf_lecture_recordings r
                      where r.id = recording_id and r.created_by = auth.uid()));

create policy "3d tracks deleted by the recording owner"
  on public.pdf_3d_lecture_tracks for delete
  using (exists (select 1 from public.pdf_lecture_recordings r
                 where r.id = recording_id and r.created_by = auth.uid()));
