REVOKE EXECUTE ON FUNCTION private.guard_special_equipment_evidence_fields() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION private.invalidate_special_equipment_evidence() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION private.prevent_delivery_record_mutation() FROM PUBLIC, anon, authenticated;
