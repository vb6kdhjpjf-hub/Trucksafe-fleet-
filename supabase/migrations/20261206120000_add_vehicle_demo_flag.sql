-- The registration completeness verifier distinguishes synthetic/demo vehicles
-- from real fleet vehicles. Keep the default false for existing and newly created
-- real vehicles; callers must explicitly mark demo fixtures as true.
ALTER TABLE public.vehicles
  ADD COLUMN IF NOT EXISTS is_demo boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN public.vehicles.is_demo IS
  'True only for synthetic/demo vehicles; demo vehicles cannot pass registration verification.';
