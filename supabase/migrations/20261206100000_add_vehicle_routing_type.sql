-- Keep the reviewed vehicle-routing profile aligned with the registration invalidation trigger.
-- Nullable means the vehicle type is unknown until it is explicitly supported by reviewed evidence.
ALTER TABLE public.vehicles
  ADD COLUMN IF NOT EXISTS routing_vehicle_type text;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.vehicles'::regclass
      AND conname = 'vehicles_routing_vehicle_type_check'
  ) THEN
    ALTER TABLE public.vehicles
      ADD CONSTRAINT vehicles_routing_vehicle_type_check
      CHECK (
        routing_vehicle_type IS NULL
        OR routing_vehicle_type IN ('StraightTruck', 'Tractor')
      );
  END IF;
END;
$$;

COMMENT ON COLUMN public.vehicles.routing_vehicle_type IS
  'Registration-reviewed routing class. NULL means unknown; only explicitly supported classes are accepted for truck routing.';
