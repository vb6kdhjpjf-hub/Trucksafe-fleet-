-- Supporting indexes for the composite foreign keys on daily_work_plans.
-- These cover all rows; the existing partial unique indexes cover active plans only.
CREATE INDEX IF NOT EXISTS daily_work_plans_fleet_driver_fk_idx
  ON public.daily_work_plans (fleet_id, driver_id);

CREATE INDEX IF NOT EXISTS daily_work_plans_fleet_vehicle_fk_idx
  ON public.daily_work_plans (fleet_id, vehicle_id);
