import Foundation
import SceneKit

// MARK: - Coordinates

/// A geographic coordinate in degrees. Longitude is -180...180.
struct GeoCoordinate: Equatable {
    var latitude: Double
    var longitude: Double
}

/// Latitude / longitude  <->  3D position on a sphere.
///
/// Convention (matches the SceneKit sphere texture mapping for an
/// equirectangular image): longitude 0 sits at +Z, longitude increases
/// toward +X (90E at +X), latitude 90N at +Y. This is the same mapping
/// the GLB build used, so the borders land on the same coastlines as the
/// Blue Marble texture.
///
/// **Verify on device:** tap a known country (e.g. France) and confirm
/// the highlight follows its real borders. If the borders are mirrored
/// east-west relative to the texture, flip the sign of `x` here and in
/// `latLon(from:)`.
func vector3(latitude: Double, longitude: Double, radius: Double) -> SCNVector3 {
    let lat = latitude * .pi / 180
    let lon = longitude * .pi / 180
    return SCNVector3(
        Float(radius * cos(lat) * sin(lon)),
        Float(radius * sin(lat)),
        Float(radius * cos(lat) * cos(lon))
    )
}

/// Inverse of `vector3(latitude:longitude:radius:)` — a point on the
/// sphere back to latitude / longitude.
func latLon(from vector: SCNVector3) -> GeoCoordinate {
    let length = sqrt(vector.x * vector.x + vector.y * vector.y + vector.z * vector.z)
    let latitude = asin(Double(vector.y) / Double(length)) * 180 / .pi
    let longitude = atan2(Double(vector.x), Double(vector.z)) * 180 / .pi
    return GeoCoordinate(latitude: latitude, longitude: longitude)
}

// MARK: - Country model

/// One country / territory from the borders file.
///
/// The rings are stored as `[polygon][ring][point]` in lon/lat degrees.
/// A feature may have several polygons (islands, exclaves) and each
/// polygon has an outer ring plus optional holes.
struct Country {
    var name: String
    var isoA2: String
    var isoA3: String
    var continent: String
    /// polygons -> rings -> points, each point (longitude, latitude)
    var polygons: [[[(longitude: Double, latitude: Double)]]]
    /// Disputed-territory flag/note. The current 10m dataset does not
    /// wire these up, so they stay false/nil and no disputed label is
    /// invented; the popup code path is ready for a disputed layer.
    var isDisputed: Bool = false
    var disputeNote: String? = nil

    /// True when a real flag emoji can be built (two-letter ISO).
    var hasFlag: Bool {
        let upper = isoA2.uppercased()
        return upper.count == 2
            && upper.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
    }

    /// Spherical centroid of all ring vertices — the fly-to target
    /// (gizmo `flyToRec`).
    var centroid: GeoCoordinate {
        var x = 0.0, y = 0.0, z = 0.0, count = 0.0
        for polygon in polygons {
            for ring in polygon {
                for point in ring {
                    let v = vector3(latitude: point.latitude,
                                    longitude: point.longitude, radius: 1)
                    x += Double(v.x); y += Double(v.y); z += Double(v.z)
                    count += 1
                }
            }
        }
        guard count > 0 else { return GeoCoordinate(latitude: 0, longitude: 0) }
        let length = sqrt(x * x + y * y + z * z)
        guard length > 0 else { return GeoCoordinate(latitude: 0, longitude: 0) }
        return latLon(from: SCNVector3(Float(x / length),
                                       Float(y / length),
                                       Float(z / length)))
    }

    /// The flag for this country, as a Unicode emoji built from its
    /// two-letter ISO code — exactly like the gizmo's `flagEmoji(code)`.
    /// Falls back to a plain globe glyph when there is no usable code
    /// (dataset code `-99` / missing, e.g. Kosovo, Somaliland, N. Cyprus).
    /// Device-language country name from the built-in
    /// country-names.csv (237 countries x Apple's 50 App Store
    /// localizations, no API). Falls back to the English full name.
    var localizedName: String {
        CountryNames.shared.name(isoA2: isoA2) ?? name
    }

    var flagEmoji: String {
        Country.flagEmoji(for: isoA2)
    }

    /// Two-letter ISO code -> two Regional Indicator characters.
    /// `flagEmoji(for: "US")` == "🇺🇸". Returns "" for codes that are
    /// not exactly two ASCII letters.
    static func flagEmoji(for code: String) -> String {
        let upper = code.uppercased()
        guard upper.count == 2,
              upper.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 })
        else { return "🌐" }
        let base: UInt32 = 0x1F1E6
        let scalars = upper.unicodeScalars.map { UnicodeScalar(base + $0.value - 65)! }
        return String(String.UnicodeScalarView(scalars))
    }
}

// MARK: - GeoJSON loading

/// Loads `borders-10m-slim.geojson` (Natural Earth 10m, 258 features,
/// public domain) and answers "which country is at this lat/lon?".
///
/// Parsing happens once, on a background queue, and the result is cached.
/// The file is ~12 MB; parsing with `JSONSerialization` takes well under
/// a second on a modern iPhone, and the borders only need to be read once.
///
/// Marked `@unchecked Sendable`: the countries array is written once
/// during `load()` (off the main thread, before the globe is built) and
/// is read-only after that, so there is no concurrent mutation.
final class BorderData: @unchecked Sendable {

    /// All loaded countries, in file order. Empty until `load()` finishes.
    private(set) var countries: [Country] = []

    /// Flat index of every ring, with its latitude range, built at load
    /// time. The country lookup uses it to skip rings whose latitude
    /// range cannot contain the test point — that rejects ~90% of rings
    /// before any unwrapping or ray-casting happens, so a tap stays fast.
    /// (Latitude ranges are independent of the antimeridian unwrap, so
    /// this filter can never reject a ring that contains the point.)
    private struct RingIndex {
        let countryIndex: Int
        let polygonIndex: Int
        let ringIndex: Int
        let minLatitude: Double
        let maxLatitude: Double
    }
    private var ringIndex: [RingIndex] = []

    /// True once the file has been parsed (successfully or not).
    private(set) var isLoaded = false

    /// Natural Earth NAME abbreviates many countries for map labels
    /// ("Bosnia and Herz.", "Dominican Rep."). Andy 2026-12-08:
    /// full names everywhere so they can be learned; answer buttons
    /// shrink their font to fit instead.
    static func fullName(_ name: String) -> String {
        let expansions: [String: String] = [
            "S. Sudan": "South Sudan",
            "W. Sahara": "Western Sahara",
            "Dem. Rep. Congo": "Democratic Republic of the Congo",
            "St-Martin": "Saint Martin",
            "Central African Rep.": "Central African Republic",
            "Dominican Rep.": "Dominican Republic",
            "Bosnia and Herz.": "Bosnia and Herzegovina",
            "Brazilian I.": "Brazilian Island",
            "Eq. Guinea": "Equatorial Guinea",
            "N. Cyprus": "Northern Cyprus",
            "Cyprus U.N. Buffer Zone": "Cyprus United Nations Buffer Zone",
            "Turks and Caicos Is.": "Turks and Caicos Islands",
            "St. Pierre and Miquelon": "Saint Pierre and Miquelon",
            "Pitcairn Is.": "Pitcairn Islands",
            "Fr. Polynesia": "French Polynesia",
            "Fr. S. Antarctic Lands": "French Southern and Antarctic Lands",
            "Marshall Is.": "Marshall Islands",
            "St. Vin. and Gren.": "Saint Vincent and the Grenadines",
            "U.S. Minor Outlying Is.": "United States Minor Outlying Islands",
            "Antigua and Barb.": "Antigua and Barbuda",
            "St. Kitts and Nevis": "Saint Kitts and Nevis",
            "U.S. Virgin Is.": "United States Virgin Islands",
            "St-Barthélemy": "Saint Barthélemy",
            "British Virgin Is.": "British Virgin Islands",
            "Cayman Is.": "Cayman Islands",
            "Heard I. and McDonald Is.": "Heard Island and McDonald Islands",
            "Faeroe Is.": "Faroe Islands",
            "Indian Ocean Ter.": "Indian Ocean Territories",
            "Br. Indian Ocean Ter.": "British Indian Ocean Territory",
            "Cook Is.": "Cook Islands",
            "Wallis and Futuna Is.": "Wallis and Futuna Islands",
            "Solomon Is.": "Solomon Islands",
            "S. Geo. and the Is.": "South Georgia and the South Sandwich Islands",
            "Falkland Is.": "Falkland Islands",
            "N. Mariana Is.": "Northern Mariana Islands",
            "Coral Sea Is.": "Coral Sea Islands",
            "Spratly Is.": "Spratly Islands",
            "Clipperton I.": "Clipperton Island",
            "Ashmore and Cartier Is.": "Ashmore and Cartier Islands",
        ]
        return expansions[name] ?? name
    }

    /// Loads the bundled GeoJSON. Safe to call repeatedly; later calls
    /// are no-ops once loaded.
    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let url = Bundle.main.url(forResource: "borders-10m-slim", withExtension: "geojson"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = json["features"] as? [[String: Any]]
        else { return }

        var loaded: [Country] = []
        loaded.reserveCapacity(features.count)
        for feature in features {
            guard let properties = feature["properties"] as? [String: Any],
                  let name = properties["NAME"] as? String,
                  let geometry = feature["geometry"] as? [String: Any],
                  let type = geometry["type"] as? String
            else { continue }

            // Polygon: coordinates = [ring][point]; MultiPolygon:
            // coordinates = [polygon][ring][point]. Normalise to the latter.
            // (Branch on `type` first: a MultiPolygon's 4-deep array does
            // NOT cast to the Polygon's 3-deep type.)
            let polygons: [[[(longitude: Double, latitude: Double)]]]
            if type == "Polygon" {
                guard let coordinates = geometry["coordinates"] as? [[[Any]]] else { continue }
                polygons = [parsePolygon(coordinates)]
            } else if type == "MultiPolygon" {
                guard let coordinates = geometry["coordinates"] as? [[[[Any]]]] else { continue }
                polygons = coordinates.map { parsePolygon($0) }
            } else {
                continue
            }

            // Natural Earth leaves ISO_A2 as -99 for France and
            // Norway in this file; restore their real codes so their
            // flags work in Explore and Learn Flags.
            var isoA2 = (properties["ISO_A2"] as? String) ?? ""
            if isoA2 == "-99" || isoA2.isEmpty {
                isoA2 = ["France": "FR", "Norway": "NO"][name] ?? isoA2
            }
            loaded.append(Country(
                name: BorderData.fullName(name),
                isoA2: isoA2,
                isoA3: (properties["ISO_A3"] as? String) ?? "",
                continent: (properties["CONTINENT"] as? String) ?? "",
                polygons: polygons
            ))
        }
        countries = loaded

        // Build the latitude index over every ring.
        var index: [RingIndex] = []
        for (countryIndex, country) in countries.enumerated() {
            for (polygonIndex, polygon) in country.polygons.enumerated() {
                for (ringIndex, ring) in polygon.enumerated() {
                    let latitudes = ring.map { $0.latitude }
                    guard let minLatitude = latitudes.min(),
                          let maxLatitude = latitudes.max()
                    else { continue }
                    index.append(RingIndex(countryIndex: countryIndex,
                                           polygonIndex: polygonIndex,
                                           ringIndex: ringIndex,
                                           minLatitude: minLatitude,
                                           maxLatitude: maxLatitude))
                }
            }
        }
        ringIndex = index
    }

    /// Country at a lat/lon, or nil for ocean / unclaimed land.
    ///
    /// Uses equirectangular ray-casting per ring. Rings are unwrapped
    /// across the antimeridian first (Russia, Fiji, Antarctica span
    /// ±180), then the *smallest* containing ring wins — that is how
    /// enclaves and overlapping claims resolve to the right country
    /// (same rule as the gizmo's `pointInRing` + smallest-ring-area).
    func country(at coordinate: GeoCoordinate) -> Country? {
        var best: Country?
        var bestArea = Double.infinity
        for entry in ringIndex {
            // Latitude pre-filter: a ring cannot contain a point whose
            // latitude is outside the ring's own latitude range.
            guard coordinate.latitude >= entry.minLatitude,
                  coordinate.latitude <= entry.maxLatitude
            else { continue }
            let country = countries[entry.countryIndex]
            let ring = country.polygons[entry.polygonIndex][entry.ringIndex]
            let unwrapped = unwrapRing(ring, nearLongitude: coordinate.longitude)
            if pointInRing(longitude: coordinate.longitude,
                           latitude: coordinate.latitude,
                           ring: unwrapped) {
                let area = ringArea(unwrapped)
                if area < bestArea {
                    bestArea = area
                    best = country
                }
            }
        }
        return best
    }

    /// All border segments as line-segment endpoint pairs, at the given
    /// radius, for building one merged line geometry. Segments are
    /// consecutive ring points; rings that jump more than 180° of
    /// longitude are never connected (the 10m file is pre-split at ±180,
    /// so this is a safety net, not something that should trigger).
    func borderSegments(radius: Double) -> [(SCNVector3, SCNVector3)] {
        var segments: [(SCNVector3, SCNVector3)] = []
        for country in countries {
            for polygon in country.polygons {
                for ring in polygon {
                    for i in 0..<(ring.count - 1) {
                        let a = ring[i], b = ring[i + 1]
                        guard abs(b.longitude - a.longitude) <= 180 else { continue }
                        segments.append((
                            vector3(latitude: a.latitude, longitude: a.longitude, radius: radius),
                            vector3(latitude: b.latitude, longitude: b.longitude, radius: radius)
                        ))
                    }
                }
            }
        }
        return segments
    }

    /// Border rings as continuous point loops (Andy 2026-12-09:
    /// smooth highlight). Split where a ring jumps the
    /// antimeridian; closing duplicate point dropped. Points are
    /// the exact border vertices — no simplification.
    func rings(for country: Country, radius: Double) -> [[SCNVector3]] {
        var result: [[SCNVector3]] = []
        for polygon in country.polygons {
            for ring in polygon {
                var current: [SCNVector3] = []
                for i in ring.indices {
                    let p = ring[i]
                    if i > 0,
                       abs(p.longitude - ring[i - 1].longitude) > 180 {
                        if current.count > 1 { result.append(current) }
                        current = []
                    }
                    current.append(vector3(latitude: p.latitude,
                                           longitude: p.longitude,
                                           radius: radius))
                }
                // Drop closing duplicate of the first point.
                if current.count > 2, let first = current.first,
                   let last = current.last,
                   abs(first.x - last.x) < 1e-6,
                   abs(first.y - last.y) < 1e-6,
                   abs(first.z - last.z) < 1e-6 {
                    current.removeLast()
                }
                if current.count > 1 { result.append(current) }
            }
        }
        return result
    }

    /// Line segments for one country's rings only, at the given radius.
    /// Used to build the yellow selection highlight on demand.
    func segments(for country: Country, radius: Double) -> [(SCNVector3, SCNVector3)] {
        var segments: [(SCNVector3, SCNVector3)] = []
        for polygon in country.polygons {
            for ring in polygon {
                for i in 0..<(ring.count - 1) {
                    let a = ring[i], b = ring[i + 1]
                    guard abs(b.longitude - a.longitude) <= 180 else { continue }
                    segments.append((
                        vector3(latitude: a.latitude, longitude: a.longitude, radius: radius),
                        vector3(latitude: b.latitude, longitude: b.longitude, radius: radius)
                    ))
                }
            }
        }
        return segments
    }

    // MARK: - Private helpers

    private func parsePolygon(_ rings: [[[Any]]]) -> [[(longitude: Double, latitude: Double)]] {
        rings.compactMap { ring in
            let points: [(longitude: Double, latitude: Double)] = ring.compactMap { point in
                guard point.count >= 2,
                      let lon = point[0] as? Double,
                      let lat = point[1] as? Double
                else { return nil }
                return (longitude: lon, latitude: lat)
            }
            return points.count >= 3 ? points : nil
        }
    }

    /// Unwrap a ring so it is contiguous in longitude, then shift the
    /// whole ring so it sits near `nearLongitude`. This is what makes
    /// antimeridian-crossing rings (Russia, Fiji, Antarctica) test
    /// correctly instead of streaking across the map.
    private func unwrapRing(_ ring: [(longitude: Double, latitude: Double)],
                            nearLongitude: Double) -> [(longitude: Double, latitude: Double)] {
        guard !ring.isEmpty else { return ring }
        var points: [(longitude: Double, latitude: Double)] = [ring[0]]
        for point in ring.dropFirst() {
            var lon = point.longitude
            let previous = points[points.count - 1].longitude
            while lon - previous > 180 { lon -= 360 }
            while lon - previous < -180 { lon += 360 }
            points.append((longitude: lon, latitude: point.latitude))
        }
        // NOTE: `shift` must be part of the loop condition. The
        // original condition tested only `points[0].longitude`,
        // which never changes as shift accumulates — an infinite
        // loop on the main thread for any tap whose longitude was
        // >180 from some latitude-matching ring's first point
        // (e.g. tapping Brazil hit a Papua New Guinea ring starting
        // at 141E: 141 - (-52) = 193 > 180, forever). That froze
        // interaction, the popup, and ripple updates while the
        // SceneKit render loop kept spinning the globe.
        var shift = 0.0
        while points[0].longitude + shift - nearLongitude > 180 { shift -= 360 }
        while points[0].longitude + shift - nearLongitude < -180 { shift += 360 }
        guard shift != 0 else { return points }
        return points.map { (longitude: $0.longitude + shift, latitude: $0.latitude) }
    }

    /// Even–odd ray casting in lon/lat space.
    private func pointInRing(longitude: Double, latitude: Double,
                             ring: [(longitude: Double, latitude: Double)]) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let (xi, yi) = (ring[i].longitude, ring[i].latitude)
            let (xj, yj) = (ring[j].longitude, ring[j].latitude)
            if (yi > latitude) != (yj > latitude) {
                let xIntersection = (xj - xi) * (latitude - yi) / (yj - yi) + xi
                if longitude < xIntersection { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Shoelace area in lon/lat space — only used to compare rings, so
    /// the units do not matter, only the ordering.
    private func ringArea(_ ring: [(longitude: Double, latitude: Double)]) -> Double {
        var sum = 0.0
        for i in 0..<(ring.count - 1) {
            sum += ring[i].longitude * ring[i + 1].latitude
                 - ring[i + 1].longitude * ring[i].latitude
        }
        return abs(sum) / 2
    }
}


/// Built-in country-name translations (Andy 2026-12-08):
/// prepopulated CSV, one column per Apple App Store localization,
/// matched to the device language. No network/API.
final class CountryNames {
    static let shared = CountryNames()
    private var table: [String: [String: String]] = [:]
    private var columns: [String] = []

    private init() {
        guard let url = Bundle.main.url(forResource: "country-names",
                                        withExtension: "csv"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return }
        let lines = text.split(separator: "\n").map(String.init)
        guard let header = lines.first else { return }
        columns = Self.parseCSVLine(header)
        for line in lines.dropFirst() {
            let fields = Self.parseCSVLine(line)
            guard fields.count == columns.count, let iso = fields.first
            else { continue }
            table[iso] = Dictionary(uniqueKeysWithValues:
                zip(columns, fields))
        }
    }

    func name(isoA2: String) -> String? {
        guard let row = table[isoA2.uppercased()] else { return nil }
        let locale = Locale.current
        let candidates = [
            locale.identifier.replacingOccurrences(of: "_", with: "-"),
            locale.language.languageCode?.identifier ?? "",
            "en"
        ]
        for candidate in candidates {
            if let value = row[candidate], !value.isEmpty {
                return value
            }
            // Language-only match against a regional column.
            if let column = columns.first(where: {
                $0.hasPrefix(candidate + "-")
            }), let value = row[column], !value.isEmpty {
                return value
            }
        }
        return row["en"]
    }

    private static func parseCSVLine(_ line: String) -> [String] {
        var fields: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = line.makeIterator()
        while let ch = iterator.next() {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                fields.append(field); field = ""
            } else {
                field.append(ch)
            }
        }
        fields.append(field)
        return fields
    }
}
