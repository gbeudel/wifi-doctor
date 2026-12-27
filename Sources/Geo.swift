// Works out where in the world a router is. Pure functions, apart from reading the time zone.

import Foundation

struct Place: Equatable {
    var city: String, country: String, lat: Double, lon: Double
    var approximate = false       // only the country is known; the position is its main network city
    var text: String { (approximate ? "~" : "") + city + " " + country }
}

func kilometres(_ a: Place, _ b: Place) -> Double {
    let r = Double.pi / 180, dLat = (b.lat - a.lat) * r, dLon = (b.lon - a.lon) * r
    let h = pow(sin(dLat / 2), 2) + cos(a.lat * r) * cos(b.lat * r) * pow(sin(dLon / 2), 2)
    return 12_742 * asin(Swift.min(1, h.squareRoot()))
}

/// Codes that network operators use in router names, per city: airport codes and common abbreviations.
/// The first city of a country also stands for that country.
private let cityTable = """
ams amst asd adm|Amsterdam|NL|52.37|4.90
rtm rott|Rotterdam|NL|51.92|4.48
lon ldn lond lhr|London|GB|51.51|-0.13
manc|Manchester|GB|53.48|-2.24
edi|Edinburgh|GB|55.95|-3.19
fra ffm frnk|Frankfurt|DE|50.11|8.68
ber brln|Berlin|DE|52.52|13.40
ham hbg|Hamburg|DE|53.55|9.99
dus duss|Dusseldorf|DE|51.23|6.78
muc mnch|Munich|DE|48.14|11.58
par pars prs cdg|Paris|FR|48.86|2.35
mrs mrsl|Marseille|FR|43.30|5.37
lys|Lyon|FR|45.76|4.84
bru brus|Brussels|BE|50.85|4.35
lux|Luxembourg|LU|49.61|6.13
zrh zur zrch|Zurich|CH|47.37|8.54
gva|Geneva|CH|46.20|6.14
vie wien win|Vienna|AT|48.21|16.37
mil mlan mxp|Milan|IT|45.46|9.19
rom fco|Rome|IT|41.90|12.50
pmo|Palermo|IT|38.12|13.36
mad mdrd|Madrid|ES|40.42|-3.70
bcn barc|Barcelona|ES|41.39|2.17
lis lisb|Lisbon|PT|38.72|-9.14
dub dubl|Dublin|IE|53.35|-6.26
cph kbn|Copenhagen|DK|55.68|12.57
sto stk arn stoc|Stockholm|SE|59.33|18.07
osl|Oslo|NO|59.91|10.75
hel hels|Helsinki|FI|60.17|24.94
kef rkv|Reykjavik|IS|64.15|-21.94
waw wars|Warsaw|PL|52.23|21.01
prg|Prague|CZ|50.08|14.44
bud buda|Budapest|HU|47.50|19.04
buh otp|Bucharest|RO|44.43|26.10
sof sofi|Sofia|BG|42.70|23.32
ath athe|Athens|GR|37.98|23.73
ist|Istanbul|TR|41.01|28.98
kbp iev kiev|Kyiv|UA|50.45|30.52
beg|Belgrade|RS|44.79|20.45
zag|Zagreb|HR|45.81|15.98
tll|Tallinn|EE|59.44|24.75
rix|Riga|LV|56.95|24.11
vno|Vilnius|LT|54.69|25.28
mow mosc|Moscow|RU|55.76|37.62
led|Saint Petersburg|RU|59.93|30.34
tlv|Tel Aviv|IL|32.09|34.78
dxb duba|Dubai|AE|25.20|55.27
fjr|Fujairah|AE|25.13|56.33
jed|Jeddah|SA|21.49|39.19
doh|Doha|QA|25.29|51.53
cai|Cairo|EG|30.04|31.24
los|Lagos|NG|6.52|3.38
nbo|Nairobi|KE|-1.29|36.82
mba|Mombasa|KE|-4.04|39.67
jnb joha|Johannesburg|ZA|-26.20|28.05
cpt|Cape Town|ZA|-33.92|18.42
dur|Durban|ZA|-29.86|31.02
bom mumb|Mumbai|IN|19.08|72.88
del delh|Delhi|IN|28.61|77.21
maa chen|Chennai|IN|13.08|80.27
blr|Bangalore|IN|12.97|77.59
sin sng sngp|Singapore|SG|1.35|103.82
kul|Kuala Lumpur|MY|3.14|101.69
bkk|Bangkok|TH|13.76|100.50
cgk jkt|Jakarta|ID|-6.21|106.85
sgn|Ho Chi Minh City|VN|10.82|106.63
mnl|Manila|PH|14.60|120.98
hkg hnk newt|Hong Kong|HK|22.32|114.17
tpe taip|Taipei|TW|25.03|121.57
pek bjs|Beijing|CN|39.90|116.41
pvg|Shanghai|CN|31.23|121.47
tyo nrt hnd toky|Tokyo|JP|35.68|139.69
osa kix osak|Osaka|JP|34.69|135.50
sel icn seou|Seoul|KR|37.57|126.98
syd sydn|Sydney|AU|-33.87|151.21
mel melb|Melbourne|AU|-37.81|144.96
bne bris|Brisbane|AU|-27.47|153.03
per pert|Perth|AU|-31.95|115.86
akl auck|Auckland|NZ|-36.85|174.76
wlg|Wellington|NZ|-41.29|174.78
gum|Guam|GU|13.44|144.79
nyc nyk nycm jfk lga|New York|US|40.71|-74.01
ewr nwrk|Newark|US|40.74|-74.17
iad ash asbn dca wdc|Ashburn|US|39.04|-77.49
atl atln|Atlanta|US|33.75|-84.39
mia miam|Miami|US|25.76|-80.19
chi chcg ord|Chicago|US|41.88|-87.63
dal dfw dlls|Dallas|US|32.78|-96.80
den dnvr|Denver|US|39.74|-104.99
hou hstn iah|Houston|US|29.76|-95.37
lax lsan|Los Angeles|US|34.05|-118.24
sjc sjo snjs|San Jose|US|37.34|-121.89
svl|Sunnyvale|US|37.37|-122.04
pao plal|Palo Alto|US|37.44|-122.14
sfo snfc|San Francisco|US|37.77|-122.42
sea sttl|Seattle|US|47.61|-122.33
pdx ptld|Portland|US|45.52|-122.68
phx|Phoenix|US|33.45|-112.07
slc|Salt Lake City|US|40.76|-111.89
bos bstn|Boston|US|42.36|-71.06
phl|Philadelphia|US|39.95|-75.17
las lsvg|Las Vegas|US|36.17|-115.14
msp|Minneapolis|US|44.98|-93.27
mci|Kansas City|US|39.10|-94.58
hnl|Honolulu|US|21.31|-157.86
yyz tor|Toronto|CA|43.65|-79.38
yul mtl|Montreal|CA|45.50|-73.57
yvr|Vancouver|CA|49.28|-123.12
mex|Mexico City|MX|19.43|-99.13
gru sao sap sapl spo|Sao Paulo|BR|-23.55|-46.63
gig|Rio de Janeiro|BR|-22.91|-43.17
ftz|Fortaleza|BR|-3.73|-38.53
eze bue|Buenos Aires|AR|-34.60|-58.38
scl|Santiago|CL|-33.45|-70.67
bog|Bogota|CO|4.71|-74.07
lim|Lima|PE|-12.05|-77.04
pty|Panama City|PA|8.98|-79.52
"""
private let cities: (byCode: [String: Place], byCountry: [String: Place]) = {
    var codes: [String: Place] = [:], countries: [String: Place] = [:]
    for line in cityTable.split(separator: "\n") {
        let f = line.split(separator: "|").map(String.init)
        guard f.count == 5, let lat = Double(f[3]), let lon = Double(f[4]) else { continue }
        let place = Place(city: f[1], country: f[2], lat: lat, lon: lon)
        for code in f[0].split(separator: " ") { codes[String(code)] = place }
        codes[f[1].lowercased().filter(\.isLetter)] = place
        if countries[f[2]] == nil { countries[f[2]] = place }
    }
    return (codes, countries)
}()

/// "ae-1.r22.nwrknj03.us.bb.gin.ntt.net" → Newark. The operator's own domain is skipped.
func cityInName(_ name: String) -> Place? {
    var labels = name.lowercased().split(separator: ".")
    let own = labels.count > 2 && labels.last!.count == 2 && labels[labels.count - 2].count <= 3 ? 3 : 2
    guard labels.count > own else { return nil }
    labels.removeLast(own)
    for label in labels.reversed() {
        for token in label.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let word = String(token.prefix { $0.isLetter })
            guard word.count >= 3, token.dropFirst(word.count).allSatisfy(\.isNumber) else { continue }
            if let p = cities.byCode[word] { return p }
            // Telephone-style codes: four letters for the city, two for the state or country.
            if word.count == 6, let p = cities.byCode[String(word.prefix(4))] { return p }
        }
    }
    return nil
}

func countryOfName(_ name: String) -> String? {
    guard let tld = name.split(separator: ".").last, tld.count == 2, tld.allSatisfy(\.isLetter), !["io", "ai", "co", "eu", "tv", "me"].contains(tld.lowercased()) else { return nil }
    return tld.lowercased() == "uk" ? "GB" : tld.uppercased()
}

/// Light in fibre covers about 200 km per millisecond, there and back: nothing further away can have
/// answered this fast. The margin covers not knowing exactly where home is.
func reachable(_ p: Place, from home: Place?, in ms: Double?) -> Bool {
    guard let home = home, let ms = ms else { return true }
    return kilometres(home, p) <= ms * 100 + 800
}

/// The router's name is the best source, RIPE's estimate comes second, its country last.
func choosePlace(name: String?, ripe: (place: Place, score: Double)?, ms: Double?, home: Place?) -> Place? {
    if let p = name.flatMap(cityInName), reachable(p, from: home, in: ms) { return p }
    let country = name.flatMap(countryOfName)
    if let r = ripe, reachable(r.place, from: home, in: ms), r.score >= 50 || (country == nil ? r.score >= 40 : r.place.country == country) { return r.place }
    if var p = country.flatMap({ cities.byCountry[$0] }), reachable(p, from: home, in: ms) { p.approximate = true; return p }
    return nil
}

func parseIPmap(_ data: Data) -> (place: Place, score: Double)? {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let l = o["location"] as? [String: Any],
          let city = (l["cityNameAscii"] ?? l["cityName"]) as? String, let country = l["countryCodeAlpha2"] as? String,
          let lat = l["latitude"] as? Double, let lon = l["longitude"] as? Double, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
    return (Place(city: clean(city), country: clean(country), lat: lat, lon: lon), l["score"] as? Double ?? 0)
}

/// Positions in zone.tab look like +5222+00454 or +404251-0740023: degrees, minutes and maybe seconds.
func parseZonePosition(_ s: String) -> (lat: Double, lon: Double)? {
    guard let split = s.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
    func degrees(_ t: Substring, _ width: Int) -> Double? {
        let digits = t.dropFirst()
        guard digits.count >= width + 2, let d = Double(digits.prefix(width)), let m = Double(digits.dropFirst(width).prefix(2)) else { return nil }
        let value = d + m / 60 + (Double(digits.dropFirst(width + 2)) ?? 0) / 3600
        return t.first == "-" ? -value : value
    }
    guard let lat = degrees(s[..<split], 2), let lon = degrees(s[split...], 3) else { return nil }
    return (lat, lon)
}

/// Roughly where this Mac is: the city of its time zone. Nothing is looked up online for this.
func homePlace(_ zone: String = TimeZone.current.identifier) -> Place? {
    guard let table = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return nil }
    for line in table.split(separator: "\n") where !line.hasPrefix("#") {
        let f = line.split(separator: "\t")
        guard f.count >= 3, f[2] == zone, let p = parseZonePosition(String(f[1])) else { continue }
        return Place(city: zone.split(separator: "/").last!.replacingOccurrences(of: "_", with: " "), country: String(f[0]), lat: p.lat, lon: p.lon)
    }
    return nil
}

/// Private, shared (CGNAT) and link-local addresses: never looked up anywhere.
func isPrivateAddress(_ ip: String) -> Bool {
    let p = ip.split(separator: ".").compactMap { Int($0) }
    guard p.count == 4 else { return true }
    return p[0] == 10 || p[0] == 127 || p[0] == 0 || p[0] >= 224 || (p[0], p[1]) == (192, 168) || (p[0], p[1]) == (169, 254)
        || p[0] == 172 && (16...31).contains(p[1]) || p[0] == 100 && (64...127).contains(p[1])
}
