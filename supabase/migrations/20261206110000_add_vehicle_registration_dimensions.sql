-- Ensure the vehicle columns referenced by the registration-verification guard
-- exist in every supported schema baseline before the trigger is exercised.
-- Nullable values remain unknown until explicitly supported by reviewed evidence.
ALTER TABLE public.vehicles
  ADD COLUMN IF NOT EXISTS height_cm numeric,
  ADD COLUMN IF NOT EXISTS width_cm numeric,
  ADD COLUMN IF NOT EXISTS length_cm numeric,
  ADD COLUMN IF NOT EXISTS gross_weight_kg numeric,
  ADD COLUMN IF NOT EXISTS axle_count integer,
  ADD COLUMN IF NOT EXISTS trailer_count integer,
  ADD COLUMN IF NOT EXISTS weight_per_axle_kg numeric;

COMMENT ON COLUMN public.vehicles.height_cm IS
  'Vehicle height in centimetres from reviewed registration evidence; NULL means unknown.';
COMMENT ON COLUMN public.vehicles.width_cm IS
  'Vehicle width in centimetres from reviewed registration evidence; NULL means unknown.';
COMMENT ON COLUMN public.vehicles.length_cm IS
  'Vehicle length in centimetres from reviewed registration evidence; NULL means unknown.';
COMMENT ON COLUMN public.vehicles.gross_weight_kg IS
  'Gross vehicle weight in kilograms from reviewed registration evidence; NULL means unknown.';
COMMENT ON COLUMN public.vehicles.axle_count IS
  'Vehicle axle count from reviewed registration evidence; NULL means unknown.';
COMMENT ON COLUMN public.vehicles.trailer_count IS
  'Trailer count from reviewed registration evidence; NULL means unknown.';
COMMENT ON COLUMN public.vehicles.weight_per_axle_kg IS
  'Permitted or documented axle weight in kilograms; NULL means unknown.';
