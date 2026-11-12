import Foundation

enum CondorStripeColor: String, Decodable, Hashable, Sendable {
    case sunshine // Yellow-and-white stripes
    case passion  // Red-and-white stripes
    case sea      // Blue-and-white stripes
    case island   // Green-and-white stripes
    case beach    // Beige-and-white stripes

    var rgb: (Int, Int, Int) {
        switch self {
        case .sunshine: (252, 173, 57)
        case .passion: (224, 29, 52)
        case .sea: (36, 149, 224)
        case .island: (0, 134, 101)
        case .beach: (193, 163, 112)
        }
    }

    var displayName: String { rawValue.capitalized }

    // Condor's fleet color table, supplemented by delivery photos. See LIVERIES.md.
    static let registrations: [String: (AircraftModelKind, Self)] = {
        let groups: [(AircraftModelKind, Self, [String])] = [
            (.a320200, .sea, ["DAICA", "DAICI", "DAICT"]),
            (.a320200, .sunshine, ["DAICU", "DATCH"]),
            (.a320neo, .island, ["DANCA", "DANCK", "DANCL"]),
            (.a320neo, .passion, ["DANCW", "DANCX", "DANCY", "DANCZ"]),
            (.a320neo, .sea, ["DANCT", "DANCU"]),
            (.a321, .passion, ["DAIAA", "DAIAB", "DAIAI", "DATCG"]),
            (.a321, .island, ["DAIAC", "DAIAG", "DATCB"]),
            (.a321, .sunshine, ["DAIAD", "DAIAH", "DAIAS", "DATCC"]),
            (.a321, .sea, ["DAIAF", "DATCA", "DATCF"]),
            (.a321neo, .sunshine, ["DANLA", "DANLB", "DANLI"]),
            (.a321neo, .sea, ["DANLC", "DANLD", "DANLE"]),
            (.a321neo, .island, ["DANMW", "DANMX", "DANMY", "DANMZ"]),
            (.a330900neo, .island, ["DANRA", "DANRD", "DANRE", "DANRI", "DANRK", "DANRM", "DANRR"]),
            (.a330900neo, .sea, ["DANRB", "DANRC", "DANRF", "DANRG", "DANRN", "DANRT"]),
            (.a330900neo, .beach, ["DANRH", "DANRJ", "DANRL", "DANRO", "DANRP", "DANRQ"])
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { airframe, color, registrations in
            registrations.map { ($0, (airframe, color)) }
        })
    }()
}
