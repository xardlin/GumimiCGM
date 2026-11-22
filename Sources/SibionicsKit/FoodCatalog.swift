import Foundation

public enum FoodPortionKind: String, CaseIterable, Codable, Sendable {
    case piece
    case slice
    case cup
    case glass
    case tbsp
    case tsp
    case serving
    case package

    public var labelRu: String {
        switch self {
        case .piece: return "шт."
        case .slice: return "ломт."
        case .cup: return "стакан"
        case .glass: return "бокал"
        case .tbsp: return "ст. л."
        case .tsp: return "ч. л."
        case .serving: return "порц."
        case .package: return "упак."
        }
    }
}

public struct FoodPortion: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue):\(Int(grams))" }
    public let kind: FoodPortionKind
    public let grams: Double
    public let label: String?

    public init(kind: FoodPortionKind, grams: Double, label: String? = nil) {
        self.kind = kind
        self.grams = grams
        self.label = label
    }

    public var displayRu: String {
        let name = (label?.isEmpty == false) ? label! : kind.labelRu
        return "1 \(name) (\(Int(grams.rounded())) г)"
    }
}

public struct FoodItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    public let nameRu: String
    public let nameEn: String
    public let carbsPer100g: Double
    public let proteinPer100g: Double
    public let fatPer100g: Double
    public let fiberPer100g: Double
    public let kcalPer100g: Double
    public let portions: [FoodPortion]
    public let isCustom: Bool

    public init(
        key: String,
        nameRu: String,
        nameEn: String = "",
        carbsPer100g: Double,
        proteinPer100g: Double = 0,
        fatPer100g: Double = 0,
        fiberPer100g: Double = 0,
        kcalPer100g: Double = 0,
        portions: [FoodPortion] = [],
        isCustom: Bool = false
    ) {
        self.key = key
        self.nameRu = nameRu
        self.nameEn = nameEn
        self.carbsPer100g = carbsPer100g
        self.proteinPer100g = proteinPer100g
        self.fatPer100g = fatPer100g
        self.fiberPer100g = fiberPer100g
        self.kcalPer100g = kcalPer100g
        self.portions = portions
        self.isCustom = isCustom
    }
}

public struct SelectedFoodPortion: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let food: FoodItem
    public var grams: Double

    public init(id: UUID = UUID(), food: FoodItem, grams: Double) {
        self.id = id
        self.food = food
        self.grams = max(0, grams)
    }

    public var carbsGrams: Double { (food.carbsPer100g * grams) / 100.0 }
    public var proteinGrams: Double { (food.proteinPer100g * grams) / 100.0 }
    public var fatGrams: Double { (food.fatPer100g * grams) / 100.0 }
    public var fiberGrams: Double { (food.fiberPer100g * grams) / 100.0 }
    public var kcal: Double { (food.kcalPer100g * grams) / 100.0 }
}

/// Offline 232-item Russian food database (USDA SR Legacy from JugglucoNG `staples.tsv`) + portion scaling.
public enum FoodCatalog {
    public static func loadBundledStaples(bundle: Bundle = .main, subdirectory: String? = "Foods") -> [FoodItem] {
        let url = bundle.url(forResource: "staples", withExtension: "tsv", subdirectory: subdirectory)
            ?? bundle.url(forResource: "staples", withExtension: "tsv")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parseStaplesTsv(text)
    }

    public static func parseStaplesTsv(_ text: String) -> [FoodItem] {
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let headerLine = lines.first else { return [] }
        let header = headerLine.split(separator: "\t", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }

        let keyIdx = header.firstIndex(of: "key") ?? 0
        let carbsIdx = header.firstIndex(of: "carbs") ?? 1
        let proteinIdx = header.firstIndex(of: "protein") ?? 2
        let fatIdx = header.firstIndex(of: "fat") ?? 3
        let fiberIdx = header.firstIndex(of: "fiber") ?? 4
        let kcalIdx = header.firstIndex(of: "kcal") ?? 5
        let portionsIdx = header.firstIndex(of: "portions") ?? 6
        let enIdx = header.firstIndex(of: "en") ?? 7
        let ruIdx = header.firstIndex(of: "ru") ?? enIdx

        var items: [FoodItem] = []
        items.reserveCapacity(max(0, lines.count - 1))

        for line in lines.dropFirst() {
            let cells = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let reqMax = max(keyIdx, carbsIdx, enIdx, ruIdx)
            guard cells.count > reqMax,
                  let carbs = Double(cells[carbsIdx].replacingOccurrences(of: ",", with: ".")) else { continue }

            let key = cells[keyIdx].trimmingCharacters(in: .whitespaces)
            let nameEn = cells[enIdx].trimmingCharacters(in: .whitespaces)
            let rawRu = cells[ruIdx].trimmingCharacters(in: .whitespaces)
            let nameRu = rawRu.isEmpty ? nameEn : rawRu
            guard !key.isEmpty, !nameRu.isEmpty else { continue }

            let protein = (proteinIdx < cells.count ? Double(cells[proteinIdx]) : nil) ?? 0.0
            let fat = (fatIdx < cells.count ? Double(cells[fatIdx]) : nil) ?? 0.0
            let fiber = (fiberIdx < cells.count ? Double(cells[fiberIdx]) : nil) ?? 0.0
            let kcal = (kcalIdx < cells.count ? Double(cells[kcalIdx]) : nil) ?? 0.0

            var portions: [FoodPortion] = []
            if portionsIdx < cells.count {
                let rawPortions = cells[portionsIdx].trimmingCharacters(in: .whitespaces)
                if !rawPortions.isEmpty {
                    for part in rawPortions.split(separator: ",") {
                        let kv = part.split(separator: ":")
                        guard kv.count == 2,
                              let kind = FoodPortionKind(rawValue: String(kv[0])),
                              let grams = Double(kv[1]),
                              grams > 0 else { continue }
                        portions.append(FoodPortion(kind: kind, grams: grams))
                    }
                }
            }

            items.append(
                FoodItem(
                    key: "common:\(key)",
                    nameRu: nameRu,
                    nameEn: nameEn,
                    carbsPer100g: max(0, carbs),
                    proteinPer100g: max(0, protein),
                    fatPer100g: max(0, fat),
                    fiberPer100g: max(0, fiber),
                    kcalPer100g: max(0, kcal),
                    portions: portions,
                    isCustom: false
                )
            )
        }
        return items
    }

    public static func search(
        items: [FoodItem],
        customItems: [FoodItem] = [],
        query: String,
        limit: Int = 50
    ) -> [FoodItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let combined = customItems + items
        if q.isEmpty {
            return Array(combined.prefix(limit))
        }

        var scored: [(rank: Int, item: FoodItem)] = []
        for item in combined {
            let ru = item.nameRu.lowercased()
            let en = item.nameEn.lowercased()
            let rank: Int?
            if ru.hasPrefix(q) || en.hasPrefix(q) {
                rank = item.isCustom ? 0 : 1
            } else if ru.contains(q) || en.contains(q) {
                rank = item.isCustom ? 2 : 3
            } else {
                rank = nil
            }
            if let r = rank {
                scored.append((r, item))
            }
        }
        scored.sort {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return $0.item.nameRu.localizedCaseInsensitiveCompare($1.item.nameRu) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.item))
    }

    public static func suggestedCarbSpeed(for selections: [SelectedFoodPortion]) -> CarbSpeed {
        let carbs = selections.reduce(0.0) { $0 + $1.carbsGrams }
        guard carbs > 0 else { return .medium }
        let fat = selections.reduce(0.0) { $0 + $1.fatGrams }
        let protein = selections.reduce(0.0) { $0 + $1.proteinGrams }
        let fiber = selections.reduce(0.0) { $0 + $1.fiberGrams }

        if (fat + protein * 0.5) >= carbs * 0.65 || fiber >= carbs * 0.22 {
            return .slow
        }
        if (fat + fiber) <= carbs * 0.12 {
            return .fast
        }
        return .medium
    }
}
