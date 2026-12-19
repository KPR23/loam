# Iteration plan

## Implemented

- [x] Soft white and dark appearance, geometric flower fallbacks and native controls.
- [x] Five swipeable views of monthly spending, receipt filtering, persistent Simple view and optional Statistics.
- [x] Home and Balances tabs, separate Add on compact iOS 26+, Activity and Profile sheets, toolbar access to existing Ask Loam.
- [x] Quick entry, category shortcuts, split preview, item assignment editor and live remainder. Existing receipt scanning, exact amounts and percentages retained.
- [x] Real Simulator gallery and five icon studies. Installed icon unchanged.

## Suggested next passes

1. [ ] **Keep the sheet regression covered.** Add a permanent focused UI test with demo data. Open a shared expense, Edit split, scroll to the water, tap it and assert “Who shared it?” appears. Check Everyone changes 59 to 63, Cancel preserves the draft and Save updates it. A tap-only check missed the sheet closing. Keep presentation on the parent form. See ExpenseItemsSection, SplitExpenseSheet, AddExpenseView and ProposeEditSheet.
2. [ ] **Check small screens and accessibility.** Try long Polish names, Dynamic Type, VoiceOver and Reduce Motion. Exercise filters, clearing, 0, 1, 99/1, all shared, hundreds of receipts, mixed currencies and unequal months.
3. [ ] **Validate collaboration with safe test accounts.** Test push and Siri routing during another sheet, badges, pending, rejection, proposals, partial repayments and refunds. Check both balance directions and multiple currencies. The demo gallery has credits only. Verify OCR on device.
4. [ ] **Refine after user review.** Consider sequential assignment for long receipts, per-person drill-down and clearer review of spending changes. Hide redundant unchanged arrows. Keep Statistics opt-in. Ask Loam uses the existing query engine. Arbitrary financial questions remain future scope.
5. [ ] **Icon selection.** Compare Weave and Fan at app size alongside Fold, Strata and Turn. Await selection before replacing the installed icon.

Before merging, run relevant full suites on the final revision, check Polish strings, inspect staged files for fixtures and verify actual Simulator screens.
