import XCTest
@testable import Loam

/// Pins the JSON shapes exchanged with PostgREST and the SQL functions.
final class WireFormatTests: LocalStorageTestCase {
    private func json(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(text.utf8))
    }

    func testNilNoteIsEncodedAsExplicitNullForPostgRESTFunctionResolution() throws {
        let params = CreateRepaymentParams(
            toUserId: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!,
            amountMinor: 100,
            currency: "EUR",
            note: nil,
            paidAt: "2026-09-17",
            operationId: UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!
        )

        let data = try JSONEncoder().encode(params)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertTrue(payload.keys.contains("p_note"))
        XCTAssertTrue(payload["p_note"] is NSNull)
        XCTAssertEqual(payload["p_amount_minor"] as? Int, 100)
        XCTAssertEqual(payload["p_currency"] as? String, "EUR")
    }

    func testExpenseRowDecodesWithNestedShares() throws {
        let row = try decode(ExpenseDTO.self, """
        {"id":"\(UUID())","amount_minor":1000,"currency":"PLN","category":"dining","title":"Dinner","note":null,
         "spent_at":"2026-09-07","paid_by":"\(TestUser.alice)","created_by":"\(TestUser.alice)","version":3,
         "recurring_id":null,"expense_share":[
           {"user_id":"\(TestUser.alice)","amount_minor":600,"status":"accepted"},
           {"user_id":"\(TestUser.bob)","amount_minor":400,"status":"pending","accepted_via_trust":false}]}
        """)

        let record = try XCTUnwrap(row.toRecord())
        XCTAssertEqual(record.spentAt, day(2026, 9, 7))
        XCTAssertEqual(record.version, 3)
        XCTAssertEqual(record.shareStatus(for: TestUser.bob), .pending)
        XCTAssertEqual(record.acceptedShareMinor(for: TestUser.alice), 600)
    }

    func testLegacyRowsDefaultShareStatusToAccepted() throws {
        let share = try decode(ExpenseShareDTO.self, #"{"user_id":"\#(TestUser.bob)","amount_minor":400}"#)
        XCTAssertEqual(share.toRecord().status, .accepted)
    }

    func testRowWithUnreadableDateIsSkipped() throws {
        var row = try decode(ExpenseDTO.self, """
        {"amount_minor":1,"currency":"PLN","category":"other","spent_at":"2026-09-07",
         "paid_by":"\(TestUser.alice)","created_by":"\(TestUser.alice)"}
        """)
        row.spentAt = "yesterday"
        XCTAssertNil(row.toRecord())
    }

    func testSavedExpenseUsesServerKeysAndCalendarDates() throws {
        var expense = personalExpense(1250, spentAt: day(2026, 9, 7))
        expense.recurringId = UUID()
        let payload = try json(ExpenseInsertDTO(from: expense))

        XCTAssertTrue(Set(["id", "amount_minor", "currency", "category", "spent_at", "paid_by", "recurring_id", "shares"]).isSubset(of: payload.keys))
        XCTAssertEqual(payload["spent_at"] as? String, "2026-09-07")
        XCTAssertEqual(payload["amount_minor"] as? Int, 1250)
        XCTAssertEqual(payload["category"] as? String, "groceries")
        let shares = try XCTUnwrap(payload["shares"] as? [[String: Any]])
        XCTAssertEqual(shares.first?["amount_minor"] as? Int, 1250)
        XCTAssertEqual(shares.first?["user_id"] as? String, TestUser.alice.uuidString)
        XCTAssertNil(payload["created_by"], "The server assigns the creator")
        XCTAssertNil(payload["status"], "The server assigns consent")
    }

    func testCustomCategoryIsEmbeddedOnReadAndSentAsAnIdOnSave() throws {
        let categoryId = UUID()
        let row = try decode(ExpenseDTO.self, """
        {"id":"\(UUID())","amount_minor":1000,"currency":"PLN","category":"other","spent_at":"2026-09-07",
         "paid_by":"\(TestUser.alice)","created_by":"\(TestUser.alice)","expense_share":[],
         "custom_category":{"id":"\(categoryId)","owner_id":"\(TestUser.alice)","name":"Pets","symbol":"pawprint.fill","color_hex":"9C7A55"}}
        """)
        let record = try XCTUnwrap(row.toRecord())
        XCTAssertEqual(record.spendCategory.displayName, "Pets")
        XCTAssertEqual(record.displayTitle, "Pets")
        XCTAssertEqual(try json(ExpenseInsertDTO(from: record))["custom_category_id"] as? String, categoryId.uuidString)

        // Without one the key is still sent, so the server clears a custom category instead of keeping it.
        let payload = try json(ExpenseInsertDTO(from: personalExpense(100)))
        XCTAssertTrue(payload["custom_category_id"] is NSNull)
        let rule = RecurringRuleRecord(ownerUserId: TestUser.alice, amountMinor: 100, category: .other, intervalUnit: .month, startDate: day(2026, 1, 1))
        XCTAssertTrue(try json(RecurringRuleInsertDTO(from: rule))["custom_category_id"] is NSNull)
    }

    func testMerchantIsReadAndAlwaysSentOnSave() throws {
        let row = try decode(ExpenseDTO.self, """
        {"id":"\(UUID())","amount_minor":1000,"currency":"PLN","category":"groceries","spent_at":"2026-09-07",
         "paid_by":"\(TestUser.alice)","created_by":"\(TestUser.alice)","expense_share":[],
         "title":null,"merchant":"Żabka","merchant_corrected_by_ai":true}
        """)
        let record = try XCTUnwrap(row.toRecord())
        XCTAssertEqual(record.merchant, "Żabka")
        XCTAssertEqual(record.displayTitle, "Żabka")
        XCTAssertTrue(record.displayTitleCorrectedByAI)
        XCTAssertNil(record.merchantSubtitle)
        XCTAssertEqual(try json(ExpenseInsertDTO(from: record))["merchant"] as? String, "Żabka")

        // Without one the key is still sent, so the server clears the merchant instead of keeping it.
        XCTAssertTrue(try json(ExpenseInsertDTO(from: personalExpense(100)))["merchant"] is NSNull)
        var rule = RecurringRuleRecord(ownerUserId: TestUser.alice, amountMinor: 100, category: .other, intervalUnit: .month, startDate: day(2026, 1, 1))
        XCTAssertTrue(try json(RecurringRuleInsertDTO(from: rule))["merchant"] is NSNull)
        rule.merchant = "Netflix"
        XCTAssertEqual(try json(RecurringRuleInsertDTO(from: rule))["merchant"] as? String, "Netflix")
        XCTAssertEqual(rule.displayTitle, "Netflix")
    }

    func testItemsAreReadInOrderAndAlwaysSentOnSave() throws {
        let beer = UUID(), chips = UUID()
        let row = try decode(ExpenseDTO.self, """
        {"id":"\(UUID())","amount_minor":1000,"currency":"PLN","category":"groceries","spent_at":"2026-09-07",
         "paid_by":"\(TestUser.alice)","created_by":"\(TestUser.alice)","expense_share":[],
         "expense_item":[
          {"id":"\(chips)","expense_id":"\(UUID())","position":1,"name":"Chips","amount_minor":200,"assignee_ids":null,"quantity":null,"source":"manual"},
          {"id":"\(beer)","expense_id":"\(UUID())","position":0,"name":"Beer","amount_minor":400,"assignee_ids":["\(TestUser.bob)"],"quantity":2,"source":"scan"}]}
        """)
        let record = try XCTUnwrap(row.toRecord())
        XCTAssertEqual(record.items.map(\.name), ["Beer", "Chips"])
        XCTAssertEqual(record.items.first?.assigneeIds, [TestUser.bob])
        XCTAssertEqual(record.items.first?.quantity, 2)
        XCTAssertEqual(record.items.first?.source, .scan)
        XCTAssertNil(record.items.last?.assigneeIds)
        XCTAssertEqual(record.unlistedMinor, 400)

        let payload = try json(ExpenseInsertDTO(from: record))
        let sent = try XCTUnwrap(payload["items"] as? [[String: Any]])
        XCTAssertEqual(sent.map { $0["name"] as? String }, ["Beer", "Chips"])
        XCTAssertEqual(sent.first?["amount_minor"] as? Int, 400)
        XCTAssertEqual(sent.first?["assignee_ids"] as? [String], [TestUser.bob.uuidString])
        XCTAssertEqual(sent.first?["source"] as? String, "scan")

        // Without items the key is still sent, so the server clears them instead of keeping them.
        XCTAssertEqual(try XCTUnwrap(json(ExpenseInsertDTO(from: personalExpense(100)))["items"] as? [Any]).count, 0)
        // A row from a server without the table has none.
        let old = try decode(ExpenseDTO.self, """
        {"id":"\(UUID())","amount_minor":1000,"currency":"PLN","category":"groceries","spent_at":"2026-09-07",
         "paid_by":"\(TestUser.alice)","created_by":"\(TestUser.alice)"}
        """)
        XCTAssertEqual(try XCTUnwrap(old.toRecord()).items, [])
    }

    func testSavedCopiesFromBeforeItemsStillDecode() throws {
        var record = personalExpense(900)
        record.items = [ExpenseItemRecord(name: "Milk", amountMinor: 300, assigneeIds: [TestUser.alice], quantity: 1.5)]
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(ExpenseRecord.self, from: data).items, record.items)

        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        stored.removeValue(forKey: "items")
        let decoded = try JSONDecoder().decode(ExpenseRecord.self, from: JSONSerialization.data(withJSONObject: stored))
        XCTAssertEqual(decoded.items, [])
        XCTAssertEqual(decoded.id, record.id)

        let item = try decode(ExpenseItemRecord.self, #"{"id":"\#(UUID())","name":"Tea","amountMinor":150}"#)
        XCTAssertNil(item.assigneeIds)
        XCTAssertEqual(item.source, .manual)
    }

    func testEditProposalItemsAreOptional() throws {
        let base = """
        {"expense_id":"\(UUID())","proposed_by":"\(TestUser.bob)","status":"pending","amount_minor":900,"category":"dining",
         "spent_at":"2026-09-07","paid_by":"\(TestUser.alice)","shares":[{"user_id":"\(TestUser.alice)","amount_minor":900}]
        """
        XCTAssertNil(try XCTUnwrap(decode(ExpenseEditProposalDTO.self, base + "}").toRecord()).items)
        let withItems = try decode(ExpenseEditProposalDTO.self, base + #","items":[{"id":"\#(UUID())","name":"Tea","amount_minor":50}]}"#)
        XCTAssertEqual(try XCTUnwrap(withItems.toRecord()).items?.map(\.name), ["Tea"])
    }

    func testTitleComesFirstAndTheMerchantShowsUnderIt() {
        var expense = personalExpense(100)
        XCTAssertEqual(expense.displayTitle, ExpenseCategory.groceries.displayName)
        expense.merchant = "  Biedronka "
        XCTAssertEqual(expense.displayTitle, "Biedronka")
        XCTAssertNil(expense.merchantSubtitle)
        expense.title = "Zakupy"
        XCTAssertEqual(expense.displayTitle, "Zakupy")
        XCTAssertEqual(expense.merchantSubtitle, "Biedronka")
        expense.title = "biedronka"
        XCTAssertNil(expense.merchantSubtitle, "A title that only repeats the merchant doesn't show it twice")
    }

    func testRecurringRuleRoundTripsThroughTheServerShape() throws {
        let rule = RecurringRuleRecord(
            ownerUserId: TestUser.alice,
            amountMinor: 5000,
            category: .housing,
            title: "Rent",
            intervalUnit: .month,
            intervalCount: 1,
            startDate: day(2026, 1, 31),
            endDate: day(2026, 12, 31),
            nextOccurrence: day(2026, 2, 28),
            skippedDates: [day(2026, 3, 31)]
        )
        let payload = try json(RecurringRuleInsertDTO(from: rule))
        XCTAssertEqual(payload["interval_unit"] as? String, "month")
        XCTAssertEqual(payload["start_date"] as? String, "2026-01-31")
        XCTAssertEqual(payload["next_occurrence"] as? String, "2026-02-28")
        XCTAssertEqual(payload["skipped_dates"] as? [String], ["2026-03-31"])

        let decoded = try JSONDecoder().decode(RecurringRuleDTO.self, from: JSONEncoder().encode(RecurringRuleInsertDTO(from: rule)))
        let record = try XCTUnwrap(decoded.toRecord())
        XCTAssertEqual(record.startDate, rule.startDate)
        XCTAssertEqual(record.endDate, rule.endDate)
        XCTAssertEqual(record.nextOccurrence, rule.nextOccurrence)
        XCTAssertEqual(record.skippedDates, rule.skippedDates)
        XCTAssertEqual(record.shares.map(\.amountMinor), [5000])
    }

    func testRecurringRuleFromAnOlderServerStartsAtItsNextOccurrence() throws {
        let row = try decode(RecurringRuleDTO.self, """
        {"id":"\(UUID())","owner_user_id":"\(TestUser.alice)","paid_by":"\(TestUser.alice)","shares":[],
         "amount_minor":100,"currency":"PLN","category":"other","interval_unit":"week","interval_count":2,
         "next_occurrence":"2026-09-10","is_active":true,"failure":"Partner left"}
        """)
        let record = try XCTUnwrap(row.toRecord())
        XCTAssertEqual(record.startDate, day(2026, 9, 10))
        XCTAssertEqual(record.generationFailure, "Partner left")

        var unknownUnit = row
        unknownUnit.intervalUnit = "fortnight"
        XCTAssertNil(unknownUnit.toRecord())
    }

    func testEditProposalRowDecodes() throws {
        let row = try decode(ExpenseEditProposalDTO.self, """
        {"expense_id":"\(UUID())","base_version":4,"proposed_by":"\(TestUser.bob)","status":"pending",
         "amount_minor":900,"category":"dining","spent_at":"2026-09-07","paid_by":"\(TestUser.alice)",
         "shares":[{"user_id":"\(TestUser.alice)","amount_minor":450},{"user_id":"\(TestUser.bob)","amount_minor":450}],
         "message":"Tip was smaller"}
        """)
        let proposal = try XCTUnwrap(row.toRecord())
        XCTAssertEqual(proposal.baseVersion, 4)
        XCTAssertEqual(proposal.shares.map(\.amountMinor), [450, 450])
        XCTAssertEqual(proposal.spentAt, day(2026, 9, 7))
    }

    func testSettlementEncodesEveryArgumentTheServerExpects() throws {
        let repayment = PendingRepayment(personId: TestUser.bob, isReceived: false, amountMinor: 39_400, currencyCode: "pln", note: nil, paidAt: day(2026, 9, 17))
        let settlement = Settlement(netMinor: -39_350, balances: [Money(amountMinor: -10_000, currencyCode: "EUR")])
        let data = try JSONEncoder().encode(SettleBalanceParams(repayment, settlement: settlement))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(payload.keys), [
            "p_person_id", "p_is_received", "p_amount_minor", "p_currency", "p_net_minor", "p_balances", "p_note", "p_paid_at", "p_operation_id",
        ])
        XCTAssertTrue(payload["p_note"] is NSNull)
        XCTAssertEqual(payload["p_currency"] as? String, "PLN")
        XCTAssertEqual(payload["p_net_minor"] as? Int, -39_350)
        let balances = try XCTUnwrap(payload["p_balances"] as? [[String: Any]])
        XCTAssertEqual(balances.first?["currency"] as? String, "EUR")
        XCTAssertEqual(balances.first?["amount_minor"] as? Int, -10_000)
    }

    func testBalanceHistoryDecodesServerKeys() throws {
        let entries = try JSONDecoder().decode([BalanceHistoryEntry].self, from: Data("""
        [{"id":"\(UUID())","kind":"repayment","title":"Cash","amount_minor":-500,"occurred_at":0,"status":null,"currency":"PLN"}]
        """.utf8))
        XCTAssertEqual(entries.first?.kind, .repayment)
        XCTAssertEqual(entries.first?.amountMinor, -500)
        XCTAssertEqual(entries.first?.currencyCode, "PLN")
        XCTAssertEqual(entries.first?.isRefunded, false)

        let purchase = try JSONDecoder().decode([BalanceHistoryEntry].self, from: Data("""
        [{"id":"\(UUID())","kind":"purchase","title":"groceries","amount_minor":900,"occurred_at":0,"status":"accepted","currency":"EUR","category":"groceries","is_refunded":true}]
        """.utf8))
        XCTAssertEqual(purchase.first?.currencyCode, "EUR")
        XCTAssertEqual(purchase.first?.category, .groceries)
        XCTAssertEqual(purchase.first?.displayTitle, "Groceries")
        XCTAssertEqual(purchase.first?.isRefunded, true)
        XCTAssertFalse(purchase.first?.countsTowardBalance ?? true)
    }

    func testExpenseRowDecodesRefundedAt() throws {
        let row = try decode(ExpenseDTO.self, """
        {"id":"\(UUID())","amount_minor":1000,"currency":"PLN","category":"dining","spent_at":"2026-09-07",
         "paid_by":"\(TestUser.alice)","created_by":"\(TestUser.alice)","version":2,
         "refunded_at":1788868800,"expense_share":[]}
        """)
        let record = try XCTUnwrap(row.toRecord())
        XCTAssertTrue(record.isRefunded)
        XCTAssertEqual(record.acceptedShareMinor(for: TestUser.alice), 0)
    }

    func testBalanceHistoryPurchaseCountsOnlyOnceThePayerHasAcceptedToo() throws {
        func purchase(status: String, payerStatus: String?) throws -> BalanceHistoryEntry {
            let payer = payerStatus.map { #","payer_status":"\#($0)""# } ?? ""
            return try decode(BalanceHistoryEntry.self, """
            {"id":"\(UUID())","kind":"purchase","title":"Dinner","amount_minor":-500,"occurred_at":0,"status":"\(status)","currency":"PLN"\(payer)}
            """)
        }

        XCTAssertEqual(try purchase(status: "accepted", payerStatus: "pending").purchaseStatus, .pending)
        XCTAssertEqual(try purchase(status: "accepted", payerStatus: "rejected").purchaseStatus, .rejected)
        XCTAssertEqual(try purchase(status: "pending", payerStatus: "rejected").purchaseStatus, .rejected)
        XCTAssertEqual(try purchase(status: "accepted", payerStatus: "accepted").purchaseStatus, .accepted)
        // Older servers send no payer answer.
        XCTAssertEqual(try purchase(status: "accepted", payerStatus: nil).purchaseStatus, .accepted)
    }

    func testLocallySavedRecordsFromOlderVersionsStillLoad() throws {
        let share = try decode(ExpenseShareRecord.self, #"{"id":"\#(UUID())","userId":"\#(TestUser.bob)","amountMinor":100}"#)
        XCTAssertEqual(share.status, .accepted)
        XCTAssertFalse(share.acceptedViaTrust)
    }
}
