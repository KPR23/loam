import Observation
import SwiftUI

/// A Pro member's own name, icon and color for one built-in category. Any field left
/// empty keeps the built-in value.
struct CategoryStyleOverride: Codable, Equatable, Sendable {
    var name: String?
    var symbol: String?
    var colorHex: String?

    var isEmpty: Bool { name == nil && symbol == nil && colorHex == nil }

    /// Drops a color that matches the category's built-in one, so the category keeps following
    /// its default if that ever changes instead of pinning today's value.
    func normalized(for category: ExpenseCategory) -> CategoryStyleOverride {
        var style = self
        if let hex = style.colorHex, hex.caseInsensitiveCompare(category.defaultColorHex) == .orderedSame {
            style.colorHex = nil
        }
        return style
    }
}

/// Holds category customizations, which are stored on this device and only applied while the
/// account has Loam Pro. `ExpenseCategory` reads from here, and `revision` is observed so
/// every view showing a category redraws after a change.
@Observable
final class CategoryCustomizer: @unchecked Sendable {
    static let shared = CategoryCustomizer()
    static let defaultsKey = "loam.categoryOverrides"
    static let maxNameLength = 24

    private(set) var revision = 0
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var overrides: [String: CategoryStyleOverride]
    @ObservationIgnored private var active = false
    @ObservationIgnored private var isTryingDemo = false

    private init() { overrides = Self.saved() }

    private static func saved() -> [String: CategoryStyleOverride] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: CategoryStyleOverride].self, from: data)) ?? [:]
    }

    /// The demo starts from the built-in styles and its changes are never saved: the saved ones
    /// belong to whoever uses Loam Pro on this device.
    func setTryingDemo(_ isTrying: Bool) {
        lock.lock()
        isTryingDemo = isTrying
        overrides = isTrying ? [:] : Self.saved()
        lock.unlock()
        revision += 1
    }

    /// Follows the account's Pro status; customizations are kept but ignored without it.
    var isActive: Bool {
        get {
            _ = revision
            lock.lock(); defer { lock.unlock() }
            return active
        }
        set {
            lock.lock()
            let changed = active != newValue
            active = newValue
            lock.unlock()
            if changed { revision += 1 }
        }
    }

    /// The style to show, or nil for the built-in one.
    func appliedStyle(for category: ExpenseCategory) -> CategoryStyleOverride? {
        _ = revision
        lock.lock(); defer { lock.unlock() }
        return active ? overrides[category.rawValue] : nil
    }

    /// The saved style whether or not Pro is active, for the editor.
    func savedStyle(for category: ExpenseCategory) -> CategoryStyleOverride? {
        _ = revision
        lock.lock(); defer { lock.unlock() }
        return overrides[category.rawValue]
    }

    func save(_ style: CategoryStyleOverride, for category: ExpenseCategory) {
        let style = style.normalized(for: category)
        lock.lock()
        if style.isEmpty {
            overrides.removeValue(forKey: category.rawValue)
        } else {
            overrides[category.rawValue] = style
        }
        persistLocked()
        lock.unlock()
        revision += 1
    }

    func reset(_ category: ExpenseCategory) {
        save(CategoryStyleOverride(), for: category)
    }

    private func persistLocked() {
        guard !isTryingDemo else { return }
        if overrides.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(overrides) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

enum CategoryStyleOptions {
    static let colors: [(name: String, hex: String)] = [
        (String(localized: "Green"), "2DCB5A"), (String(localized: "Orange"), "FF7A00"), (String(localized: "Blue"), "1A8CFF"), (String(localized: "Indigo"), "3D47E0"),
        (String(localized: "Yellow"), "FFC300"), (String(localized: "Red"), "FF3355"), (String(localized: "Purple"), "C644FC"), (String(localized: "Pink"), "FF4FC4"),
        (String(localized: "Teal"), "10C9A6"), (String(localized: "Graphite"), "8A8F9C"), (String(localized: "Brown"), "9C7A55")
    ]

    private static let icons: [(symbol: String, name: LocalizedStringResource)] = [
        ("cart.fill", "Shopping cart"),
        ("fork.knife.circle.fill", "Fork and knife in a circle"),
        ("bus.fill", "Bus"),
        ("house.fill", "House"),
        ("bolt.fill", "Lightning bolt"),
        ("heart.fill", "Heart"),
        ("ticket.fill", "Ticket"),
        ("bag.fill", "Shopping bag"),
        ("airplane.circle.fill", "Airplane in a circle"),
        ("ellipsis.circle.fill", "Three dots"),
        ("car.fill", "Car"),
        ("fuelpump.fill", "Fuel pump"),
        ("cup.and.saucer.fill", "Cup and saucer"),
        ("gift.fill", "Gift"),
        ("graduationcap.fill", "Graduation cap"),
        ("pawprint.fill", "Paw print"),
        ("gamecontroller.fill", "Game controller"),
        ("book.fill", "Open book"),
        ("tshirt.fill", "T-shirt"),
        ("wrench.and.screwdriver.fill", "Wrench and screwdriver"),
        ("figure.run", "Runner"),
        ("music.note", "Music note"),
        ("film.fill", "Film strip"),
        ("stethoscope", "Stethoscope"),
        ("leaf.fill", "Leaf"),
        ("star.fill", "Star"),
        ("tram.fill", "Tram"),
        ("bed.double.fill", "Double bed"),
        ("wifi", "Wi-Fi"),
        ("creditcard.fill", "Credit card"),
        ("fork.knife", "Fork and knife"),
        ("takeoutbag.and.cup.and.straw.fill", "Takeaway food and drink"),
        ("wineglass.fill", "Wine glass"),
        ("birthday.cake.fill", "Birthday cake"),
        ("carrot.fill", "Carrot"),
        ("basket.fill", "Basket"),
        ("bicycle", "Bicycle"),
        ("scooter", "Scooter"),
        ("ferry.fill", "Ferry"),
        ("sailboat.fill", "Sailboat"),
        ("parkingsign", "Parking sign"),
        ("train.side.front.car", "Train"),
        ("dumbbell.fill", "Dumbbell"),
        ("figure.yoga", "Yoga"),
        ("figure.hiking", "Hiker"),
        ("soccerball", "Football"),
        ("tennis.racket", "Tennis racket"),
        ("figure.pool.swim", "Swimmer"),
        ("pills.fill", "Pills"),
        ("cross.case.fill", "First aid kit"),
        ("syringe.fill", "Syringe"),
        ("eyeglasses", "Glasses"),
        ("comb.fill", "Comb"),
        ("scissors", "Scissors"),
        ("iphone", "Phone"),
        ("laptopcomputer", "Laptop"),
        ("headphones", "Headphones"),
        ("tv.fill", "Television"),
        ("camera.fill", "Camera"),
        ("printer.fill", "Printer"),
        ("lightbulb.fill", "Light bulb"),
        ("drop.fill", "Water drop"),
        ("flame.fill", "Flame"),
        ("washer.fill", "Washing machine"),
        ("sofa.fill", "Sofa"),
        ("hammer.fill", "Hammer"),
        ("person.2.fill", "Two people"),
        ("face.smiling.fill", "Smiling face"),
        ("hare.fill", "Hare"),
        ("tortoise.fill", "Tortoise"),
        ("bird.fill", "Bird"),
        ("ant.fill", "Ant"),
        ("banknote.fill", "Banknote"),
        ("percent", "Percent sign"),
        ("chart.line.uptrend.xyaxis", "Rising chart"),
        ("building.columns.fill", "Bank building"),
        ("briefcase.fill", "Briefcase"),
        ("shield.fill", "Shield"),
        ("sun.max.fill", "Sun"),
        ("beach.umbrella.fill", "Beach umbrella"),
        ("tent.fill", "Tent"),
        ("mountain.2.fill", "Mountains"),
        ("globe.europe.africa.fill", "Globe"),
        ("suitcase.fill", "Suitcase"),
        ("party.popper.fill", "Party popper"),
        ("balloon.fill", "Balloon"),
        ("theatermasks.fill", "Theatre masks"),
        ("paintpalette.fill", "Paint palette"),
        ("guitars.fill", "Guitars"),
        ("popcorn.fill", "Popcorn"),
        ("pencil.and.ruler.fill", "Pencil and ruler"),
        ("bell.fill", "Bell"),
        ("heart.text.square.fill", "Health record"),
        ("hands.sparkles.fill", "Sparkling hands"),
        ("cross.fill", "Medical cross"),
        ("tag.fill", "Price tag")
    ]

    static let symbols: [String] = icons.map(\.symbol)

    /// What VoiceOver calls an icon; the symbol's own name is not words.
    static func name(forSymbol symbol: String) -> String {
        String(localized: icons.first { $0.symbol == symbol }?.name ?? "Icon")
    }
}

extension Color {
    /// Palette colors drawn in another shade than the saved one: as vivid, but easier to tell apart, since the
    /// greens, the blues and the red and pinks sat close together. The saved hex stays the same, so categories
    /// saved before and ones shared between friends change together.
    private static let categoryShades: [String: String] = [
        "2DCB5A": "22C04E", "3D47E0": "5A3FF0", "FF3355": "FF2D3F",
        "C644FC": "C23BFF", "FF4FC4": "FF62C6", "10C9A6": "14CFE0"
    ]

    /// A category's saved color as it is drawn. Every other color is drawn as saved.
    init?(categoryHex hex: String) {
        self.init(hex: Self.categoryShades[hex.uppercased()] ?? hex)
    }

    /// Six hex digits, e.g. "1FA85A".
    init?(hex: String) {
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}
