# Iteration plan

## Implemented

- [x] Soft white and dark appearance, geometric flower fallbacks and native controls.
- [x] Five swipeable views of monthly spending, receipt filtering, persistent Simple view and optional Statistics.
- [x] Home and Balances tabs, separate Add on compact iOS 26+, Activity and Profile sheets, toolbar access to existing Ask Loam.
- [x] Quick entry, category shortcuts, split preview, item assignment editor and live remainder. Existing receipt scanning, exact amounts and percentages retained.
- [x] Real Simulator gallery and five icon studies. Installed icon unchanged.

## Suggested next passes

1. [x] **Keep the sheet regression covered.** The focused demo UI test opens Sparkling water from Edit split, checks that Everyone raises the share from 59 zł to 63 zł, verifies closing the editor preserves the draft, and checks that saving applies the new share. Passed on Loam UI Review.
2. [ ] **Check small screens and accessibility.** Try long Polish names, Dynamic Type, VoiceOver and Reduce Motion. Exercise filters, clearing, 0, 1, 99/1, all shared, hundreds of receipts, mixed currencies and unequal months.
   - Home now stacks the spending controls and receipt amounts at larger text sizes. Payments filters by amount paid, others’ shares, paid for you and your spending. Pace ignores taps in the previous-month-only tail. All 22 summary tests and the three focused UI tests passed on Loam UI Review. Polish strings passed.
3. [ ] **Validate collaboration with safe test accounts.** Test push and Siri routing during another sheet, badges, pending, rejection, proposals, partial repayments and refunds. Check both balance directions and multiple currencies. The demo gallery has credits only. Verify OCR on device.
4. [ ] **Refine after user review.** Consider sequential assignment for long receipts, per-person drill-down and clearer review of spending changes. Hide redundant unchanged arrows. Keep Statistics opt-in. Ask Loam uses the existing query engine. Arbitrary financial questions remain future scope.
5. [ ] **Icon selection.** Compare Weave and Fan at app size alongside Fold, Strata and Turn. Await selection before replacing the installed icon.

Before merging, run relevant full suites on the final revision, check Polish strings, inspect staged files for fixtures and verify actual Simulator screens.
