import SwiftUI
import SibionicsKit

struct FoodPickerSheet: View {
    @EnvironmentObject var appState: AppStateViewModel
    @Environment(\.dismiss) private var dismiss

    var onApplyMeal: (Double, Double, Double, CarbSpeed, String) -> Void

    @State private var searchText = ""
    @State private var tray: [SelectedFoodPortion] = []
    @State private var activeFoodForPortion: FoodItem?
    @State private var showAddCustomFood = false

    private var filteredFoods: [FoodItem] {
        FoodCatalog.search(
            items: appState.bundledFoods,
            customItems: appState.customFoods,
            query: searchText,
            limit: 60
        )
    }

    private var totalCarbs: Double { tray.reduce(0) { $0 + $1.carbsGrams } }
    private var totalProtein: Double { tray.reduce(0) { $0 + $1.proteinGrams } }
    private var totalFat: Double { tray.reduce(0) { $0 + $1.fatGrams } }
    private var totalKcal: Double { tray.reduce(0) { $0 + $1.kcal } }

    var body: some View {
        NavigationStack {
            List {
                if !tray.isEmpty {
                    Section("Тарелка (\(tray.count))") {
                        ForEach(tray) { sel in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sel.food.nameRu).font(.subheadline.weight(.semibold))
                                    Text(String(format: "%.0f г • У: %.1fг  Б: %.1fг  Ж: %.1fг", sel.grams, sel.carbsGrams, sel.proteinGrams, sel.fatGrams))
                                        .font(.caption)
                                        .foregroundColor(GumimiTheme.textSecondary)
                                }
                                Spacer()
                                Text(String(format: "%.0f г угл.", sel.carbsGrams))
                                    .font(.subheadline.bold().monospacedDigit())
                                    .foregroundColor(GumimiTheme.carbsOrange)
                            }
                        }
                        .onDelete { offsets in
                            tray.remove(atOffsets: offsets)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(format: "Итого: Углеводы %.1f г • Белки %.1f г • Жиры %.1f г • %.0f ккал", totalCarbs, totalProtein, totalFat, totalKcal))
                                .font(.caption.bold())
                                .foregroundColor(.white)
                            Button {
                                let names = tray.map { "\($0.food.nameRu) \(Int($0.grams))г" }.joined(separator: ", ")
                                let speed = FoodCatalog.suggestedCarbSpeed(for: tray)
                                onApplyMeal(totalCarbs, totalProtein, totalFat, speed, names)
                                dismiss()
                            } label: {
                                Text("Перенести в запись (\(String(format: "%.0f г угл.", totalCarbs)))")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(GumimiTheme.inRange)
                            .foregroundColor(.black)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("База продуктов (на 100 г)") {
                    ForEach(filteredFoods) { food in
                        Button {
                            activeFoodForPortion = food
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(food.nameRu)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundColor(.white)
                                        if food.isCustom {
                                            Text("Свой")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(Capsule().fill(GumimiTheme.forecast.opacity(0.25)))
                                                .foregroundColor(GumimiTheme.forecast)
                                        }
                                    }
                                    Text(String(format: "У: %.1f  Б: %.1f  Ж: %.1f  •  %.0f ккал", food.carbsPer100g, food.proteinPer100g, food.fatPer100g, food.kcalPer100g))
                                        .font(.caption)
                                        .foregroundColor(GumimiTheme.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle")
                                    .foregroundColor(GumimiTheme.carbsOrange)
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Поиск: яблоко, гречка, рис, хлеб...")
            .navigationTitle("Подбор еды (БЖУ)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAddCustomFood = true
                    } label: {
                        Label("Своё блюдо", systemImage: "plus.square.on.square")
                    }
                }
            }
            .sheet(item: $activeFoodForPortion) { food in
                PortionGramsSheet(food: food) { grams in
                    tray.append(SelectedFoodPortion(food: food, grams: grams))
                }
            }
            .sheet(isPresented: $showAddCustomFood) {
                NewCustomFoodSheet { name, c, p, f, k in
                    appState.addCustomFood(nameRu: name, carbs100: c, protein100: p, fat100: f, kcal100: k)
                }
            }
        }
    }
}

private struct PortionGramsSheet: View {
    let food: FoodItem
    var onAdd: (Double) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var gramsText = "100"

    private var gramsVal: Double {
        max(1, Double(gramsText.replacingOccurrences(of: ",", with: ".")) ?? 100)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(food.nameRu) {
                    TextField("Вес в граммах (напр. 150)", text: $gramsText)
                        .keyboardType(.decimalPad)
                    Text(String(format: "Углеводы: %.1f г  •  Белки: %.1f г  •  Жиры: %.1f г",
                                (food.carbsPer100g * gramsVal) / 100.0,
                                (food.proteinPer100g * gramsVal) / 100.0,
                                (food.fatPer100g * gramsVal) / 100.0))
                        .font(.caption.bold())
                        .foregroundColor(GumimiTheme.carbsOrange)
                }

                if !food.portions.isEmpty {
                    Section("Быстрые бытовые порции") {
                        ForEach(food.portions) { p in
                            Button(p.displayRu) {
                                onAdd(p.grams)
                                dismiss()
                            }
                        }
                    }
                }

                Section("Стандартные веса") {
                    HStack(spacing: 10) {
                        ForEach([50, 100, 150, 200], id: \.self) { g in
                            Button("\(g) г") {
                                onAdd(Double(g))
                                dismiss()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .navigationTitle("Сколько грамм?")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Добавить") {
                        onAdd(gramsVal)
                        dismiss()
                    }
                    .bold()
                }
            }
        }
    }
}

private struct NewCustomFoodSheet: View {
    var onCreate: (String, Double, Double, Double, Double) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var carbs = ""
    @State private var protein = ""
    @State private var fat = ""
    @State private var kcal = ""

    private func num(_ s: String) -> Double {
        Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Своё блюдо (на 100 г продукта)") {
                    TextField("Название (напр. Борщ домашний)", text: $name)
                    TextField("Углеводы на 100 г", text: $carbs).keyboardType(.decimalPad)
                    TextField("Белки на 100 г (необяз.)", text: $protein).keyboardType(.decimalPad)
                    TextField("Жиры на 100 г (необяз.)", text: $fat).keyboardType(.decimalPad)
                    TextField("Ккал на 100 г (необяз.)", text: $kcal).keyboardType(.decimalPad)
                }
            }
            .navigationTitle("Новый продукт")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        onCreate(name, num(carbs), num(protein), num(fat), num(kcal))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || carbs.isEmpty)
                    .bold()
                }
            }
        }
    }
}
