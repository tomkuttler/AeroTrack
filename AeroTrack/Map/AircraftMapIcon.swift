import CoreGraphics
import Foundation

enum AircraftMapIcon: Hashable, Sendable {
    case widebody, narrowbody, lightPropeller, businessJet, turboprop, helicopter, generic

    init(icaoType: String) {
        let type = icaoType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self = Self.byType[type] ?? .generic
    }

    private static let byType: [String: Self] = {
        let additionalTypes: [(icon: Self, codes: String)] = [
            (.widebody, """
            A30B A306 A310 A342 A345 A346 A3ST A337 B741 B742 B743 B74D B74R B74S
            B762 B764 B773 B778 B779 B788 B78X DC10 MD11 L101 IL86 IL96
            """),
            (.narrowbody, """
            A318 B712 B721 B722 B731 B732 B733 B734 B735 B736 B737 B739 B37M B39M B3XM
            B752 B753 B461 B462 B463 RJ70 RJ85 RJ1H CRJ1 CRJ2 CRJ7 CRJ9 CRJX
            E135 E145 E170 E275 E290 E75L E75S F28 F70 F100 MD81 MD82 MD83 MD87 MD88 MD90
            C919 SU95 T204 T214
            """),
            (.lightPropeller, """
            C120 C140 C150 C152 C170 C172 C175 C177 C180 C182 C185 C188 C195 C206 C207
            C210 C240 C310 C320 C335 C340 C401 C402 C404 C411 C414 C421
            C72R C82R C208 DA20 DA40 DA42 DA50 DA62 DV20
            P28A P28B P28R P28T P32R P32T P46T PA18 PA22 PA23 PA24 PA25 PA27 PA28
            PA30 PA31 PA32 PA34 PA38 PA44 PA46 PA60 SR20 SR22 S22T
            BE19 BE23 BE24 BE33 BE35 BE36 BE55 BE56 BE58 BE60 BE76 M20P M20T
            PC6T PC12 TBM7 TBM8 TBM9 TBM0
            """),
            (.businessJet, """
            C25A C25B C25C C25M C500 C501 C510 C525 C550 C551 C55B C560 C56X
            C650 C680 C68A C700 C750 CL30 CL35 CL60 BE40
            E50P E55P E545 E550 EA50 FA10 FA20 FA50 FA7X FA8X F2TH F900 F6X
            GA5C GA6C GA7C GA8C GALX G150 G280 GLEX GL5T GL7T GLF2 GLF3 GLF4 GLF5 GLF6
            H25A H25B H25C HDJT LJ23 LJ24 LJ25 LJ28 LJ31 LJ35 LJ40 LJ45 LJ55 LJ60
            LJ70 LJ75 MU30 PC24 PRM1 SB20 SF50
            """),
            (.turboprop, """
            AT43 AT44 AT45 AT46 AT72 AT73 AT75 AT76 DH8A DH8B DH8C DH8D DHC6 DHC7
            B190 BE9L BE9T BE10 BE20 BE30 B350 C425 C441 C408 E110 E120 F27 F50
            JS31 JS32 JS41 MU2 P180 S340 SF34 SH33 SH36 SW3 SW4 AN24 AN26 AN32
            """),
            (.helicopter, """
            A109 A119 A139 A169 A189 AS32 AS50 AS55 AS65 B06 B06T B105 B212 B214 B222
            B230 B407 B412 B427 B429 B430 B505 EC20 EC25 EC30 EC35 EC45 EC55 EC75
            H269 H47 H60 H64 H120 H125 H130 H135 H145 H160 H175 H225
            EXPL H500 MD52 MD60 MI2 MI8 MI17 MI24 MI26 MI28 R22 R44 R66 S55 S58 S61 S64 S70 S76 S92
            """)
        ]
        let dedicatedModels = AircraftModelKind.allCases.filter { $0 != .genericJet }
        var icons = Dictionary(uniqueKeysWithValues: dedicatedModels.map { model in
            (model.icaoType, model.isWidebody ? Self.widebody : .narrowbody)
        })
        for (icon, codes) in additionalTypes {
            for code in codes.split(whereSeparator: \.isWhitespace) {
                icons[String(code)] = icon
            }
        }
        return icons
    }()

    // Original, nose-up silhouettes on a 24-point canvas centered on the aircraft.
    static let canvasSize: CGFloat = 24
    @MainActor var silhouette: CGPath? { Self.silhouettes[self] }

    @MainActor private static let silhouettes: [Self: CGPath] = [
        .widebody: mirroredOutline([
            (0, -12), (1.4, -11.3), (2.3, -9.6), (2.5, -4.6),
            (11.7, 1.3), (12, 3.8), (10.8, 3.9), (2.4, 1.8),
            (2.1, 7.9), (5.7, 10), (5.7, 11.4), (1.4, 10.4), (0, 12)
        ]),
        .narrowbody: mirroredOutline([
            (0, -12), (1.1, -11.3), (1.55, -9.9), (1.65, -3.8),
            (8.65, 0.5), (9.15, 2.4), (1.65, 0.8), (1.38, 7.5),
            (4.55, 9.3), (4.55, 10.7), (1, 9.9), (0, 12)
        ]),
        .lightPropeller: mirroredOutline([
            (0, -9.5), (1.8, -9), (2.2, -7.5), (2.25, -2.8),
            (10.3, -2.4), (10.5, 0.4), (2.2, 0.9), (1.6, 6.2),
            (4.5, 6.9), (4.5, 8.5), (1, 8.2), (0, 9.5)
        ]),
        .businessJet: mirroredOutline([
            (0, -11.3), (1.15, -10.85), (1.5, -9.2), (1.6, -1.2),
            (8.4, 2.5), (8.6, 4.2), (4.15, 3.3), (4.1, 5.5), (3.25, 7.05),
            (1.5, 6.7), (1.05, 8.4), (5.4, 8.1), (5.4, 10), (1, 10.2), (0, 11.3)
        ]),
        .turboprop: mirroredOutline([
            (0, -11.3), (1.8, -10.65), (2.2, -9.15), (2.25, -3.5),
            (4.5, -3.4), (4.7, -6.8), (6.1, -7), (7.2, -6.5), (7.4, -3.3),
            (10.85, -3.1), (11.3, -1), (7.4, -0.6), (7.1, 1.6), (5, 1.6),
            (4.65, -0.1), (2.1, 0.3), (1.65, 7.9), (5.3, 8.5), (5.3, 10.2), (1.1, 9.8), (0, 11.3)
        ]),
        .helicopter: mirroredOutline([
            (0, -11), (2.4, -10.2), (3.2, -7.9), (7.9, -10), (9.2, -8.4),
            (3.65, -4.3), (3.55, -2.8), (9, 3), (7.5, 4.5), (2.75, 0.3),
            (1.14, 2.25), (0.9, 8.65), (3, 8.8), (3, 10.4), (0, 10.55)
        ])
    ]

    private static func mirroredOutline(_ rightSide: [(x: CGFloat, y: CGFloat)]) -> CGPath {
        let right = rightSide.map { CGPoint(x: $0.x, y: $0.y) }
        let left = rightSide.dropFirst().dropLast().reversed().map { CGPoint(x: -$0.x, y: $0.y) }
        let path = CGMutablePath()
        path.addLines(between: right + left)
        path.closeSubpath()
        return path
    }
}
