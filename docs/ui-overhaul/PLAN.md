# Iteration plan

## Implemented

- [x] Soft white and dark appearance, geometric flower fallbacks and native controls.
- [x] Five swipeable views of monthly spending, receipt filtering, persistent Simple view and optional Statistics.
- [x] Home and Balances tabs, separate Add on compact iOS 26+, Activity and Profile sheets, toolbar access to existing Ask Loam.
- [x] Quick entry, category shortcuts, split preview, item assignment editor and live remainder. Existing receipt scanning, exact amounts and percentages retained.
- [x] Real Simulator gallery and five icon studies. Installed icon unchanged.

- [x] Integrated the fetched upstream changes through `b931b13`. Fast entry keeps the title, category shortcuts, split and scan controls with the native decimal keyboard. Repayments use the same amount entry and scroll above pinned actions.

## Suggested next passes

1. [x] **Keep the sheet regression covered.** The focused demo UI test opens Sparkling water from Edit split, checks that Everyone raises the share from 59 zł to 63 zł, verifies closing the editor preserves the draft, and checks that saving applies the new share. Passed on Loam UI Review.
2. [ ] **Check small screens and accessibility.** Try long Polish names, Dynamic Type, VoiceOver and Reduce Motion. Exercise filters, clearing, 0, 1, 99/1, all shared, hundreds of receipts, mixed currencies and unequal months.
   - Home now stacks the spending controls and receipt amounts at larger text sizes. Payments filters by amount paid, others’ shares, paid for you and your spending. Pace ignores taps in the previous-month-only tail. All 22 summary tests and the three focused UI tests passed on Loam UI Review. Polish strings passed.
   - On iPhone SE (iOS 18.6), verified native Add entry, Payments filtering with Polish accessibility text, and Activity and Profile entry points. Balances now stack names, direction and currency amounts at accessibility sizes. Simulator captures cover the compact light and dark layouts. VoiceOver, Reduce Motion and high-volume data checks remain open.
3. [ ] **Validate collaboration with safe test accounts.** Test push and Siri routing during another sheet, badges, pending, rejection, proposals, partial repayments and refunds. Check both balance directions and multiple currencies. In offline demo, a 12.50 zł repayment received against a 59 zł balance leaves 46.50 zł owed and keeps monthly spending at 59 zł. On iPhone SE, repaid a 60 € debt while PLN and USD credits and a 110 zł pending share were listed separately. Verify OCR on device.
4. [ ] **Refine after user review.** Consider sequential assignment for long receipts, per-person drill-down and clearer review of spending changes. Hide redundant unchanged arrows. Keep Statistics opt-in. Ask Loam uses the existing query engine. Arbitrary financial questions remain future scope.
5. [ ] **Icon selection.** Compare Weave and Fan at app size alongside Fold, Strata and Turn. Await selection before replacing the installed icon.

Before merging, run relevant full suites on the final revision, check Polish strings, inspect staged files for fixtures and verify actual Simulator screens.
