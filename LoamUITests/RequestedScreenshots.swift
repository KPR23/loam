// swiftlint:disable file_length - Older than the limit.
import XCTest

/// Screens a PR can ask for by name. The workflow reads a `Screenshots:` line in the PR description
/// (for example `Screenshots: profile-bottom, activity`) and passes the names here through
/// SCREENSHOT_SCREENS. A PR that needs a screen no one has captured yet adds an entry below: the closure
/// starts on the Expenses tab, does whatever setup the screen needs (open a sheet, pull down for search,
/// long-press a row) and calls `capture`. It should leave the app on a tab screen again.
enum RequestedScreens { // swiftlint:disable:this type_body_length - Older than the limit.
    /// Names that run a whole flow of their own instead of one screen, such as `polish`.
    static let flows = ["polish", "whats-new", "app-update"]

    /// These screens launch with their own sample data and never need a signed-in session.
    static let standalone: [String: (ScreenshotTestCase) throws -> Void] = [
        "messages": { test in
            for screen in ["start", "split", "answer", "reminder"] {
                test.app.launchEnvironment["LOAM_MESSAGE_SCREEN"] = screen
                test.app.launch()
                XCTAssertTrue(test.app.descendants(matching: .any)["message-\(screen)"].firstMatch.waitForExistence(timeout: 10))
                try test.capture("messages-\(screen)")
                test.app.terminate()
            }
            test.app.launchEnvironment["LOAM_MESSAGE_SCREEN"] = nil
        },
        // The demo without an account: its button on the sign-in screen, every step of the tour and what follows.
        "demo": { try captureDemo($0) },
    ]

    private static func captureDemo(_ test: ScreenshotTestCase) throws {
        test.app.launch()
        let tryOut = test.app.buttons["Try without an account"]
        XCTAssertTrue(tryOut.waitForExistence(timeout: 30), "The sign-in screen doesn't offer the demo")
        test.settle(1)
        try test.capture("demo-0-sign-in")
        tryOut.tap()
        let steps = [("Your month at a glance", "month"), ("Add an expense in seconds", "add"), ("Your balances and history", "balances"), ("Now try it yourself", "account")]
        for (index, step) in steps.enumerated() {
            XCTAssertTrue(test.app.staticTexts[step.0].waitForExistence(timeout: 10), "The tour doesn't reach “\(step.0)”")
            test.settle(2)
            try test.capture("demo-\(index + 1)-\(step.1)")
            test.app.buttons[index == steps.count - 1 ? "Start exploring" : "Next"].tap()
        }
        test.settle(1.5)
        try test.capture("demo-5-home")
        try captureDemoPro(test)
        test.app.buttons["Create account"].tap()
        XCTAssertTrue(test.app.buttons["Leave demo"].waitForExistence(timeout: 5))
        test.settle(1)
        try test.capture("demo-6-sign-up")
        test.app.buttons["Leave demo"].tap()
        XCTAssertTrue(tryOut.waitForExistence(timeout: 10), "Leaving the demo doesn't return to sign-in")
        test.app.terminate()
    }

    /// Where the demo marks what belongs to Loam Pro.
    private static func captureDemoPro(_ test: ScreenshotTestCase) throws {
        let app: XCUIApplication = test.app
        app.buttons["Add expense"].firstMatch.tap()
        XCTAssertTrue(app.textFields["Amount"].waitForExistence(timeout: 5))
        app.textFields["Amount"].tap()
        app.textFields["Amount"].typeText("42")
        app.buttons["Add details"].firstMatch.tap()
        test.settle(1)
        try test.capture("demo-pro-details")
        app.buttons["Back"].firstMatch.tap()
        test.settle(1)
        test.closeForm()
        test.settle(1)

        app.buttons["Balances"].firstMatch.tap()
        app.buttons["Add a friend"].firstMatch.tap()
        test.settle(1.5)
        try test.capture("demo-pro-add-friend")
        app.buttons["Close"].firstMatch.tap()
        test.settle(1)

        app.buttons["Profile"].firstMatch.tap()
        test.settle(1)
        try test.capture("demo-pro-profile")
        app.buttons["See what’s in Pro"].firstMatch.tap()
        test.settle(1.5)
        try test.capture("demo-pro-sheet")
        app.buttons["Close"].firstMatch.tap()
        test.settle(1)
    }

    static let steps: [String: (ScreenshotTestCase) throws -> Void] = [
        // The standard screens one by one, for PRs that change just one of them.
        "home": { test in
            test.settle(1)
            try test.capture("home")
        },
        "add-expense": { test in
            let addExpense = test.app.buttons["Add expense"].firstMatch
            XCTAssertTrue(addExpense.waitForExistence(timeout: 5), "Add expense button is missing")
            addExpense.tap()
            XCTAssertTrue(test.app.textFields["Amount"].waitForExistence(timeout: 5))
            test.app.textFields["Amount"].tap()
            test.app.textFields["Amount"].typeText("42")
            try test.capture("add-expense")
            test.closeForm()
            test.settle(1)
        },
        "add-expense-details": { test in
            test.app.buttons["Add expense"].firstMatch.tap()
            XCTAssertTrue(test.app.textFields["Amount"].waitForExistence(timeout: 5))
            test.app.textFields["Amount"].tap()
            test.app.textFields["Amount"].typeText("42")
            test.app.buttons["Add details"].firstMatch.tap()
            let merchant = test.app.textFields["Merchant"].firstMatch
            XCTAssertTrue(merchant.waitForExistence(timeout: 5), "The merchant field is missing")
            merchant.tap()
            merchant.typeText("Cafe Mlynek")
            test.settle(1)
            try test.capture("add-expense-details")
            test.app.buttons["Back"].firstMatch.tap()
            test.settle(1)
            test.closeForm()
            test.settle(1)
        },
        "expense-people": { test in
            test.app.buttons["Add expense"].firstMatch.tap()
            XCTAssertTrue(test.app.textFields["Amount"].waitForExistence(timeout: 5))
            test.app.textFields["Amount"].tap()
            test.app.textFields["Amount"].typeText("42")
            test.app.buttons["Add details"].tap()
            test.settle(1)
            let people = test.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "People")).firstMatch
            for _ in 0..<3 where !people.isHittable { test.app.swipeUp() }
            XCTAssertTrue(people.isHittable, "The People row is missing")
            people.tap()
            test.settle(1.5)
            try test.capture("expense-people")
            test.app.buttons["Philip"].firstMatch.tap()
            let next = test.app.buttons["Choose how to split"].firstMatch
            XCTAssertTrue(next.waitForExistence(timeout: 5), "Nothing leads on after picking someone")
            test.settle(1)
            try test.capture("expense-people-picked")
            next.tap()
            XCTAssertTrue(test.app.buttons["Paid by"].firstMatch.waitForExistence(timeout: 5), "The split isn't in view")
            test.settle(1.5)
            try test.capture("expense-people-next")
            // Back to the amount, which has the button that closes the form.
            test.app.navigationBars.buttons.element(boundBy: 0).tap()
            test.settle(1)
            test.closeForm()
            test.settle(1)
        },
        "paid-by": { test in
            test.app.buttons["Add expense"].firstMatch.tap()
            XCTAssertTrue(test.app.textFields["Amount"].waitForExistence(timeout: 5))
            test.app.textFields["Amount"].tap()
            test.app.textFields["Amount"].typeText("42")
            test.app.buttons["Add details"].tap()
            test.settle(1)
            let people = test.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "People")).firstMatch
            for _ in 0..<3 where !people.isHittable { test.app.swipeUp() }
            people.tap()
            let philip = test.app.buttons["Philip"].firstMatch
            XCTAssertTrue(philip.waitForExistence(timeout: 5), "Seeded friend 'Philip' is missing")
            philip.tap()
            test.app.navigationBars.buttons.element(boundBy: 0).tap()
            test.settle(1)
            let paidBy = test.app.buttons["Paid by"].firstMatch
            XCTAssertTrue(paidBy.waitForExistence(timeout: 5), "Paid by is missing from the form")
            try test.capture("paid-by")
            paidBy.tap()
            test.settle(1)
            try test.capture("paid-by-menu")
            test.app.buttons["Philip"].firstMatch.tap()
            test.settle(1)
            XCTAssertEqual(paidBy.value as? String, "Philip")
            test.app.navigationBars.buttons.element(boundBy: 0).tap()
            test.settle(1)
            test.closeForm()
            test.settle(1)
        },
        // A number field selects its value when editing starts; both handles have to show in full.
        "number-selection": { test in
            let row = try test.ownSplitExpenseRow()
            test.openMenu(of: row).tap()
            let percent = test.app.segmentedControls.buttons["Percent"].firstMatch
            XCTAssertTrue(percent.waitForExistence(timeout: 5), "Percent is missing")
            for (method, name) in [("Percent", "number-selection-percent"), ("Amounts", "number-selection-amount")] {
                let segment = test.app.segmentedControls.buttons[method].firstMatch
                test.scrollToUpperPart(segment)
                segment.tap()
                test.settle(1)
                let fields = test.app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH %@", "0"))
                fields.element(boundBy: 0).tap()
                test.settle(1.5)
                try test.capture(name)
            }
            test.closeForm()
            test.settle(1)
        },
        "ask-loam": { test in
            let bar = test.app.buttons["Ask Loam AI"].firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 5), "Ask Loam bar is missing")
            try test.capture("ask-loam-bar")
            bar.tap()
            let field = test.app.textFields["Ask about your spending"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "Ask Loam field is missing")
            test.settle(1)
            try test.capture("ask-loam-start")
            field.typeText("This month vs last month\n")
            test.settle(3)
            try test.capture("ask-loam-answer")
            test.app.buttons["Close"].firstMatch.tap()
            test.settle(1)
        },
        // One answer of each shape. Every question starts a new conversation, so its card is at the top.
        "ask-loam-stats": { test in
            let questions = [
                ("summary", "Summarize this month"), ("changes", "What changed since last month?"),
                ("forecast", "What will this month come to?"), ("months", "How did the last months go?"),
                ("balances", "Who owes whom?"), ("shops", "Where do I spend the most this year?"), ("shop", "How much at Biedronka this year?"),
            ]
            for (name, question) in questions {
                let bar = test.app.buttons["Ask Loam AI"].firstMatch
                XCTAssertTrue(bar.waitForExistence(timeout: 5), "Ask Loam bar is missing")
                bar.tap()
                let field = test.app.textFields["Ask about your spending"].firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 5), "Ask Loam field is missing")
                let starter = test.app.buttons[question].firstMatch
                if starter.exists, starter.isHittable { starter.tap() } else { field.typeText(question + "\n") }
                test.settle(3)
                try test.capture("ask-loam-\(name)")
                test.app.buttons["Close"].firstMatch.tap()
                test.settle(1)
            }
        },
        // The Ask Loam bar inside the tab bar, which minimizes on scrolling down.
        "ask-loam-collapsed": { test in
            test.minimizeTabBar()
            try test.capture("ask-loam-collapsed")
            test.app.swipeDown()
            test.settle(1)
        },
        "balances": { test in
            test.tab("Balances").tap()
            let loading = test.app.descendants(matching: .any)["Loading balances"].firstMatch
            XCTAssertTrue(loading.waitForNonExistence(timeout: 15), "Balances didn't load")
            test.settle(2.5)
            try test.capture("balances")
        },
        "profile": { test in
            test.openProfile()
            try test.capture("profile")
        },
        "activity": { test in
            test.tab("Activity").tap()
            test.settle(2)
            try test.capture("activity")
        },
        "apple-pay-automation": { test in
            test.openProfile()
            let row = test.app.buttons["Auto-add Apple Pay payments"].firstMatch
            for _ in 0..<3 where !row.isHittable { test.app.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Apple Pay row is missing in Profile")
            test.settle(1)
            try test.capture("profile-apple-pay")
            row.tap()
            test.settle(1.5)
            try test.capture("apple-pay-intro")
            test.app.buttons["Next"].firstMatch.tap()
            test.settle(1)
            try test.capture("apple-pay-intro-2")
            test.app.buttons["Set it up"].firstMatch.tap()
            test.settle(1.5)
            try test.capture("apple-pay-steps")
            for _ in 0..<3 { test.app.swipeUp() }
            test.settle(1)
            try test.capture("apple-pay-steps-bottom")
            // Back to the intro, then to Profile.
            for _ in 0..<2 {
                test.app.navigationBars.buttons.element(boundBy: 0).tap()
                test.settle(1)
            }
        },
        "profile-bottom": { test in
            test.openProfile()
            for _ in 0..<3 { test.app.swipeUp() }
            test.settle(1)
            try test.capture("profile-bottom")
        },
        "notification-settings": { test in
            test.openProfile()
            test.openProfileRow("Settings")
            test.openProfileRow("Notifications")
            try test.capture("notification-settings")
            test.swipeBack()
            test.swipeBack()
        },
        "app-icons": { test in
            test.openProfile()
            test.openProfileRow("Settings")
            try test.capture("settings-app-icon")
            // The row's label also names the icon that is on.
            let row = test.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "App icon")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "App icon row is missing")
            row.tap()
            test.settle(1.5)
            try test.capture("app-icons")
            test.swipeBack()
            test.swipeBack()
        },
        "personal-details": { test in
            test.openProfile()
            test.openProfileRow("Personal details")
            try test.capture("personal-details")
            test.swipeBack()
        },
        "avatar-photo-preview": { test in
            test.openProfile()
            test.openProfileRow("Personal details")
            let edit = test.app.buttons["Edit photo"].firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 5), "Edit photo is missing")
            edit.tap()
            let library = test.app.buttons["Choose from library"].firstMatch
            XCTAssertTrue(library.waitForExistence(timeout: 5), "Choose from library is missing")
            library.tap()
            test.settle(1.5)
            try test.capture("avatar-photo-preview")
            test.app.buttons["Cancel"].firstMatch.tap()
            test.settle(1)
            test.swipeBack()
        },
        "profile-settings": { test in
            test.openProfile()
            test.openProfileRow("Settings")
            try test.capture("profile-settings")
            test.swipeBack()
        },
        "profile-settings-bottom": { test in
            test.tab("Profile").tap()
            test.settle(1.5)
            test.openProfileRow("Settings")
            for _ in 0..<2 { test.app.swipeUp() }
            test.settle(1)
            try test.capture("profile-settings-bottom")
            test.swipeBack()
        },
        "plan-limits": { test in
            test.openProfile()
            test.openProfileRow("Plan limits")
            XCTAssertTrue(test.app.staticTexts["Repeating expenses"].waitForExistence(timeout: 10), "The limits are missing")
            test.settle(1)
            try test.capture("plan-limits")
            test.swipeBack()
        },
        "friends": { test in
            test.openProfile()
            test.openProfileRow("Friends")
            try test.capture("friends")
            test.swipeBack()
        },
        "add-friend": { test in
            test.openAddFriend()
            // Julia already has the free plan's one friend, so she sees the upgrade; `Scenario: empty` shows the code,
            // which is created on the server the first time.
            let ownCode = test.app.buttons.matching(NSPredicate(format: "label IN %@", ["Copy code", "Upgrade to Loam Pro"])).firstMatch
            XCTAssertTrue(ownCode.waitForExistence(timeout: 10), "Your code is missing")
            try test.capture("add-friend")
            test.closeForm()
            test.settle(1)
            test.swipeBack()
        },
        "profile-about": { test in
            test.openProfile()
            for _ in 0..<2 { test.app.swipeUp() }
            test.openProfileRow("About & legal")
            try test.capture("profile-about")
            test.swipeBack()
        },
        "month-picker": { test in
            let title = test.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Selected month")).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 5), "Month title button is missing")
            title.tap()
            test.settle(1.5)
            try test.capture("month-picker")
            // Drag the sheet by its bar so the swipe doesn't land on the wheel pickers.
            test.app.navigationBars.firstMatch.swipeDown()
            test.settle(1)
        },
        // Home with the two newest expenses marked as new from Apple Pay (debug launch override).
        "home-unseen": { test in try test.captureUnseenHome() },
        "home-scrolled": { test in
            // A slow drag with no fling, far enough past the point where the amount moves into the top bar.
            let start = test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            start.press(forDuration: 0.1, thenDragTo: test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            test.settle(1.5)
            try test.capture("home-scrolled")
            test.app.swipeDown()
            test.settle(1)
        },
        "home-search": { test in
            // Shows the settled search layout over the top bar. The spinner bug was a brief flicker while
            // opening, which a still can't catch, so that part is checked on a device.
            test.app.buttons["Search expenses"].firstMatch.tap()
            test.settle(1)
            test.app.typeText("co")
            test.settle(1.5)
            try test.capture("home-search")
            test.app.buttons["Cancel"].firstMatch.tap()
            test.settle(1)
        },
        "about-app": { test in
            test.openProfile()
            for _ in 0..<2 { test.app.swipeUp() }
            test.openProfileRow("About & legal")
            test.openProfileRow("About the app")
            try test.capture("about-app")
            test.swipeBack()
            test.swipeBack()
        },
        "remove-friend": { test in
            test.openProfile()
            test.openProfileRow("Friends")
            let row = test.app.staticTexts["Philip"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Seeded friend 'Philip' is missing")
            row.press(forDuration: 1.2)
            test.settle(1)
            test.app.buttons["Remove friend"].firstMatch.tap()
            test.settle(1)
            try test.capture("remove-friend")
            // iOS 26 shows the dialog without a Cancel button; tapping outside dismisses it.
            test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
            test.settle(1)
            test.swipeBack()
        },
        "splitwise-import": { test in
            // The system file picker can't be driven, so the app opens the sheet with a built-in export.
            test.openAddFriend()
            let importButton = test.app.buttons["Import from Splitwise"].firstMatch
            XCTAssertTrue(importButton.waitForExistence(timeout: 5), "Import from Splitwise row is missing")
            importButton.tap()
            test.settle(2)
            try test.capture("splitwise-import")
            test.app.buttons["Cancel"].firstMatch.tap()
            test.settle(1)
            test.swipeBack()
        },
        // Needs `Scenario: pending`, which has expenses waiting on you.
        "pending-menu": { test in
            let more = test.app.buttons["More options"].firstMatch
            guard more.waitForExistence(timeout: 5) else {
                throw MissingSampleData(description: "No expense is waiting on you; use `Scenario: pending`")
            }
            more.tap()
            test.settle(1)
            try test.capture("pending-menu")
            test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        },
        // Needs `Scenario: multi-currency`: a private and a split expense in dollars, with złoty as the default currency.
        "currency-details": { test in
            for (title, name) in [
                ("Lunch in New York", "currency-details"),
                ("Airport taxi", "currency-details-split"),
                // Someone else's expense: suggesting changes in place of editing, and a category of your own.
                ("Car rental", "currency-details-from-friend"),
                ("Groceries", "details-own-currency")
            ] {
                let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 5), "The seeded expense '\(title)' is missing")
                row.tap()
                test.settle(1.5)
                try test.capture(name)
                test.closeSheet(titled: ["Details"])
            }
        },
        "currency-edit": { test in
            let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Lunch in New York")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "The seeded expense in dollars is missing")
            row.tap()
            test.chooseExpenseAction(["Edit"])
            test.settle(1)
            try test.capture("currency-edit")
            test.closeSheet(titled: ["Edit expense"])
            test.closeSheet(titled: ["Details"])
        },
        "currency-picker": { test in
            test.app.buttons["Add expense"].firstMatch.tap()
            XCTAssertTrue(test.app.textFields["Amount"].waitForExistence(timeout: 5))
            test.app.textFields["Amount"].tap()
            test.app.textFields["Amount"].typeText("42")
            let currency = test.app.buttons["Currency"].firstMatch
            XCTAssertTrue(currency.waitForExistence(timeout: 5), "The currency picker is missing")
            currency.tap()
            test.settle(1)
            try test.capture("currency-picker")
            test.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "USD")).firstMatch.tap()
            test.settle(1)
            try test.capture("currency-picked")
            test.closeForm()
            test.settle(1)
        },
        "expense-long-details": { test in
            // Seeded "Cinema night with the whole team ...": a title and merchant too long for one line.
            let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Cinema night with the whole team")).firstMatch
            test.app.swipeUp()
            XCTAssertTrue(row.waitForExistence(timeout: 5), "The seeded long-title expense is missing")
            row.tap()
            test.settle(1.5)
            try test.capture("expense-long-details")
            test.closeSheet(titled: ["Details"])
            // Back to the top, where the next step looks for its row.
            test.app.swipeDown()
            test.settle(1)
        },
        // Needs `Scenario: paid-for-others`: an edited split, and one whose share Ola accepted automatically. No
        // swipes: with animations off, as in UI tests, one on a details sheet as tall as the screen made it disappear.
        "expense-history": { test in
            func open(_ title: String) {
                let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 10), "\(title) is missing; use `Scenario: paid-for-others`")
                test.scrollClearOfBars(row)
                row.tap()
                test.settle(1.5)
            }
            open("Brunch with Ola")
            // The changes first: a sheet opened over one that was already switched to dark and back stops responding.
            let changes = test.app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Changed:")).firstMatch
            XCTAssertTrue(changes.waitForExistence(timeout: 5), "The edit is missing from the history")
            changes.tap()
            XCTAssertTrue(test.app.navigationBars["Changes"].waitForExistence(timeout: 5), "The changes didn't open")
            test.settle(1)
            try test.capture("expense-changes")
            test.closeSheet(titled: ["Changes"])
            try test.capture("expense-history")
            test.closeSheet(titled: ["Details"])
            open("Gift for Ola's sister")
            XCTAssertTrue(test.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "accepted automatically")).firstMatch
                .waitForExistence(timeout: 5), "The automatic accept is missing from the history")
            try test.capture("expense-auto-accept")
            test.closeSheet(titled: ["Details"])
        },
        // Needs `Scenario: shared-with-stranger`: Philip split with you and with Zosia, who has no account
        // and is only Philip's friend.
        "shared-with-stranger": { test in
            let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Cabin weekend")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "Cabin weekend is missing; use `Scenario: shared-with-stranger`")
            row.tap()
            test.settle(2)
            try test.capture("shared-with-stranger-details")
            test.app.swipeUp()
            test.settle(1)
            try test.capture("shared-with-stranger-split")
            test.closeSheet(titled: ["Details"])

            row.swipeRight()
            let suggest = test.app.buttons["Suggest changes"].firstMatch
            XCTAssertTrue(suggest.waitForExistence(timeout: 5), "Suggest changes swipe action is missing")
            suggest.tap()
            test.settle(2)
            test.app.swipeUp()
            test.settle(1)
            try test.capture("shared-with-stranger-suggest")
            test.app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Close"])).firstMatch.tap()
            test.settle(1)
        },
        // Needs `Scenario: paid-for-others`, where Philip paid for you ("Your pizza").
        "swipe-suggest-changes": { test in
            let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Your pizza")).firstMatch
            _ = row.waitForExistence(timeout: 10)
            for _ in 0..<3 where !row.isHittable { test.app.swipeUp() }
            XCTAssertTrue(row.isHittable, "Your pizza row is missing; use `Scenario: paid-for-others`")
            row.swipeRight()
            XCTAssertTrue(test.app.buttons["Suggest changes"].firstMatch.waitForExistence(timeout: 5), "Suggest changes swipe action is missing")
            test.settle(1)
            try test.capture("swipe-suggest-changes")
            test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
            test.settle(1)
        },
        "expense-menu": { test in
            let row = try test.ownSplitExpenseRow()
            test.openMenu(of: row)
            test.settle(1)
            try test.capture("expense-menu")
            test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        },
        // The Undo toast over Home, in place of the Ask Loam bar. Swiping it away saves the delete.
        "delete-expense": { test in
            let row = try test.ownSplitExpenseRow()
            test.openMenu(of: row)
            test.app.buttons["Delete"].firstMatch.tap()
            XCTAssertTrue(test.app.sheets.buttons["Edit split"].waitForExistence(timeout: 5), "The delete confirmation is missing")
            test.settle(1)
            try test.capture("delete-expense")
            // The popup has no Cancel button: a tap outside dismisses it.
            test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
            test.settle(1)
        },
        "delete-from-details": { test in
            let row = try test.ownSplitExpenseRow()
            row.tap()
            let actions = test.app.buttons["Expense actions"]
            XCTAssertTrue(actions.waitForExistence(timeout: 5), "The details didn't open")
            actions.tap()
            test.app.buttons["Delete"].firstMatch.tap()
            XCTAssertTrue(test.app.sheets.buttons["Edit split"].waitForExistence(timeout: 5), "The delete confirmation is missing")
            test.settle(1)
            try test.capture("delete-from-details")
            test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
            test.settle(1)
            test.closeSheet(titled: ["Details"])
        },
        "refund-confirm": { test in
            let row = try test.ownSplitExpenseRow()
            row.tap()
            let refund = test.app.buttons["Mark as refund"].firstMatch
            XCTAssertTrue(refund.waitForExistence(timeout: 5), "The Refund button is missing")
            refund.tap()
            XCTAssertTrue(test.app.sheets.buttons["Mark as refund"].waitForExistence(timeout: 5), "The refund confirmation is missing")
            test.settle(1)
            try test.capture("refund-confirm")
            test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
            test.settle(1)
            test.closeSheet(titled: ["Details"])
        },
        "toast-undo": { test in
            let row = try test.ownSplitExpenseRow()
            row.swipeLeft()
            let delete = test.app.buttons["Delete"].firstMatch
            XCTAssertTrue(delete.waitForExistence(timeout: 5), "Delete swipe action is missing")
            delete.tap()
            let confirm = test.app.sheets.buttons["Delete"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), "The delete confirmation is missing")
            confirm.tap()
            let toast = test.app.staticTexts["Expense deleted"].firstMatch
            // A change to this expense from an earlier step is saved first, which takes a while over the tunnel.
            XCTAssertTrue(toast.waitForExistence(timeout: 20), "The Undo toast is missing")
            // Finding the row can scroll down, which minimizes the tab bar.
            test.app.swipeDown()
            test.settle(1)
            try test.capture("toast-undo", isBrief: true)
            // The Ask Loam bar slides into the minimized tab bar, and the toast stays above it.
            test.minimizeTabBar()
            try test.capture("toast-undo-minimized", isBrief: true)
            test.swipeAway(toast)
            test.app.swipeDown()
            test.settle(1)
        },
        // An error toast over a sheet: a friend code nobody has.
        "toast-error": { test in
            test.openAddFriend()
            // On the free plan the field starts folded under its title.
            let field = test.app.textFields["Code"].firstMatch
            if !field.waitForExistence(timeout: 2) {
                test.app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Friend’s code")).firstMatch.tap()
            }
            XCTAssertTrue(field.waitForExistence(timeout: 5), "The code field is missing")
            field.tap()
            field.typeText("ZZZZZZZZ")
            let toast = test.app.staticTexts["That code is unavailable. Check it and try again."].firstMatch
            XCTAssertTrue(toast.waitForExistence(timeout: 5), "The error toast is missing")
            try test.capture("toast-error", isBrief: true)
            test.swipeAway(toast)
            test.closeForm()
            test.settle(1)
            test.swipeBack()
        },
        "edit-expense": { test in
            let row = try test.ownSplitExpenseRow()
            test.openMenu(of: row).tap()
            test.settle(1.5)
            try test.capture("edit-expense")
            test.closeForm()
            test.settle(1)
        },
        "expense-items": { test in
            // Julia's seeded "Sunday barbecue": items for everyone, for Philip alone and for Julia alone.
            let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Sunday barbecue")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "The seeded itemised expense is missing")
            test.scrollClearOfBars(row)
            row.tap()
            test.settle(1.5)
            // The form first: a sheet opened over one that was already switched to dark and back stops responding.
            test.chooseExpenseAction(["Edit"])
            test.app.swipeUp()
            test.settle(1)
            try test.capture("expense-items-edit")
            test.closeSheet(titled: ["Edit expense"])

            test.app.swipeUp()
            test.settle(1)
            try test.capture("expense-items-details")
            test.closeSheet(titled: ["Details"])
        },
        // A new expense split by items: before the first one, the sheet that adds it, and the list.
        "expense-items-new": { test in
            test.app.buttons["Add expense"].firstMatch.tap()
            XCTAssertTrue(test.app.textFields["Amount"].waitForExistence(timeout: 5))
            test.app.textFields["Amount"].tap()
            test.app.textFields["Amount"].typeText("66")
            test.app.buttons["Add details"].tap()
            test.settle(1)
            let people = test.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "People")).firstMatch
            for _ in 0..<3 where !people.isHittable { test.app.swipeUp() }
            people.tap()
            let philip = test.app.buttons["Philip"].firstMatch
            XCTAssertTrue(philip.waitForExistence(timeout: 5), "Seeded friend 'Philip' is missing")
            philip.tap()
            test.app.buttons["Choose how to split"].firstMatch.tap()
            test.settle(1.5)
            test.app.segmentedControls.buttons["Items"].firstMatch.tap()
            test.settle(1)
            try test.capture("expense-items-empty")
            for (name, amount, isPhilips) in [("Pizza", "24", false), ("Lemonade", "12", true)] {
                let add = test.app.buttons["Add item"].firstMatch
                for _ in 0..<3 where !add.isHittable { test.app.swipeUp() }
                add.tap()
                let item = test.app.textFields["Item"].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 5), "The item sheet didn't open")
                test.settle(1)
                item.typeText("\(name)\n")
                test.settle(1)
                test.app.textFields["Amount"].firstMatch.typeText(amount)
                if isPhilips {
                    test.app.swipeDown()
                    test.settle(1)
                    test.app.buttons["Philip"].firstMatch.tap()
                    test.settle(1)
                    try test.capture("expense-items-sheet")
                }
                test.app.navigationBars.buttons["Done"].firstMatch.tap()
                test.settle(1)
            }
            try test.capture("expense-items-list")
            test.app.navigationBars.buttons.element(boundBy: 0).tap()
            test.settle(1)
            test.closeForm()
            test.settle(1)
        },
        // The four ways to split, from an equal split and from the itemised one, which warns about its items.
        "split-method": { test in
            let own = try test.ownSplitExpenseRow()
            let itemised = test.app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Sunday barbecue")).firstMatch
            for (row, methods) in [(own, ["Equally", "Percent", "Amounts"]), (itemised, ["Equally"])] {
                XCTAssertTrue(row.waitForExistence(timeout: 5), "The expense to edit is missing")
                test.scrollClearOfBars(row)
                row.tap()
                test.chooseExpenseAction(["Edit"])
                test.scrollToUpperPart(test.app.segmentedControls.buttons["Equally"].firstMatch)
                for method in methods {
                    let segment = test.app.segmentedControls.buttons[method].firstMatch
                    XCTAssertTrue(segment.waitForExistence(timeout: 5), "\(method) is missing")
                    segment.tap()
                    test.settle(1)
                    try test.capture(row == own ? "split-\(method.lowercased())" : "split-items-warning")
                }
                test.closeSheet(titled: ["Edit expense"])
                test.closeSheet(titled: ["Details"])
            }
        },
        "wallet-title-details": { test in
            // A button can keep its texts as elements or merge them into its own label, depending on the iOS version.
            let label = NSPredicate(format: "label CONTAINS %@", "Żabka")
            let merged = test.app.buttons.matching(label).firstMatch
            let row = merged.waitForExistence(timeout: 2) ? merged : test.app.buttons.containing(label).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "The AI-corrected Żabka expense is missing. On screen: \(test.labelsOnScreen)")
            row.tap()
            test.settle(1.5)
            test.app.swipeUp()
            test.settle(1)
            try test.capture("wallet-title-details")
            test.closeSheet(titled: ["Details"])
        },
        "edit-over-details": { test in
            try test.openActionOverDetails(["Edit"])
            try test.capture("edit-over-details")
            test.closeSheet(titled: ["Edit expense"])
            test.closeSheet(titled: ["Details"])
        },
        "split-over-details": { test in
            try test.openActionOverDetails(["Edit split", "Split expense"])
            try test.capture("split-over-details")
            test.closeSheet(titled: ["Edit split", "Split expense"])
            test.closeSheet(titled: ["Details"])
        },
        // The Undo toast over the expense's details, at the bottom of the sheet.
        "toast-over-sheet": { test in
            try test.openActionOverDetails(["Edit split", "Split expense"])
            test.app.buttons["Save"].firstMatch.tap()
            let toast = test.app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Split updated", "Expense split"])).firstMatch
            XCTAssertTrue(toast.waitForExistence(timeout: 5), "The Undo toast is missing")
            try test.capture("toast-over-sheet", isBrief: true)
            test.swipeAway(toast)
            test.closeSheet(titled: ["Details"])
        },
        "friend-remove": { test in
            test.openProfile()
            test.openProfileRow("Friends")
            let row = test.app.cells.containing(NSPredicate(format: "label CONTAINS 'Philip'")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Seeded friend 'Philip' is missing")
            row.swipeLeft()
            test.settle(0.5)
            test.app.buttons["Remove"].firstMatch.tap()
            test.settle(1)
            try test.capture("friend-remove")
            test.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
            test.settle(0.5)
            test.swipeBack()
        },
        "person-balance": { test in
            test.tab("Balances").tap()
            test.settle(2)
            let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS 'Philip'")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Seeded balance with 'Philip' is missing")
            row.tap()
            test.settle(2)
            try test.capture("person-balance")
            test.swipeBack()
        },
        "repayment": { test in
            test.tab("Balances").tap()
            test.settle(2)
            let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS 'Philip'")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Seeded balance with 'Philip' is missing")
            row.tap()
            test.settle(1.5)
            test.app.buttons["Record repayment"].firstMatch.tap()
            test.settle(2)
            try test.capture("repayment")
            // Paying more than is owed: the caption says who owes the rest.
            let amount = test.app.textFields.firstMatch
            let typed = (amount.value as? String) ?? ""
            let whole = Int(typed.prefix { $0.isNumber }) ?? 0
            amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count) + "\(whole + 1)")
            test.settle(1)
            try test.capture("repayment-overpaid")
            test.app.buttons["Cancel"].firstMatch.tap()
            test.settle(1)
            test.swipeBack()
        },
        // Records it for real, so what follows sees a changed balance.
        "repayment-recorded": { test in
            test.tab("Balances").tap()
            test.settle(2)
            let row = test.app.buttons.containing(NSPredicate(format: "label CONTAINS 'Philip'")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Seeded balance with 'Philip' is missing")
            row.tap()
            test.settle(1.5)
            test.app.buttons["Record repayment"].firstMatch.tap()
            test.settle(2)
            let amount = test.app.textFields.firstMatch
            let typed = (amount.value as? String) ?? ""
            let whole = Int(typed.prefix { $0.isNumber }) ?? 0
            amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count) + "\(whole + 1)")
            let save = test.app.buttons.matching(identifier: "Record repayment").allElementsBoundByIndex.last { $0.isHittable }
            try XCTUnwrap(save, "The sheet has no button to save").tap()
            XCTAssertTrue(test.app.buttons["Cancel"].waitForNonExistence(timeout: 10), "The repayment was not saved")
            test.settle(2)
            try test.capture("repayment-recorded")
            test.swipeBack()
        },
    ]
}

/// Runs the screens named in SCREENSHOT_SCREENS after the standard set (or instead of it). Nothing is requested on most PRs.
final class RequestedScreenshots: ScreenshotTestCase {
    func testRequestedScreens() throws {
        let names = Self.requestedNames.filter { $0 != "standard" }
        try XCTSkipIf(names.isEmpty, "No extra screens requested")
        let known = Set(RequestedScreens.steps.keys).union(RequestedScreens.standalone.keys).union(RequestedScreens.flows)
        let unknown = names.filter { !known.contains($0) }
        XCTAssertTrue(unknown.isEmpty, "Unknown screens \(unknown). Known: \(known.sorted()). Add one in RequestedScreenshots.swift.")
        let standalone = names.compactMap { RequestedScreens.standalone[$0] }
        let screens = names.filter { RequestedScreens.steps[$0] != nil }
        try XCTSkipIf(standalone.isEmpty && screens.isEmpty, "Only whole flows were requested")
        for capture in standalone { try capture(self) }
        guard !screens.isEmpty else { return }

        app.launchArguments += ["-splitwiseSample", "-avatarPhotoSample"]
        signIn()
        settle(3)
        for name in screens {
            // Scrolling down minimizes the tab bar, which hides the other tabs; scrolling up brings it back.
            for _ in 0..<3 where !app.mainTab("Expenses").exists { app.swipeDown() }
            tab("Expenses").tap()
            settle(1)
            try RequestedScreens.steps[name]?(self)
        }
    }
}

/// The What's New screen shown after an update: `Screenshots: whats-new`. UI tests skip it unless asked, so the
/// app gets `-showWhatsNew` and shows it a moment after Home appears.
final class WhatsNewScreenshots: ScreenshotTestCase {
    func testWhatsNew() throws {
        try XCTSkipUnless(Self.requestedNames.contains("whats-new"), "What's New wasn't requested")
        app.launchArguments += ["-showWhatsNew"]
        signIn()
        XCTAssertTrue(app.buttons["Continue"].firstMatch.waitForExistence(timeout: 10), "What's New didn't appear")
        settle(1.5)
        try capture("whats-new")
        app.buttons["Continue"].firstMatch.tap()
        settle(1)
    }
}

/// The toast about a newer version: `Screenshots: app-update`. UI tests never ask the App Store, so the
/// app gets `-showAppUpdate` and shows it as Home appears.
final class AppUpdateScreenshots: ScreenshotTestCase {
    func testAppUpdate() throws {
        try XCTSkipUnless(Self.requestedNames.contains("app-update"), "The update toast wasn't requested")
        app.launchArguments += ["-showAppUpdate"]
        signIn()
        let toast = app.staticTexts["A new version of Loam is available."].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 10), "The update toast is missing")
        try capture("app-update")
    }
}

/// The main screens in Polish, for a PR that changes copy or translations: `Screenshots: polish`.
/// Tabs are found by position, since their titles are translated.
final class PolishScreenshots: ScreenshotTestCase {
    override static var languageArguments: [String] { ["-AppleLanguages", "(pl)", "-AppleLocale", "pl_PL"] }

    func testPolishScreens() throws {
        try XCTSkipUnless(Self.requestedNames.contains("polish"), "Polish screens weren't requested")
        signIn(buttonTitle: "Kontynuuj jako Julia", firstTabTitle: "Wydatki")
        settle(3)
        try capture("pl-01-home")
        minimizeTabBar()
        try capture("pl-01-home-collapsed")
        app.swipeDown()
        settle(1)

        let addExpense = app.buttons["Dodaj wydatek"].firstMatch
        XCTAssertTrue(addExpense.waitForExistence(timeout: 5), "The Dodaj wydatek control is missing")
        addExpense.tap()
        settle(1.5)
        try capture("pl-02-add-expense")
        app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Anuluj", "Zamknij", "Close"])).firstMatch.tap()

        for (tabTitle, name) in [("Salda", "pl-03-balances"), ("Aktywność", "pl-04-activity"), ("Profil", "pl-05-profile")] {
            tab(tabTitle).tap()
            settle(2)
            try capture(name)
        }

        openProfileRow("Ustawienia")
        try capture("pl-06-settings")
    }
}

/// A requested screen needs sample data the selected scenario doesn't have.
private struct MissingSampleData: Error, CustomStringConvertible {
    let description: String
}

private extension ScreenshotTestCase {
    func openProfileRow(_ title: String) {
        let row = app.buttons[title].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(title) row is missing")
        app.tapClearOfAskBar(row)
        settle(1.5)
    }

    /// Scrolls the list down far enough for the tab bar to minimize, without a fling.
    func minimizeTabBar() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
        settle(1.5)
    }

    func openAddFriend() {
        openProfile()
        openProfileRow("Friends")
        let add = app.buttons["Add a friend"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Add a friend button is missing")
        add.tap()
        settle(1.5)
    }

    /// A split expense of this month that the signed-in account created, so it can be edited: Weekly shop in the
    /// baseline, and one picked from each scenario in scripts/screenshots/scenarios.sql.
    func ownSplitExpenseRow() throws -> XCUIElement {
        let titles = [
            "month-up": "Big weekly shop",
            "month-down": "Groceries",
            "pending": "Uber home",
            "paid-for-others": "Groceries",
            "long-names": "Weekly groceries from the big supermarket",
            "large-amounts": "Flat deposit",
        ]
        let title: String
        if let scenario = Self.scenario {
            guard let scenarioTitle = titles[scenario] else {
                throw MissingSampleData(description: "Scenario '\(scenario)' has no split expense of yours this month for this screen")
            }
            title = scenarioTitle
        } else {
            title = "Weekly shop"
        }
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Seeded expense '\(title)' is missing. On screen: \(labelsOnScreen)")
        scrollClearOfBars(row)
        return row
    }

    /// Long-presses one of your own expenses until its menu opens, and returns the menu's Edit button. On CI's iOS 26
    /// simulator a press has gone unanswered with nothing covering the row, so it tries three times and logs each miss.
    @discardableResult
    func openMenu(of row: XCUIElement) -> XCUIElement {
        let edit = app.buttons["Edit"].firstMatch
        for attempt in 1...3 {
            row.press(forDuration: 1.2)
            if edit.waitForExistence(timeout: 5) { return edit }
            print("Long press \(attempt) didn't open the expense's menu")
        }
        XCTFail("The expense's menu didn't open after three long presses")
        return edit
    }

    /// Scrolls a row out from under the bars at the bottom or the top, which would take a tap or press meant for it.
    /// It drags slowly and holds, since a fling can carry the row from one to the other.
    func scrollClearOfBars(_ row: XCUIElement) {
        for _ in 0..<4 {
            let position = row.frame.midY / app.frame.height
            guard position > 0.6 || position < 0.18 else { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: position > 0.6 ? 0.3 : 0.7))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            settle(1)
        }
    }

    /// Scrolls a form until this control is near the top, with what follows it in view. A swipe can carry a long form
    /// past it. The control may not exist until it scrolls in.
    func scrollToUpperPart(_ control: XCUIElement) {
        for _ in 0..<8 where !control.exists || control.frame.midY > app.frame.height * 0.35 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            settle(0.5)
        }
    }

    /// Opens the details of ownSplitExpenseRow(), then one of its actions, which stacks over the details.
    func openActionOverDetails(_ labels: [String]) throws {
        try ownSplitExpenseRow().tap()
        chooseExpenseAction(labels)
    }

    /// Picks an action from the open expense details; its sheet stacks over them.
    func chooseExpenseAction(_ labels: [String]) {
        let action = app.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        // The actions scroll away with the top of the details, and the list may then drop them.
        if !action.waitForExistence(timeout: 3) || !action.isHittable { app.swipeDown() }
        XCTAssertTrue(action.waitForExistence(timeout: 5), "None of \(labels) is in the expense details")
        action.tap()
        settle(1.5)
    }

    /// Taps Cancel or Close in the sheet whose navigation bar has one of these titles. Stacked sheets each have a
    /// bar, so the title picks the right one.
    func closeSheet(titled titles: [String]) {
        let bar = app.navigationBars.matching(NSPredicate(format: "identifier IN %@", titles)).firstMatch
        // "Cancel" before iOS 26; the system close button (×, labelled "Close") from iOS 26.
        bar.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Close"])).firstMatch.tap()
        settle(1)
    }

    /// Toasts stay up longer in these runs, so one has to go before the next step.
    func swipeAway(_ toast: XCUIElement) {
        if toast.exists { toast.swipeDown() }
        settle(1)
    }

    /// Edge swipe back: the navigation bar's back button isn't reliably exposed to queries.
    func swipeBack() {
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5))
        edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        settle(1)
    }
}

extension ScreenshotTestCase {
    func captureUnseenHome() throws {
        app.terminate()
        // A fresh launch signs in again, and the debug override marks the two newest expenses as new.
        app.launchArguments += ["-seedUnseen", "2"]
        signIn()
        settle(3)
        try capture("home-unseen")
    }
}
