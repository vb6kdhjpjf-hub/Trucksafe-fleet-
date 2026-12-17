# ArcGIS bridge/roadblock service inspection — 2026-12-14

Service: https://services3.arcgis.com/PcGFyTym9yKZBRgz/ArcGIS/rest/services/gsharim_blocks/FeatureServer

## Observed metadata
- Service description: detours and roadblocks for out-of-service bridges.
- Layers include roadblocks (0), detours (1), bridges (2), and multiple detour drawing/variant layers.
- Bridge layer (2) is a polyline FeatureLayer; extent in Israel Transverse Mercator:
  X 176227.65–183923.66, Y 660357.19–671620.48.
- Bridge layer fields surfaced in ArcGIS metadata: OBJECTID, STREET_NAM, gesher_id, shem, ktovet, sug, tipul_hasima, Shape__Length. No numeric clearance, legal gross-weight limit, axle-load limit, truck-class, validity-period or source-update field appears in this exposed field list.
- Service maxRecordCount is 1000; query formats JSON/GeoJSON/PBF.
- A compact regional extent (roughly 7.7 km × 11.3 km in the stated projected coordinate system) and the bridge-outage/detour description mean this is not a national truck restrictions database. Treat as an optional localized bridge-outage/detour feed only, pending owner, geography, currency, licensing and operational verification.
- No ingestion has been performed.

## Source references
- Service directory: https://services3.arcgis.com/PcGFyTym9yKZBRgz/ArcGIS/rest/services/gsharim_blocks/FeatureServer
- Layers metadata: https://services3.arcgis.com/PcGFyTym9yKZBRgz/ArcGIS/rest/services/gsharim_blocks/FeatureServer/layers
- Bridge layer metadata: https://services3.arcgis.com/PcGFyTym9yKZBRgz/ArcGIS/rest/services/gsharim_blocks/FeatureServer/2

## Decision
Do not use this feed to infer a road is safe/available for a truck. It lacks the key dimensional/weight restrictions in the inspected fields and appears localized. If approved for use after contact, ingest only as an attributed event source with explicit geographic coverage and freshness/expiry, and present it as supplemental roadwork/bridge-closure information.
