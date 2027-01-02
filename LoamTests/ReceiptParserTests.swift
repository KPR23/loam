import Supabase
import XCTest
@testable import Loam

final class ReceiptParserTests: XCTestCase {
    /// Rows from the top of the page, each a name on the left and an amount on the right, as the recognizer reports them.
    private func page(_ rows: [(String, String?)]) -> [ReceiptTextLine] {
        rows.enumerated().flatMap { index, row -> [ReceiptTextLine] in
            let y = 0.95 - Double(index) * 0.03
            var lines = [ReceiptTextLine(text: row.0, frame: CGRect(x: 0.05, y: y, width: 0.5, height: 0.02))]
            if let amount = row.1 {
                lines.append(ReceiptTextLine(text: amount, frame: CGRect(x: 0.75, y: y + 0.001, width: 0.15, height: 0.02)))
            }
            return lines
        }
    }

    private let calendar = Calendar(identifier: .gregorian)

    func testReadsItemsMerchantDateAndTotalFromAPolishReceipt() {
        let receipt = ReceiptParser.parse(page([
            ("BIEDRONKA", nil),
            ("ul. Długa 5, Kraków", nil),
            ("NIP 123-456-78-90", nil),
            ("2026-11-20 18:42", nil),
            ("PARAGON FISKALNY", nil),
            ("Mleko UHT 3,2%", "3,49 A"),
            ("Chleb wiejski", "6,99 B"),
            ("Jabłka", nil),
            ("1,250 x 4,99", "6,24 B"),
            ("SPRZEDAŻ OPODATKOWANA A", "3,49"),
            ("PTU A 5%", "0,17"),
            ("SUMA PLN", "16,72"),
            ("Karta", "16,72"),
        ]), calendar: calendar)

        XCTAssertEqual(receipt.merchant, "BIEDRONKA")
        XCTAssertEqual(receipt.totalMinor, 1672)
        XCTAssertEqual(receipt.items.map(\.name), ["Mleko UHT 3,2%", "Chleb wiejski", "Jabłka"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [349, 699, 624])
        XCTAssertEqual(receipt.items.last?.quantity, 1.25)
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: receipt.date ?? .distantPast), DateComponents(year: 2026, month: 11, day: 20))
    }

    func testQuantityOnTheSameRowKeepsTheLineTotalAndDropsTheUnitPriceFromTheName() {
        let receipt = ReceiptParser.parse(page([("COLA ZERO 2 x 4,50", "9,00 C")]))
        XCTAssertEqual(receipt.items.count, 1)
        XCTAssertEqual(receipt.items.first?.name, "Cola zero")
        XCTAssertEqual(receipt.items.first?.amountMinor, 900)
        XCTAssertEqual(receipt.items.first?.quantity, 2)
    }

    func testDiscountsAndLinesAfterTheTotalAreNotItems() {
        let receipt = ReceiptParser.parse(page([
            ("Coffee", "4.50"),
            ("Discount", "-1.00"),
            ("Total", "3.50"),
            ("Thank you", "9.99"),
        ]))
        XCTAssertEqual(receipt.items.map(\.name), ["Coffee"])
        XCTAssertEqual(receipt.totalMinor, 350)
    }

    func testLaterTotalWinsOverSubtotal() {
        let receipt = ReceiptParser.parse(page([
            ("Pasta", "10.00"),
            ("Subtotal", "10.00"),
            ("Service", "1.00"),
            ("Amount due", "11.00"),
        ]))
        XCTAssertEqual(receipt.totalMinor, 1100)
    }

    func testTextOnTheSameLineOfPaperIsOneRowEvenWhenRecognizedApart() {
        let rows = ReceiptParser.layout(of: page([("Bread", "2,00"), ("Milk", "3,00")])).map(\.text)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first, "Bread  2,00")
    }

    func testAPageWithoutAmountsIsEmpty() {
        XCTAssertTrue(ReceiptParser.parse(page([("Hello", nil), ("World", nil)])).isEmpty)
    }

    func testReadsABiedronkaReceiptWithDiscountsAndDeposits() {
        let receipt = ReceiptParser.parse(page([
            ("BIEDRONKA", nil),
            ("PARAGON FISKALNY", nil),
            ("Nazwa PTU Ilość x Cena", "Wartość"),
            ("Szynka WpVAC b.k.kg  0,535 x 49,99", "26,74 C"),
            ("OPUST", "-1,85"),
            (" ", "24,89"),
            ("Banan Luz  C  0,720 x 6,99", "5,03 C"),
            ("0PUST", "1,44"),
            (" ", "3,59"),
            ("MASŁO EXTRA 200G  A  2 x 8,99", "17,98 A"),
            ("Rabat", "7,00-"),
            ("Płyn do naczyń  A  1 x 12,99", "12,99 A"),
            ("OPUSTY ŁĄCZNIE", "10,29"),
            ("Sprzedaż opodatkowana A", "23,97"),
            ("Sp: A=23,97 B=0,00 C=28,48", nil),
            ("Suma PTU", "5,84"),
            ("SUMA PLN", "52,45"),
            ("Opakowania zwrotne", nil),
            ("Butelka zwrotna  3,000 x 0,50", "1,50"),
            ("DO ZAPŁATY", "53,95 PLN"),
            ("Karta VISA", "53,95"),
            ("RESZTA PLN", "0,00"),
        ]), calendar: calendar)

        XCTAssertEqual(receipt.items.map(\.name), ["Szynka WpVAC b.k.", "Banan Luz", "Masło extra 200g", "Płyn do naczyń"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [2489, 359, 1098, 1299])
        XCTAssertEqual(receipt.depositMinor, 150)
        XCTAssertEqual(receipt.items.first?.quantity, 0.535)
        XCTAssertEqual(receipt.totalMinor, 5395)
        XCTAssertTrue(receipt.isReconciled)
    }

    func testACyrillicLookalikeTaxLetterIsNotPartOfTheName() {
        let receipt = ReceiptParser.parse(page([("Banan Luz  \u{0441} 0,720 x6,99", "5,03\u{0421}")]))
        XCTAssertEqual(receipt.items.map(\.name), ["Banan Luz"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [503])
    }

    /// Rows with a name starting `indent` characters in, and a price in the right column.
    private func indented(_ rows: [(Int, String, String?)]) -> [ReceiptTextLine] {
        rows.enumerated().flatMap { index, row -> [ReceiptTextLine] in
            let y = 0.95 - Double(index) * 0.03
            let name = CGRect(x: 0.05 + Double(row.0) * 0.012, y: y, width: Double(row.1.count) * 0.012, height: 0.02)
            var lines = [ReceiptTextLine(text: row.1, frame: name)]
            if let amount = row.2 {
                lines.append(ReceiptTextLine(text: amount, frame: CGRect(x: 0.8, y: y, width: 0.1, height: 0.02)))
            }
            return lines
        }
    }

    func testIndentedRowsBelongToTheItemAbove() {
        let receipt = ReceiptParser.parse(indented([
            (0, "Napój gazowany  1 x 4,99", "4,99 A"),
            (3, "Opakowanie zwrotne", nil),
            (3, "Puszka kaucja  1 x 0,50", "0,50"),
            (0, "Sok jabłkowy", "6,00 A"),
            (3, "Obniżka ceny", "-1,00"),
            (3, "Butelka kaucja", "0,50"),
            (0, "Chleb", "5,00 B"),
            (0, "DO ZAPŁATY", "15,99"),
        ]))
        XCTAssertEqual(receipt.items.map(\.name), ["Napój gazowany", "Sok jabłkowy", "Chleb"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [549, 550, 500])
        XCTAssertTrue(receipt.isReconciled)
    }

    func testDepositsListedUnderTheSumAreNeverItems() {
        let receipt = ReceiptParser.parse(indented([
            (0, "Szynka WpVAC  0,535 x 49,99", "26,74 C"),
            (0, "OPUST", "-1,85"),
            (0, "Banan Luz  0,720 x 6,99", "5,03 C"),
            (0, "OPUST", "-1,44"),
            (0, "MasloExtra200g  2 x 8,99", "17,98 C"),
            (0, "OPUST", "-7,00"),
            (0, "PlynDoNaczyn  1 x 12,99", "12,99 A"),
            (0, "Chleb  1 x 9,23", "9,23 B"),
            (0, "SUMA PLN", "61,68"),
            (0, "Opakowania zwrotne", nil),
            (3, "Puszka kaucja  3,000 x 0,50", "1,50"),
            (0, "DO ZAPŁATY", "63,18 PLN"),
            (0, "Karta VISA", "63,18"),
            (0, "RESZTA PLN", "0,00"),
        ]))
        XCTAssertEqual(receipt.totalMinor, 6318)
        XCTAssertEqual(receipt.items.map(\.name), ["Szynka WpVAC", "Banan Luz", "MasloExtra200g", "PlynDoNaczyn", "Chleb"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [2489, 359, 1098, 1299, 923])
        // What the form shows as Unlisted.
        XCTAssertEqual(6318 - receipt.itemsMinor, 150)
        XCTAssertEqual(receipt.depositMinor, 150)
        XCTAssertTrue(receipt.isReconciled)
    }

    func testADepositRightUnderAProductIsPartOfItEvenWithoutAnIndent() {
        let receipt = ReceiptParser.parse(rows: [
            "Cola  4,99", "Puszka kaucja  1 x 0,50  0,50", "Chleb  5,00",
            "Opakowania zwrotne", "Butelka zwrotna  2 x 0,50  1,00", "DO ZAPŁATY  11,49",
        ])
        XCTAssertEqual(receipt.items.map(\.name), ["Cola", "Chleb"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [549, 600])
        XCTAssertEqual(receipt.depositMinor, 0)
        XCTAssertTrue(receipt.isReconciled)
    }

    func testAHeadingsFigureIsNotCountedBesideItsLines() {
        let receipt = ReceiptParser.parse(rows: [
            "Woda  2,00", "SUMA PLN  2,00", "Opakowania zwrotne  1,50", "Puszka  3 x 0,50  1,50", "DO ZAPŁATY  3,50",
        ])
        XCTAssertEqual(receipt.items.map(\.name), ["Woda"])
        XCTAssertEqual(receipt.depositMinor, 150)
        XCTAssertTrue(receipt.isReconciled)
    }

    func testWrappingSomethingIsNotADeposit() {
        let receipt = ReceiptParser.parse(rows: ["Kubek  20,00", "Opakowanie prezentowe  5,00", "DO ZAPŁATY  25,00"])
        XCTAssertEqual(receipt.items.map(\.name), ["Kubek", "Opakowanie prezentowe"])
    }

    func testAnIndentedPriceLineStillBelongsToItsOwnName() {
        let receipt = ReceiptParser.parse(indented([
            (0, "Chleb", "5,00 B"),
            (0, "Jabłka", nil),
            (3, "1,250 x 4,99", "6,24 B"),
        ]))
        XCTAssertEqual(receipt.items.map(\.name), ["Chleb", "Jabłka"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [500, 624])
    }

    func testDiscountAndTotalFiguresOnTheirOwnRows() {
        let receipt = ReceiptParser.parse(rows: ["Ser gouda  1 x 9,99  9,99 C", "OPUST", "-2,00", "7,99", "DO ZAPŁATY", "7,99 PLN"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [799])
        XCTAssertTrue(receipt.isReconciled)
    }

    func testLineIsWorkedOutWhenOnlyTheUnitPriceIsOnItsRow() {
        let receipt = ReceiptParser.parse(rows: ["Banan Luz C  0,535 x 6,99", "3,74 C", "SUMA PLN  3,74"])
        XCTAssertEqual(receipt.items.map(\.name), ["Banan Luz"])
        XCTAssertTrue(receipt.isReconciled)
    }

    func testDepositsUnderTheSumAreAddedWhenThereIsNoToPayRow() {
        let receipt = ReceiptParser.parse(rows: ["Woda  2,00", "SUMA PLN  2,00", "Opakowania zwrotne", "Butelka  1 x 0,50  0,50"])
        XCTAssertEqual(receipt.totalMinor, 250)
        XCTAssertEqual(receipt.items.map(\.name), ["Woda"])
        XCTAssertTrue(receipt.isReconciled)
    }

    func testARepeatedFigureIsDroppedWhenThatMakesTheItemsAddUp() {
        let receipt = ReceiptParser.parse(rows: ["Kawa  12,00", "Kawa po  12,00", "SUMA PLN  12,00"])
        XCTAssertEqual(receipt.items.map(\.name), ["Kawa"])
    }

    func testTwoThingsAtTheSamePriceAreBothKept() {
        let receipt = ReceiptParser.parse(rows: ["Kawa  12,00", "Herbata  12,00", "DO ZAPŁATY  12,00"])
        XCTAssertEqual(receipt.items.map(\.name), ["Kawa", "Herbata"])
    }

    func testThousandsWrittenWithASpaceAreReadWhole() {
        let receipt = ReceiptParser.parse(rows: ["Telewizor  1 234,56", "Pampers 4 120,00", "DO ZAPŁATY 1 354,56 PLN"])
        XCTAssertEqual(receipt.items.map(\.name), ["Telewizor", "Pampers"])
        XCTAssertEqual(receipt.items.map(\.amountMinor), [123456, 12000])
        XCTAssertEqual(receipt.totalMinor, 135456)
    }

    func testADiscountThatRemovesTheItemForgetsItsDepositHeading() {
        let receipt = ReceiptParser.parse(rows: [
            "Cola  1,00", "Opakowania zwrotne  0,50", "OPUST  -2,00", "Butelka zwrotna  0,50", "DO ZAPŁATY  0,50",
        ])
        XCTAssertTrue(receipt.items.isEmpty)
    }

    func testIndentedLinesReplaceAPricedHeadingsFigureAndThenAddUp() {
        let receipt = ReceiptParser.parse(indented([
            (0, "Cola", "4,99 A"),
            (0, "Opakowania zwrotne", "1,00"),
            (3, "Puszka kaucja", "0,50"),
            (3, "Butelka kaucja", "0,50"),
            (0, "DO ZAPŁATY", "5,99"),
        ]))
        XCTAssertEqual(receipt.items.map(\.amountMinor), [599])
        XCTAssertTrue(receipt.isReconciled)
    }

    func testAnItemLeftWithNoPriceIsDropped() {
        let receipt = ReceiptParser.parse(indented([
            (0, "Zwrot", "2,00 A"),
            (3, "Korekta ceny", "-3,00"),
            (0, "Chleb", "5,00 B"),
        ]))
        XCTAssertEqual(receipt.items.map(\.name), ["Chleb"])
    }

    func testProductsThatContainPaymentWordsAreStillItems() {
        let receipt = ReceiptParser.parse(rows: ["Sumak mielony  4,00", "Cashew solone  9,00"])
        XCTAssertEqual(receipt.items.count, 2)
    }

    func testATotalThatIncludesTaxIsTheTotal() {
        for label in ["TOTAL incl. VAT", "Suma brutto"] {
            let receipt = ReceiptParser.parse(rows: ["Coffee  10.00", "VAT 20%  2.00", "\(label)  12.00"])
            XCTAssertEqual(receipt.totalMinor, 1200, label)
            XCTAssertEqual(receipt.items.map(\.name), ["Coffee"], label)
        }
    }

    func testAQuantityRowIsAnItemEvenWhenItsNameStartsLikeALabel() {
        let receipt = ReceiptParser.parse(rows: ["Karta pamięci  1 x 29,99  29,99 A", "Total pasta  1 x 9,99  9,99 A"])
        XCTAssertEqual(receipt.items.map(\.name), ["Karta pamięci", "Total pasta"])
        XCTAssertNil(receipt.totalMinor)
    }

    func testAReceiptFromThisMorningKeepsItsDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Warsaw"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9)))
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12)))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: noon))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: noon))
        XCTAssertEqual(ParsedReceipt(date: noon).spendDate(now: now, calendar: calendar), now)
        XCTAssertEqual(ParsedReceipt(date: yesterday).spendDate(now: now, calendar: calendar), yesterday)
        XCTAssertNil(ParsedReceipt(date: tomorrow).spendDate(now: now, calendar: calendar))
        XCTAssertNil(ParsedReceipt().spendDate(now: now, calendar: calendar))
    }

    func testItemsPastTheLimitAreCounted() {
        var draft = ItemSplitDraft()
        draft.items = (0..<99).map { ExpenseItemRecord(name: "Item \($0)", amountMinor: 1) }
        let scanned = ParsedReceipt(items: [.init(name: "A", amountMinor: 1), .init(name: "B", amountMinor: 1)])
        XCTAssertEqual(draft.addScannedItems(scanned), 1)
        XCTAssertEqual(draft.items.count, ItemSplitDraft.maxItems)
    }

    func testTheServersAnswerBecomesAReceiptDatedAtNoon() throws {
        let json = #"{"merchant":"Biedronka","date":"2026-12-05","totalMinor":549,"reconciled":true,"#
            + #""items":[{"name":"Napój","quantity":null,"amountMinor":549}]}"#
        let response = try JSONDecoder().decode(ReceiptRemoteReader.Response.self, from: Data(json.utf8))
        let receipt = response.receipt(calendar: calendar)
        XCTAssertEqual(receipt.merchant, "Biedronka")
        XCTAssertEqual(receipt.items, [.init(name: "Napój", amountMinor: 549, quantity: nil)])
        XCTAssertTrue(receipt.isReconciled)
        let withDeposit = #"{"totalMinor":699,"depositMinor":150,"items":[{"name":"Napój","amountMinor":549}]}"#
        XCTAssertTrue(try JSONDecoder().decode(ReceiptRemoteReader.Response.self, from: Data(withDeposit.utf8))
            .receipt(calendar: calendar).isReconciled)
        XCTAssertEqual(
            calendar.dateComponents([.year, .month, .day, .hour], from: try XCTUnwrap(receipt.date)),
            DateComponents(year: 2026, month: 12, day: 5, hour: 12)
        )
    }

    func testWhichReadingIsUsed() {
        let adds = ParsedReceipt(merchant: "Local", totalMinor: 5, items: [.init(name: "L", amountMinor: 5)])
        let off = ParsedReceipt(merchant: "Local", totalMinor: 9, items: [.init(name: "L", amountMinor: 5)])
        let remoteAdds = ParsedReceipt(totalMinor: 7, items: [.init(name: "R", amountMinor: 7)])
        let remoteOff = ParsedReceipt(totalMinor: 9, items: [.init(name: "R", amountMinor: 7)])
        func name(_ local: ParsedReceipt, _ remote: ParsedReceipt?) -> String? {
            ReceiptRemoteReader.preferred(local: local, remote: remote).items.first?.name
        }
        XCTAssertEqual(name(adds, remoteAdds), "R")
        XCTAssertEqual(name(adds, nil), "L")
        XCTAssertEqual(name(off, ParsedReceipt()), "L")
        XCTAssertEqual(name(adds, remoteOff), "L")
        XCTAssertEqual(name(off, remoteOff), "R")
        XCTAssertEqual(ReceiptRemoteReader.preferred(local: adds, remote: remoteAdds).merchant, "Local")
    }

    func testTheUploadedPhotoIsScaledDown() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 3600), format: format).image { _ in }
        let sent = try XCTUnwrap(ReceiptRemoteReader.jpeg(photo).flatMap(UIImage.init(data:)))
        XCTAssertEqual(sent.size, CGSize(width: 600, height: 1800))
    }

    func testTheDailyLimitAndAFailedPageLeaveTheReceiptToTheDevice() {
        let page = ReceiptRemoteReader.Outcome.read(ParsedReceipt(items: [.init(name: "Tea", amountMinor: 350)]))
        guard case .read(let both) = ReceiptRemoteReader.joined([page, page]) else { return XCTFail("Not joined") }
        XCTAssertEqual(both.items.count, 2)
        guard case .unavailable = ReceiptRemoteReader.joined([page, .unavailable("timeout")]) else { return XCTFail("A page was lost") }
        guard case .limitReached = ReceiptRemoteReader.joined([.unavailable("timeout"), .limitReached]) else { return XCTFail("Limit lost") }
        guard case .limitReached = ReceiptRemoteReader.outcome(for: FunctionsError.httpError(code: 429, data: Data()))
        else { return XCTFail("Status misread") }
        guard case .unavailable("server error 503") = ReceiptRemoteReader.outcome(for: FunctionsError.httpError(code: 503, data: Data())),
              case .unavailable("offline") = ReceiptRemoteReader.outcome(for: URLError(.notConnectedToInternet))
        else { return XCTFail("Reason misread") }
        let adds = ParsedReceipt(totalMinor: 350, items: [.init(name: "Tea", amountMinor: 350)])
        var short = adds
        short.totalMinor = 400
        XCTAssertEqual(ReceiptRemoteReader.rejection(local: adds, remote: short), "AI result didn't match the total")
        XCTAssertEqual(ReceiptRemoteReader.rejection(local: adds, remote: ParsedReceipt()), "AI found no items")
        XCTAssertNil(ReceiptRemoteReader.rejection(local: short, remote: adds))
    }

    func testScannedItemsReplaceBlankRowsAndAreMarkedAsScanned() {
        var draft = ItemSplitDraft()
        draft.items = [ExpenseItemRecord(name: "", amountMinor: 0), ExpenseItemRecord(name: "Tea", amountMinor: 300)]
        draft.addScannedItems(ParsedReceipt(items: [.init(name: "Coffee", amountMinor: 450, quantity: 2)]))
        XCTAssertEqual(draft.items.map(\.name), ["Tea", "Coffee"])
        XCTAssertEqual(draft.items.last?.source, .scan)
        XCTAssertEqual(draft.items.last?.quantity, 2)
        XCTAssertEqual(draft.mode, .items)
    }
}

final class ScanRenewalTests: XCTestCase {
    func testMonthlyResetIncludesLeapDayAndStartsANewPeriodAtMidnight() throws {
        let february = try Date("2028-02-01T00:00:00Z", strategy: .iso8601)
        let march = try Date("2028-03-01T00:00:00Z", strategy: .iso8601)

        XCTAssertEqual(ScanRenewal.nextReset(after: february.addingTimeInterval(-1), monthly: true), february)
        XCTAssertEqual(ScanRenewal.nextReset(after: february, monthly: true), march)
    }

    func testDailyResetUsesUTCMidnightAcrossNewYear() throws {
        let evening = try Date("2026-12-31T19:00:00Z", strategy: .iso8601)
        let midnight = try Date("2027-01-01T00:00:00Z", strategy: .iso8601)

        XCTAssertEqual(ScanRenewal.nextReset(after: evening, monthly: false), midnight)
        XCTAssertEqual(ScanRenewal.nextReset(after: midnight, monthly: false), midnight.addingTimeInterval(86_400))
    }
}
