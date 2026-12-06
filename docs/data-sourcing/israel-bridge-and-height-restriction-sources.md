# Israel Bridge and Height-Restriction Data Sources

Status: source discovery / acquisition plan  
Last reviewed: 2026-11-12  
Safety rule: **none of the sources listed here is currently approved as a verified, routing-blocking restriction feed.**

## 1. What we know

### Ministry of Transport – road-safety infrastructure layer specification
- Official page: https://www.gov.il/he/pages/30_12_2025
- Published 2025-12-30.
- The Ministry describes a coordinated geospatial information catalogue across government companies and local authorities. It specifically identifies a comprehensive bridge inventory as important for route planning, inspection/maintenance, and engineering risk assessment.
- Interpretation: this is evidence that an authoritative bridge-inventory initiative/specification exists. It is **not, by itself, a live downloadable bridge-height/restriction dataset**, and must not be treated as one.

### Netivei Israel (National Roads Company) – infrastructure inventory
- Research/open-data information page: https://istrc.net.technion.ac.il/open-data/
- The page says Netivei Israel can provide infrastructure information for interurban roads, including company inventory such as roads and bridges, and information related to cargo movements / abnormal loads.
- Contact published on that page: MeyJ@iroads.co.il.
- Interpretation: this is the strongest acquisition lead for a national-road bridge inventory and potential heavy/abnormal-load constraints. Access, coverage, fields, freshness, licence, and operational suitability still need written confirmation.

### Ministry of Transport – road tunnels GIS dataset
- Official dataset: https://data.gov.il/he/datasets/ministry_of_transport/tunnels
- Publisher: Ministry of Transport; the dataset is tagged as national road-tunnel GIS.
- The catalogue page lists files updated on 1 June 2026. However, the linked metadata record identifies the layer as created on 1 November 2022, last updated on 15 November 2022, temporal coverage 2022, and update frequency “variable”; contact is Hazav at `geo@mot.gov.il`.
- The currently documented layer describes road tunnels, not truck restrictions. The reviewed metadata does not establish measured vertical clearance, signed height limit, weight/axle limits, lane/direction applicability, operating time windows, current validity, or a live closure/change feed.
- Interpretation: useful nationwide candidate-asset discovery and a strong lead for identifying tunnel records whose restriction evidence should be requested. The catalogue's June 2026 file date does not resolve the older metadata's temporal coverage; this discrepancy must be clarified with Hazav before relying on freshness. A tunnel feature or missing feature never proves a safe passage.
- Registry key: `mot-road-tunnels-gis`; `candidateOnly: true`; `routingEligible: false`.

### Ministry of Transport – height-obstacle guidelines, second edition (April 2026)
- Official PDF: https://www.gov.il/BlobFolder/policy/traffic_height_obstacle/he/Guidelines-for-height-obstacles-2026.pdf
- This is a technical standard/guideline, not a national inventory.
- It distinguishes measured vertical clearance from the clearance displayed on signs. It describes measurement and safety-margin requirements and requires periodic review, particularly after paving works.
- The application's current verification policy requires source-backed measurement evidence before a height restriction can be marked verified.

### Israel Railways grade-separation dataset
- Official dataset: https://data.gov.il/he/datasets/ministry_of_transport/levelseparation
- The catalogue currently exposes a CSV with 618 records, last updated 30 June 2024. The visible fields include rail/grade-separation name, X/Y coordinates, road, hectometer/chainage, location/description, whether rail passes over, status, year-month, maintenance body, and traffic-authority code/type.
- The published schema does not include measured or posted clearance, truck weight/axle limits, width/length limits, lane/direction-specific restrictions, or restriction time windows. This is a rail/road grade-separation subset, not a comprehensive inventory of every road bridge in Israel.
- The catalogue lists `GOLDO@MOT.GOV.IL` as its contact mailbox. The update date is old relative to this review, so the current status and any newer version must be confirmed.
- Permitted use: candidate discovery only. It cannot establish a height restriction or a safe/unsafe truck passage; absence of a record does not prove no bridge or restriction exists.

### Ministry of Transport — delegated road-signing authority datasets
- Official road-authority segment dataset: https://data.gov.il/he/datasets/ministry_of_transport/roadauthority. Its description says it maps road segments where the traffic-signing authority was delegated to a body other than the municipality. The publisher is the Ministry of Transport; the page lists `pinusi@mot.gov.il` as its contact mailbox and shows a dataset update date of 22 July 2026.
- Official local traffic-authority directory: https://data.gov.il/he/datasets/ministry_of_transport/traffic_authority. It lists authority names and stable codes (for example, Netivei Israel, Cross-Israel, Ayalon Highways, Israel Railways and others); the currently indexed CSV page shows an update date of 28 February 2023.
- Interpretation: these are useful **responsibility-discovery / routing-of-enquiry** sources. They can help identify which body may own or control signage for a road segment. They do not contain a current inventory of truck height, weight, width, time-window or closure restrictions, and do not prove the current operational restriction state. The older authority directory also needs freshness confirmation before relying on it for current contacts.
- Acquisition follow-up: use the authority-segment dataset and directory to build a candidate road-owner contact matrix, then request the actual restriction register, source documents, change feed and commercial-use permission from each responsible authority. Do not treat delegated signage authority as proof of asset ownership or measurement responsibility.


### Ministry of Transport – Hazav transport-planning GIS portal
- Portal: https://geo.mot.gov.il/
- The Ministry describes Hazav as a spatial portal aggregating transport-planning information from infrastructure companies, government bodies, local authorities and other publishers. The portal states that layer update frequency varies and that displayed information must not be treated as binding legal or authoritative information. Contact for portal corrections: geo@mot.gov.il.
- Interpretation: use it to discover candidate layers and their individual publishers/metadata. Do not treat the portal itself as an authoritative truck-restriction feed. Every layer needs its own owner, source document, update date, spatial coverage, data dictionary and commercial-use licence review. A missing feature is not evidence that a road is unrestricted.
- Registry key: `mot-geospatial-transport-planning-portal`; `candidateOnly: true`; `routingEligible: false`.

### ArcGIS Feature Service – roadblocks and detours for out-of-service bridges
- Service: https://services3.arcgis.com/PcGFyTym9yKZBRgz/ArcGIS/rest/services/gsharim_blocks/FeatureServer
- Service description: "detours and roadblocks for out_of_service bridges"; it exposes layers for bridge roadblocks, detours, and bridges. The service metadata reports a maximum record count of 1,000 and an Israel Transverse Mercator coordinate reference system.
- The roadblock layer metadata exposes bridge code and bridge ID fields. The inspected layer does not expose measured vertical clearance, gross/axle weight limits, time windows, current validity, road direction/lane, a clear publisher/copyright statement, or a documented update cadence.
- Its full spatial extent is a small regional footprint, not nationwide coverage. Do not infer any road is clear outside the mapped footprint or because no feature is returned.
- Interpretation: candidate-only evidence for discovering selected out-of-service bridges and possible detours. The source owner, authoritative status, freshness, licence, completeness, road-network matching, and operational update process remain unconfirmed. It must not be imported as a verified restriction feed or used to approve routes.
- Registry key: `regional-out-of-service-bridge-roadblocks-arcgis`; `routingEligible: false`.

### Local authority GIS layers
- Example: Tel Aviv municipal bridge layer: https://gisn.tel-aviv.gov.il/ArcGIS/rest/services/IView2/MapServer/550
- It identifies bridge features and type within the municipal GIS.
- Permitted use: local candidate discovery only unless the authority supplies current, authoritative clearance/restriction records and a clear update process. A bridge geometry alone is not a restriction.

### OpenStreetMap – community truck-restriction tags (lead only)
- Project: https://www.openstreetmap.org/
- The OpenStreetMap tagging documentation describes `maxheight` as a vehicle height limit and distinguishes it from `maxheight:physical`, which describes a physical height limit. It also documents direction-specific tags such as `maxheight:forward` and `maxheight:backward`, and recommends attaching a bridge clearance limit to the road segment passing beneath the bridge.
- The documentation explicitly warns that a missing `maxheight` tag may mean either that no restriction exists or that nobody has mapped it. Therefore, absence of a tag must never be interpreted as a verified-clear road.
- OpenStreetMap is community-maintained, not a government or road-owner restriction register. Tags can be incomplete, incorrectly valued, stale, or associated with the wrong segment/direction/lane. A mapped value is not a signed measurement record or proof of current legal applicability.
- Licensing: any use must be reviewed against the Open Database License (ODbL), attribution and share-alike obligations before ingestion or commercial display.
- Permitted use: candidate lead for human verification only; not a verified restriction feed, not proof of nationwide coverage, and never a basis to approve a route.
- Registry key: `openstreetmap-community-truck-restrictions`; `candidateOnly: true`; `routingEligible: false`.

## 2. Data acceptance hierarchy

1. **Verified restriction:** current written record from the road owner / competent traffic authority, or a signed measurement record from a qualified responsible body, with exact location/direction/lane, restriction value, effective date, and a retrievable HTTPS source document.
2. **Candidate asset:** official bridge/grade-separation inventory with geometry and owner, but no verified restriction measurement. Keep as `unverified`; never block/permit a route based on it.
3. **Community / third-party observation:** useful only as a lead for human review. Never elevate automatically to verified.
4. **Missing, conflicting, stale, or ambiguous data:** fail closed for the affected safety decision; show a warning / require manual confirmation rather than assuming the road is suitable.

## 3. Required fields before a bridge record can affect routing

- Stable source record ID and source organisation.
- Road owner / responsible authority and contact or maintenance body.
- Road number/name, direction, carriageway, lane(s), and precise point/segment geometry.
- Restriction type and value (height, weight, width, length, time window, closure).
- For height: measured vertical clearance per relevant lane, posted clearance, measurement date, accuracy, method, exact measurement location, and signed/official measurement document.
- Effective-from / effective-until or explicit current-validity statement.
- Source publication/update date, retrieval date, licence/usage terms, and a source URL.
- A documented update cadence and a way to detect withdrawn or superseded records.

## 4. Acquisition request to Netivei Israel

Request, without assuming public availability:
- Current bridge and underpass inventory for roads under its responsibility, including stable IDs, coordinates/geometry, road/direction/lane references, and asset owner.
- All current height, weight, width, length, time-window and closure restrictions relevant to heavy vehicles.
- For height restrictions, measured clearance per lane, posted sign value, measurement date/accuracy/method, and official measurement/inspection documents.
- Data dictionary, coverage boundaries, update frequency, change/deprecation feed, licence, and permission for use in a commercial navigation product.
- Whether records include temporary works, maintenance closures, and emergency restrictions, and how real-time updates are distributed.
- A named data steward / operational contact for corrections and urgent withdrawals.

## 5. Import and release gates

- Do not scrape or bulk-import an unverified source into the production restriction table.
- First load candidate data into a separate review/staging process (not yet implemented); preserve source IDs and original payloads.
- Deduplicate only with traceable rules; never merge conflicting measurements silently.
- Every candidate remains `unverified`. A human reviewer must inspect the source document and geometry.
- A height record can be marked `verified` only when the current database constraints and the Ministry measurement evidence requirements are satisfied.
- Revalidate records when the source changes, the source expires, the road owner withdraws it, or roadworks may have changed the clearance.
- Keep the active routing engine disabled until authoritative coverage, freshness, terms of use, and end-to-end route enforcement have been independently validated.

## 6. Current implementation boundary

The existing `road_restrictions` review workflow and database guard enforce evidence for verified height records. This document is a source-acquisition plan only: it does not add database tables, import records, change routing behavior, enable PTV, or deploy to Production.

## 7. Supplier response evaluation checklist

Do not treat a positive reply or a sample file as proof of nationwide operational coverage. Before accepting a provider, record evidence for every item below:

| Gate | Evidence required | Pass condition |
| --- | --- | --- |
| Authority | Data-owner identity and responsibility map | Each record is attributable to the competent road owner / authority |
| Geographic coverage | Coverage map, road classes, excluded areas and known gaps | Coverage is explicit; gaps are not silently treated as clear roads |
| Truck constraints | Data dictionary and sample records | Height, gross/axle weight, dimensions, time windows and closures are separately represented where applicable |
| Measurement quality | Measurement method, date, accuracy, lane/direction and signed evidence | Height values can be traced to a current official measurement |
| Temporal validity | Effective dates, expiry, supersession and emergency update behavior | Expired or withdrawn records cannot remain active |
| Update mechanism | API/change feed/file delivery, cadence, outage notice and last-updated metadata | Changes and withdrawals can be detected within an agreed operational window |
| Licensing | Written commercial-use, storage, transformation and display permission | Product use is expressly permitted, including derived route decisions |
| Reliability | SLA, support contact, incident process and correction channel | Operational ownership and escalation are documented |
| Independent validation | Field/authority spot checks and route-level test cases | False negatives and stale-data behavior meet an approved safety threshold |

### Mandatory pilot before national activation

1. Obtain a written data agreement and a representative sample covering urban, interurban, municipal and national-road authorities.
2. Build a staging-only importer that preserves the raw source payload, source ID, retrieval timestamp, source version and checksum.
3. Validate geometry, coordinate reference system, lane/direction association, units, time zones, effective intervals and duplicate/conflict handling.
4. Compare a statistically justified sample against current official signs, signed measurements and road-owner records. Record false negatives separately; do not average them away.
5. Test closures and restrictions that begin/end during a trip, including Israel-local midnight, daylight-saving transitions and last-minute withdrawals.
6. Run shadow evaluations against candidate routes without displaying them as approved navigation. Log disagreements and obtain human review.
7. Require written sign-off from the data owner, product safety reviewer and operational owner before changing any production feature flag.

**Automatic rejection conditions:** unclear commercial licence; unknown measurement date; no stable source ID; missing lane/direction where it affects applicability; stale or non-withdrawable records; unexplained coverage gaps; or any inability to distinguish “no restriction known” from “road verified clear”.

Until every mandatory gate is passed, the data source remains candidate-only and nationwide truck routing remains disabled.

## 8. Source assessment report (evidence completeness only)

The pure helper `lib/restriction-source-assessment.mjs` evaluates whether a candidate's review dossier contains references for each gate in the supplier checklist. It reports each dimension as `missing`, `partial`, or `evidenced`; omitted dimensions are always `missing`. It does not fetch, inspect, authenticate, or validate the truth of referenced documents.

The report covers authority, geographic coverage, truck constraints, measurement quality, temporal validity, update mechanism, licensing, reliability, and independent validation. A complete dossier means only that a reviewer has supplied a reference for every dimension. It is **not** source approval, proof of nationwide coverage, or permission to route.

The helper always returns `approved_for_routing: false`. A human safety review, source-owner confirmation, pilot validation, licensing review, and explicit release approval remain separate mandatory gates. The helper is not connected to the route API, database, ingestion process, or production feature flags.

Tests use synthetic references only and are included in `npm run test:ptv`.


## 9. Axle-load enforcement boundary

The saved vehicle profile contains an axle count and a declared `weight_per_axle_kg` value, and the HERE request forwards those values to the provider. This is not a measured or live per-axle load distribution. The current internal restriction evaluator compares gross/current vehicle weight with gross-weight limits; it does not calculate load on each axle or axle group, and it does not approve axle-specific limits.

Accordingly:
- An axle-specific restriction type (for example, `axle_weight`) is currently unsupported and must remain unresolved / blocked by the evaluator's fail-closed behavior.
- Do not derive per-axle load by dividing gross weight by axle count; real load distribution depends on vehicle geometry, axle spacing, cargo placement, trailer configuration and coupling loads.
- Before supporting axle-specific routing, add verified registration/configuration fields for axle groups and spacing, a trustworthy way to establish the actual loaded axle/group weights, unit and limit validation, and provider semantics tests. The route decision must independently compare every applicable axle/group limit.
- Until then, do not describe a route as axle-safe or claim axle-specific compliance.


## 10. Actual axle load versus registered axle limit

HERE Routing API v8 defines `vehicle[weightPerAxle]` as the actual total load on an axle, including payload. A registration maximum or generic permitted axle limit is not an actual loaded axle measurement. TruckSafe therefore keeps any saved registration axle limit separate from the trip-specific measured load. The routing form must collect the actual load on the heaviest axle for the current trip, based on a recent weighbridge / axle-scale measurement, and send that trip value to HERE. It must not infer axle load by dividing total vehicle weight by axle count. The app does not have a sensor connection and cannot independently verify the measurement; the driver/operator remains responsible for entering a reliable current measurement. If the actual axle load is unavailable, routing must be rejected rather than sending the registered limit as if it were actual load.


## 11. Ministry GIS layer catalogue and specification guidance (reviewed 12 November 2026)

The Ministry's GIS catalogue and its layer-specification guidance were listed as updated on 11 November 2026. The catalogue is a discovery and standardisation aid, not evidence that a complete bridge-clearance or truck-restriction layer is already available. The Ministry's own Hazav portal says source layers come from multiple organisations, update at varying frequencies, and are not legally binding.

For every discovered layer, record and independently validate the actual data publisher, geographic coverage, dataset-level update date (not merely the catalogue page date), field definitions, measurement method and accuracy, direction/lane semantics, temporal validity, update cadence, and licence / commercial-use permissions. Until those checks are complete, catalogue entries remain discovery-only and must never approve a route.

The Ministry's 2025 road-safety infrastructure specification explicitly describes a comprehensive bridge geographic database as a critical information need and describes the ongoing work to collect and standardise information from multiple infrastructure companies and local authorities. This is evidence of an effort to build/standardise the information base, not evidence that a complete national truck restriction dataset is already published.


## 12. Ministry bridge GIS layer specification — important schema gap (reviewed 12 November 2026)

The Ministry's version-1 bridge GIS specification (August/November 2025) is a valuable official schema lead. It defines a bridge polygon layer in Israel Transverse Mercator (EPSG:2039), a stated spatial accuracy of 1 metre, and an annual update frequency. It includes road/authority and bridge-location fields, plus `Gavrit_Min` and `Gavrit_Max`. There is an important internal inconsistency: the field summary table defines these as minimum and maximum clearance **according to the posted sign**, while the detailed field descriptions later say the value may be taken from the sign **or from measurement**. The schema has no per-record field that distinguishes those two cases, so a consumer cannot safely assume that a value is a physical measurement.

The specification also includes generic `Source` and `D_Update` (year/month of data update) fields, as well as `Placement`, `Lane_N` and `Lane_Under` fields for bridge position and lane counts. These do not provide measurement-specific provenance: there is no required per-record measurement method, measurement date, vertical accuracy, or supporting survey evidence, nor a distinct measured-clearance value for each lane. The 1-metre accuracy statement concerns the GIS layer's spatial location, not vertical-clearance measurement accuracy. Annual update frequency does not establish safe road-segment matching or timely updates for temporary changes.

**Implementation consequence:** treat this specification as a candidate asset/schema model only. Keep posted clearance separate from measured physical clearance. Before any import, obtain the actual dataset and metadata, inspect completeness and coverage, and require an independent lane-level survey record under the Ministry's 2026 height-obstacle guidelines, direction/lane mapping, current validity, and commercial-use rights. Never mark a record verified or allow routing based solely on `Gavrit_Min` / `Gavrit_Max`.


## 13. 2026 height-obstacle guidelines — actionable survey standard (reviewed 12 November 2026)

The Ministry's second-edition height-obstacle guidelines (April 2026) provide a materially stronger technical benchmark than the bridge GIS schema alone. They explicitly distinguish **measured vertical clearance** (the physical free space between the road surface and the underside of the obstacle) from **posted/proposed clearance** (the value displayed on the height-restriction sign). They require a detailed survey to an accuracy of ±1 cm, with measurements alongside kerbs/road-edge lines, alongside lane markings, and at the centre of every lane. Measurements are taken on both sides of the obstacle; for an underpass longer than 20 m, an additional measurement is required at its centre. Hanging equipment beneath the structure must be included, and the lowest measured value in each lane is the lane's measured clearance. The guidelines also call for periodic remeasurement and immediate updates after roadworks that affect clearance.

This creates a practical acceptance benchmark for the dataset request and future ingestion. A bridge GIS row containing only `Gavrit_Min` / `Gavrit_Max` is not enough: the supplier must identify whether each value is measured or posted, provide the lane-specific survey record and supporting plan/evidence, survey date and responsible body, and show how subsequent surveys and roadworks updates are handled. The ±1 cm requirement is the survey standard in the guidelines; it must not be confused with the bridge layer's separate 1 m spatial-location accuracy.

**Implementation consequence:** require lane-level measured clearance and a survey evidence trail before any record can be considered for verified restriction review. Keep the guideline document itself as a measurement standard only, not as a source of individual bridge locations or route permissions.


## 14. Tel Aviv municipal roadworks ArcGIS layer — temporary-event discovery only (reviewed 12 November 2026)

An official Tel Aviv-Yafo municipal ArcGIS feature layer publishes roadworks and traffic-impacting events as line geometry. Its metadata describes daytime/nighttime works, public events, sports/cultural events, lane reductions or closures, and start/end dates and times. Fields include work description, lane-reduction description, start/end date and time, an open-works indicator, and a data-import date.

This is a useful example of a structured **temporary-event** feed, but it is limited to Tel Aviv-Yafo and is not a national road restriction source. The metadata does not establish a real-time service-level freshness guarantee, completeness, or authoritative semantics for the open/closed indicator. A work-zone record does not necessarily mean a full road closure and says nothing by itself about truck height, weight, or axle restrictions.

**Implementation consequence:** register it only as a city-scoped candidate. Before any integration, verify licensing, actual update cadence, field semantics, temporal validity and completeness, and corroborate closures with an authoritative traffic notice. Never treat the layer as national coverage, a verified truck restriction, or route approval.


## 15. Tel Aviv municipal bridge / tunnel inventory — asset discovery only (reviewed 12 November 2026)

The Tel Aviv-Yafo municipal ArcGIS layer 550 contains line geometry for bridges, tunnels and underpasses. Its attributes include a bridge identifier, name, purpose/type (including road bridges, pedestrian bridges, rail bridges, tunnels and pedestrian underpasses), associated street names and a data-import date.

It is a useful municipal asset inventory lead, but it is limited to Tel Aviv-Yafo. Its published fields do not include vertical clearance, weight/width limits, measurement evidence, lane or travel direction. It therefore cannot establish whether a truck can safely pass beneath or across any structure. The absence of an asset from this municipal layer is not evidence that no bridge or restriction exists.

**Implementation consequence:** keep this source city-scoped and discovery-only. It may help identify candidate structures for later authoritative survey matching, subject to coverage, freshness and licence checks; it must never create a verified restriction or approve a route.


## 16. Tel Aviv Waze traffic-event layer — secondary situational awareness only (reviewed 12 November 2026)

The municipal ArcGIS layer 891 exposes point reports for minor crashes, stopped vehicles, roadworks, hazards, traffic jams and `ROAD_CLOSED_EVENT`. Its fields include report confidence, reliability, report rating, publication time and update date. The layer extent is local to Tel Aviv-Yafo.

These are Waze reports exposed through a municipal GIS service, not an official road-authority closure register. Confidence/reliability fields describe report metadata; they do not establish confirmation by a traffic authority. Reports can be missing, duplicated, incorrect or stale. The layer contains no truck-specific height, weight, width or axle restrictions, and absence of a report cannot be interpreted as an open road.

**Implementation consequence:** keep it as a city-scoped, secondary awareness candidate only. Any future use must be subject to licensing, update-latency and map-matching review, and should surface as an unverified alert that requires corroboration. It must never independently close a road, clear a route, or establish national coverage.


## 17. Road-signing authority datasets — authority discovery, not restriction data (reviewed 12 November 2026)

Two additional Ministry catalogues help identify which body may need to validate a road restriction:

- The **delegated area-signing-authority GIS** catalogue is listed as updated on 22 July 2026. It maps areas where local traffic-signing authority has been delegated to a body other than the municipal authority.
- The **traffic-authority directory** lists authority names, types and codes, including national infrastructure companies. Its indexed CSV was last updated on 28 February 2023 and is therefore a stale starting list, not a current responsibility register.

These are useful for building an authority-contact matrix, but neither dataset describes bridge clearance, weight limits, truck access, operating hours or temporary closures. A delegated signing authority is not necessarily the bridge asset owner, maintenance operator or data custodian. Every assignment must be confirmed with the relevant body for the exact road segment/asset and current date. Neither dataset may create a restriction, clear a road, or approve a route.


## 18. Delegated signing-authority areas — distinguish catalogue refresh from row currency (reviewed 12 November 2026)

The Ministry's `area_authority` catalogue is listed as updated on 22 July 2026 and contains 231 area records. The CSV includes a `YEARMONTH` field; visible examples include 202303, 202312 and 202403. Therefore, a recent catalogue file timestamp must not be mistaken for a fresh authority determination for every area. The layer is useful for finding a likely delegated signing authority, but it does not establish the current responsible body for a specific bridge, road segment or maintenance asset.

**Implementation consequence:** keep it as an authority-discovery candidate. Any responsibility assignment must be checked against the row's own period and confirmed with the authority for the exact asset/segment and effective date. It is not a restriction dataset and cannot approve or block a route.

 
## 19. Survey of Israel — National Topographic Database (BNTAL), asset-discovery lead only (reviewed 12 November 2026)

The Survey of Israel describes BNTAL as a national topographic database containing multiple layers, including structures, roads, addresses, railways, water features and land cover. Features contain geometry and descriptive attributes. The database is maintained using a combination of external suppliers, field measurement, orthophoto interpretation and other sources, with quality-assurance processes. BNTAL products are generated quarterly and distributed in formats including File Geodatabase, Shapefile and DWG; the public page says products can be purchased through Survey of Israel customer service.

This is a potentially useful national geospatial baseline for discovering structure/road geometry and matching candidate assets. However, the public BNTAL page does **not** establish that a dedicated bridge layer is available in the relevant product, nor that it contains bridge clearance, truck weight/dimension limits, lane/direction, operational validity, or measurement evidence. A mapped structure height is not the same as vertical clearance beneath a bridge. Product-level coverage, layer inventory, data dates, field definitions, source lineage, accuracy and commercial licence must be obtained before any use.

**Implementation consequence:** register BNTAL as candidate-only asset/context discovery. Do not infer bridge presence/absence from missing features, do not derive under-bridge clearance from topographic building height, and never use BNTAL alone to create restrictions or approve routes. Obtain a sample and product/licence details before staging anything.


## 20. Historical bridge-height publication concern — acquisition context only (reviewed 12 November 2026)

A 2019 National Road Safety Authority accident-investigation report records that Netivei Israel had not published bridge and road-structure height data at that time because of concern that drivers might misinterpret published values as permission to travel contrary to traffic regulations. The report also records a professional permit process for exceptional-height loads and discusses the possibility of publishing data with an explicit legal-use disclaimer. This is a historical account from 2019, not evidence of Netivei Israel's current publication policy, current dataset availability, or present legal position.

**Acquisition implication:** any future request to Netivei Israel should explicitly separate technical data access from permission to travel. Ask for the current policy, the legal/operational disclaimer required for public display, the competent authority for each asset, and the formal exceptional-load permit workflow. The product must display that data is informational and does not replace road signs, traffic regulations, permits or instructions from road authorities. Do not infer that a road is safe or legally permitted solely because a bridge-height value is published or no restriction is listed.

Source: [National Road Safety Authority report on the Road 4 accident investigation (2019)](https://www.gov.il/BlobFolder/reports/accident_report2019_road4_14082017/he/reports_accident_report2019_road4_14082017.pdf).


## 21. Tel Aviv bridge inventory and measured-clearance evidence — data contract (reviewed 12 November 2026)

The municipal bridge layer (ArcGIS layer 550) is a city-scoped asset inventory. Its published fields include bridge identifiers/names, type or purpose, road-segment identifiers, street names, connecting streets, import date and geometry. The separate municipal “roadblocks to bridges” layer (layer 551) exposes bridge identifiers/codes and point geometry. Neither layer publishes measured under-bridge clearance, signed clearance, lane/direction-specific limits, truck weight/axle limits, or a measurement record. These layers can help locate candidate assets only; a bridge inventory record is not a restriction record and is not evidence that a passage is safe.

The Ministry of Transport's April 2026 height-obstacle guideline describes a materially more demanding physical survey: vertical clearance measurement accuracy of ±1 cm; measurements at each lane including lane centre and edge/marking locations; measurements on both sides of the obstacle; a centre measurement where the passage length exceeds 20 m; inclusion of hanging installations; periodic remeasurement; and use of the lowest measured value for each lane as the controlling value. The guideline also distinguishes physically measured clearance from the value displayed on a road sign. A sign value must never be silently substituted for a physical measurement.

### Minimum evidence required before a clearance can be considered verified

A future operational clearance record must be attributable to one exact structure and road segment and must contain, at minimum:

- **Asset identity:** stable bridge/obstacle ID, road name/number, segment reference and geospatial position, with a documented match to the routed road edge.
- **Passage identity:** travel direction and lane (including lane-specific variation); do not assume both directions or all lanes share one value.
- **Two separate values:** physically measured clearance and posted/signed clearance, each with its own provenance. Never infer one from the other.
- **Survey evidence:** measured value, units, measurement method, instrument/survey reference, stated accuracy, measurement date, surveyor/competent source, and evidence/document reference.
- **Survey coverage:** confirmation that the prescribed lane positions, both sides, centre where required, and hanging installations were included; retain the lowest valid value per lane.
- **Validity and maintenance:** effective/verification date, last inspection or remeasurement date, known changes/roadworks, and an expiry/review policy. A catalogue refresh timestamp is not a survey date.
- **Authority and legal context:** issuing/competent authority, source dataset and version, approval/evidence reference, and any permit/signage conditions. Technical clearance data does not itself grant legal permission to travel.

A record missing any required identity, passage, measurement, provenance or currency evidence must remain **UNKNOWN / NOT VERIFIED**. It must not be converted into “no restriction”, “safe”, “clear”, or route approval. If a route decision depends on an unknown passage, the safe outcome is to withhold clearance and direct the operator to authoritative verification. Absence of a bridge or restriction row in any discovery layer is not proof of absence in the real road network.

**Implementation boundary:** keep the Tel Aviv inventory and bridge-block marker layers candidate-only. They may support asset discovery and later reconciliation with a competent authority's measured survey. They must not independently create an enforceable restriction, a physical clearance value, or a route-safe result. The national Ministry guideline is a survey standard, not a nationwide measured-clearance feed.

Sources:
- [Tel Aviv municipal bridge inventory, ArcGIS layer 550](https://gisn.tel-aviv.gov.il/ArcGIS/rest/services/IView2/MapServer/550).
- [Tel Aviv municipal “roadblocks to bridges”, ArcGIS layer 551](https://gisn.tel-aviv.gov.il/ArcGIS/rest/services/IView2/MapServer/551).
- [Ministry of Transport, Guidelines for height obstacles, second edition, April 2026](https://www.gov.il/BlobFolder/policy/traffic_height_obstacle/he/Guidelines-for-height-obstacles-2026.pdf).


## 22. Netivei Israel bridge-management system — documented acquisition lead, not a public clearance feed (reviewed 12 November 2026)

Two public records establish that Netivei Israel has operated structured bridge-asset and engineering-survey processes:

- The State Comptroller's report on interurban road maintenance records that Netivei Israel's Bridge Management Unit (מנ״ג) surveyed its bridge-structure inventory in 2016. The report describes condition grading and, at the time of the audit (completed March 2017), also records shortcomings in external oversight and professional review of bridge maintenance. This is historical oversight evidence, not a current inventory or proof of today's controls.
- Netivei Israel's 2021 annual report describes periodic engineering surveys of road structures and its bridge-management system as receiving initial and routine bridge/structure condition surveys. It says survey response in 2022 would follow company policy. The described purpose is engineering condition, maintenance prioritisation and rehabilitation planning; the report does not establish a public, current truck-clearance or restriction feed.

**Acquisition implication:** the existing Netivei Israel inventory lead should explicitly request a current extract or controlled data-sharing route from the bridge-management/engineering data owner, not merely a generic bridge map. Ask whether records include stable asset IDs, road/chainage and geometry, physical vertical clearance by lane/direction, posted clearance separately, width/weight/axle constraints, effective dates, last field-survey dates, works/change history, temporary closures, source documents, update cadence, and an accountable data owner. Request a sample data dictionary and sample records before any ingestion. Confirm commercial storage, transformation, display and route-decision rights in writing.

**Safety boundary:** evidence that a bridge-management system and periodic engineering surveys exist does not prove that the system records vehicle clearance, that its coverage is complete, that records are current, or that data can be redistributed. No public extract has been verified here. Keep this lead candidate-only; do not infer clearance, restriction absence, route safety or legal permission from it.

Sources:
- [State Comptroller — Interurban Road Maintenance, Report 68A (published 2017)](https://library.mevaker.gov.il/sites/DigitalLibrary/Pages/Reports/153-16.aspx).
- [Netivei Israel — 2021 annual report, section 5.2.5–5.2.6 (bridge-management surveys and maintenance)](https://www.gov.il/BlobFolder/dynamiccollectorresultitem/israelroads_financial_report_2021_year/he/companies_data_and_reports_israelroads_financial_report_2021_year.pdf).



## 23. Historical bridge-height spreadsheet published by the road-safety officers' association — stale acquisition lead only (reviewed 2 December 2026)

The Association of Professional Traffic Safety Officers published a 11 December 2021 notice titled “Height restrictions for bridges and passages”. The notice says its chair requested bridge-height information from Netivei Israel and the Ministry of Transport, and that the information was passed to the association through the Ministry's traffic-safety-officer channel. It describes the attached spreadsheet as a list of road bridges, pedestrian bridges and vehicle underpasses across Israel, containing bridge heights and values displayed on signs, including height limits.

The linked spreadsheet filename itself contains the date marker “נכון ל-100917” (correct as of 10 September 2017). The public notice date (2021) is therefore not the data's measurement or currency date. The workbook could not be independently inspected in this review because the file endpoint did not return a readable spreadsheet through the available retrieval path. Its schema, completeness, exact geographic coverage, measurement method, per-lane applicability, source-document provenance, licence and subsequent updates remain unverified.

**Interpretation:** this is a valuable historical lead showing that a bridge-height list was once circulated from a Netivei Israel / Ministry channel. It is not a current operational feed, and the filename's 2017 date is too old to support present-day route decisions. Even if individual rows are useful for identifying assets or asking the responsible authority for current records, none may be imported as verified, used to clear a route, or treated as a current posted/physical clearance without fresh source-owner confirmation and survey evidence.

**Acquisition follow-up:** ask Netivei Israel / the Ministry whether this historical workbook has been superseded; request the current bridge-management extract and its authoritative data owner, full data dictionary, per-record survey and sign provenance, lane/direction coverage, update/withdrawal process, geographic completeness, and written commercial-use rights. Keep the original workbook as a historical reference only if it is later obtained and its provenance/licence are confirmed.

Sources:
- [Association notice, 11 December 2021](https://igudkb.co.il/ארכיון-האתר/ארכיון-המשך-19/הגבלות-גובה-לגשרים-ומעברים/).
- [Linked historical spreadsheet (filename indicates 10 September 2017)](https://igudkb.co.il/wp-content/uploads/2021/12/גובה-גשרים-נכון-ל-100917.xlsx).


## 24. Official data-owner outreach — sent 2 December 2026

Following explicit project-owner approval, two information requests were sent on 2 December 2026:

- Netivei Israel infrastructure-information contact published by the Israeli Smart Transportation Research Center: `MeyJ@iroads.co.il`.
- Ministry of Transport GIS/Hazav contact published on the Ministry GIS portal: `geo@mot.gov.il`.

The requests seek authoritative current datasets and data-owner referrals for bridge/tunnel clearances, weight and axle restrictions, dimensions, time/day restrictions, temporary closures, traffic-signing authority, GIS/API access, update cadence, geographic coverage, measurement/sign/legal provenance, metadata and commercial-use licensing.

The outreach explicitly states that TruckSafe is in development and is not currently operating truck navigation. It does not provide personal information about the project owner. No external response has been received or verified as of this documentation update.

**Release rule:** do not treat silence, receipt of an email, a public GIS layer, or a referral as data approval. Each source remains candidate-only until its responsible authority confirms scope, freshness, coverage, provenance, update process and commercial-use rights in writing. No records are imported and no operational route gate is enabled by this outreach.


## 25. Public Ministry GIS catalogue triage — refreshed catalogue pages do not establish current truck restrictions (reviewed 2 December 2026)

A further review of public Ministry catalogue entries found several useful discovery layers, but none independently establishes a complete, enforceable and current truck-restriction feed:

- **Road-signing authority in roads (רשות תמרור בכבישים):** the data.gov.il catalogue page reports a 22 July 2026 update and describes road segments where traffic-signing authority was delegated to a body other than the local authority. This identifies who may be responsible for signing a segment; it does not enumerate every sign, legal restriction, vehicle class, height/weight limit or effective time window. Catalogue update date is not evidence that every underlying restriction was surveyed or refreshed on that date.
- **Railway grade separations:** the catalogue describes bridge/grade-separation locations and the body responsible for maintenance; files were last updated 30 June 2024 (metadata 2 July 2024). The description does not establish clearance heights, width, axle/weight limits or truck-route legality.
- **Road tunnels:** the Ministry catalogue metadata page itself was updated 1 June 2026, but the metadata reports the layer's data version as 2.0, last updated 15 November 2022, temporal coverage 2022 and update frequency “variable”. A recent metadata-page timestamp must not be confused with a current field survey or operational restriction feed.
- **Heavy vehicles over 3.5 tonnes:** the public vehicle registry includes technical vehicle fields such as gross weight and is useful as a possible vehicle-profile data source. It describes vehicles, not road-specific permissible loads, axle limits or route restrictions.

**Engineering consequence:** these layers may be used for discovery, routing of data-owner questions, or later correlation only after schema and licence review. They must not be used to infer a clearance, infer absence of a restriction, or mark a route safe. In particular, the road-signing authority layer is a responsibility map, not a sign inventory or restriction register.

Sources:
- [Ministry catalogue — Road-signing authority in roads](https://data.gov.il/he/datasets/ministry_of_transport/roadauthority).
- [Ministry catalogue — Railway grade separations](https://data.gov.il/he/datasets/ministry_of_transport/levelseparation).
- [Ministry catalogue — Road tunnels metadata](https://data.gov.il/he/datasets/ministry_of_transport/tunnels/3fe6e54c-88ef-449d-a77e-5904062a17b4).
- [Ministry catalogue — Heavy vehicles over 3.5 tonnes](https://data.gov.il/he/datasets/ministry_of_transport/heavy-truck).


## Follow-up status after candidate CI — 2 December 2026

The documentation-only candidate commit `3f41958c2f8fd2584cd0a1733980e55834179bf2` passed all three CI jobs in run [46822647475](https://github.com/vb6kdhjpjf-hub/Trucksafe-fleet-/actions/runs/46822647475). The official information requests previously recorded in Section 24 were sent with user approval; the latest Gmail check found no reply from either recipient. Until authoritative owners provide current, geographically complete restriction/clearance data, provenance, update cadence and commercial licensing, these public GIS catalogue layers remain discovery-only and cannot clear a truck route. No source ingestion, route activation, deployment, or database change is authorized.
