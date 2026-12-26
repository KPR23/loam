import XCTest
@testable import Loam

@MainActor
final class ShareCategoryTests: XCTestCase {
    let me = TestUser.bob
    let sender = TestUser.alice

    private let senderCoffee = CustomCategory(id: UUID(), ownerId: TestUser.alice, name: "Coffee", symbol: "cup.and.saucer", colorHex: "8B5A2B")
    private let myCafes = CustomCategory(id: UUID(), ownerId: TestUser.bob, name: "Cafes", symbol: "mug", colorHex: "AA6633")
    private let myCoffee = CustomCategory(id: UUID(), ownerId: TestUser.bob, name: " coffee ", symbol: "mug", colorHex: "AA6633")
    private let defaults = UserDefaults(suiteName: "ShareCategoryTests")!

    override func setUp() {
        defaults.removePersistentDomain(forName: "ShareCategoryTests")
    }

    private func expense(
        category: ExpenseCategory = .other,
        custom: CustomCategory? = nil,
        myCategory: SpendCategory? = nil
    ) -> ExpenseRecord {
        ExpenseRecord(
            amountMinor: 2000,
            category: category,
            customCategory: custom,
            title: "Latte",
            paidBy: sender,
            createdBy: sender,
            shares: [
                ExpenseShareRecord(userId: sender, amountMinor: 1000),
                ExpenseShareRecord(
                    userId: me, amountMinor: 1000,
                    category: myCategory?.builtInCategory, customCategory: myCategory?.customCategory
                ),
            ]
        )
    }

    private func resolver(
        options: [SpendCategory] = ExpenseCategory.allCases.map(SpendCategory.builtIn),
        remembered: String? = nil,
        model: SpendCategory? = nil,
        asked: Box = Box()
    ) -> ShareCategoryResolver {
        ShareCategoryResolver(
            options: { _ in options },
            remembered: { _, _ in remembered },
            model: { _, _, _, senderCategory in
                asked.senderCategories.append(senderCategory)
                return model
            }
        )
    }

    private final class Box { var senderCategories: [String] = [] }

    func testEveryoneSeesTheirOwnCategory() {
        let shared = expense(category: .dining, myCategory: .builtIn(.groceries))
        XCTAssertEqual(shared.spendCategory(for: sender), .builtIn(.dining))
        XCTAssertEqual(shared.spendCategory(for: me), .builtIn(.groceries))
        XCTAssertEqual(shared.spendCategory(for: nil), .builtIn(.dining))
    }

    func testAShareWithoutACategoryFallsBackToTheExpenses() {
        XCTAssertEqual(expense(category: .dining).spendCategory(for: me), .builtIn(.dining))
        XCTAssertEqual(expense(custom: senderCoffee).spendCategory(for: me), .custom(senderCoffee))
    }

    func testTheSummaryCountsAShareUnderTheOwnCategory() {
        let shared = expense(category: .dining, myCategory: .builtIn(.groceries))
        let mine = ExpenseStore.makeSummary(expenses: [shared], userId: me)
        XCTAssertEqual(mine.categoryBreakdown.map(\.category), [.builtIn(.groceries)])
        let theirs = ExpenseStore.makeSummary(expenses: [shared], userId: sender)
        XCTAssertEqual(theirs.categoryBreakdown.map(\.category), [.builtIn(.dining)])
    }

    func testACustomShareCategoryIsFiledUnderOther() {
        let share = ExpenseShareRecord(userId: me, amountMinor: 100, category: .dining, customCategory: myCafes)
        XCTAssertEqual(share.category, .other)
        XCTAssertEqual(share.ownCategory, .custom(myCafes))
    }

    func testARememberedCategoryWins() async {
        let asked = Box()
        let picked = await resolver(remembered: ExpenseCategory.shopping.rawValue, asked: asked)
            .resolve(expense(category: .dining), for: me)
        XCTAssertEqual(picked, .builtIn(.shopping))
        XCTAssertTrue(asked.senderCategories.isEmpty)
    }

    func testARememberedCategoryTheMemberNoLongerHasIsIgnored() async {
        let picked = await resolver(remembered: myCafes.id.uuidString).resolve(expense(category: .dining), for: me)
        XCTAssertEqual(picked, .builtIn(.dining))
    }

    func testTheSameBuiltInCategoryNeedsNoModel() async {
        let asked = Box()
        let picked = await resolver(model: .builtIn(.travel), asked: asked).resolve(expense(category: .dining), for: me)
        XCTAssertEqual(picked, .builtIn(.dining))
        XCTAssertTrue(asked.senderCategories.isEmpty)
    }

    func testACustomCategoryWithTheSameNameIsUsed() async {
        let options = ExpenseCategory.allCases.map(SpendCategory.builtIn) + [.custom(myCoffee)]
        let picked = await resolver(options: options).resolve(expense(custom: senderCoffee), for: me)
        XCTAssertEqual(picked, .custom(myCoffee))
    }

    func testTheModelGetsTheSendersCategoryAsAHint() async {
        let asked = Box()
        let options = ExpenseCategory.allCases.map(SpendCategory.builtIn) + [.custom(myCafes)]
        let picked = await resolver(options: options, model: .custom(myCafes), asked: asked)
            .resolve(expense(custom: senderCoffee), for: me)
        XCTAssertEqual(picked, .custom(myCafes))
        XCTAssertEqual(asked.senderCategories, ["Coffee"])
    }

    func testTheModelNamesTheSendersBuiltInCategoryByItsDefaultNameWhateverTheMemberRenamedIt() {
        let customizer = CategoryCustomizer.shared
        let savedStyle = customizer.savedStyle(for: .dining)
        let wasActive = customizer.isActive
        defer {
            customizer.save(savedStyle ?? CategoryStyleOverride(), for: .dining)
            customizer.isActive = wasActive
        }
        customizer.save(CategoryStyleOverride(name: "Eating out"), for: .dining)
        customizer.isActive = true

        XCTAssertEqual(ExpenseCategory.dining.displayName, "Eating out")
        XCTAssertEqual(SpendCategory.builtIn(.dining).sharedLabel, ExpenseCategory.dining.defaultDisplayName)
    }

    func testAnUnsureModelFilesItUnderOther() async {
        let picked = await resolver(model: nil).resolve(expense(custom: senderCoffee), for: me)
        XCTAssertEqual(picked, .builtIn(.other))
    }

    func testTheModelCannotAnswerWithACategoryTheMemberDoesNotHave() async {
        let picked = await resolver(model: .custom(myCafes)).resolve(expense(custom: senderCoffee), for: me)
        XCTAssertEqual(picked, .builtIn(.other))
    }

    func testTheMemoryMatchesCustomNamesLoosely() {
        let memory = ShareCategoryMemory(defaults: defaults)
        memory.remember(.custom(myCafes), forSender: .custom(senderCoffee), userId: me)
        let sameName = CustomCategory(id: UUID(), ownerId: UUID(), name: "  COFFEE", symbol: "x", colorHex: "000000")
        XCTAssertEqual(memory.categoryId(forSender: .custom(sameName), userId: me), myCafes.id.uuidString)
        XCTAssertNil(memory.categoryId(forSender: .builtIn(.dining), userId: me))
        XCTAssertNil(memory.categoryId(forSender: .custom(senderCoffee), userId: sender))
    }
}
