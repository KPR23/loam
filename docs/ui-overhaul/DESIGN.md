# Loam design direction

## Product rule

Home answers how much I spent across all people. Balances answers who owes whom across all time. Repayments only change balances. Use existing accepted shares, proposal state and receipt-day exchange rates. Surface missing rates. Incoming unaccepted shares stay out of spending. Pending amounts fronted for others stay out of confirmed balances. Keep the existing value until a proposed edit is accepted. Refunded expenses remain visible and excluded.

Lunch at Lido was paid by me, 162 zł. Margherita 48 for me, rigatoni 42 for Ania, salad 36 for Kuba, fries 18 for me and Ania, water 12 for Ania and Kuba. Divide the unlisted 6 equally. My 48 + 9 + 2 = 59. Ania’s 42 + 9 + 6 + 2 = 59. Kuba’s 36 + 6 + 2 = 44. Converting a personal receipt reduces spending by 103. After both accept, 103 is due back. Assigning water to everyone instead gives 63, 57, 42.

## Home

Keep the total stable. Categories fans out to major categories and combines the tail. Pace stacks cumulative category totals against a dashed prior period. Split mix connects personal and shared portions to categories. Payments explains paid minus other portions plus my share covered by others. Company counts a group receipt once. Keep the month global when filtering receipts. The chart menu offers direct selection and Simple view. Hide graphics for empty months.

Start in Loam/Features/Home/{HomeView,SpendingFlow,SpendingPace,HomeExpenseRow,HomeTheme}.swift and Loam/Features/Root/MainTabView.swift. Data comes from Loam/Data/ExpenseStore.swift and Loam/Data/Models/ExpenseRecord.swift.

## Visual and interaction rules

Soft white #FDFCF9, near-black #111213, clay #B63B15 or peach #FF986E. Respect chosen accents. Flat content, confident rounded totals, restrained secondary text. Native glass for controls and navigation. Stable flower identity by user ID, preserving real photos. Give thin branches accessible text targets. Prefer 44 pt controls and layouts adapting to text size. Translate new strings into Polish in Loam/Resources/Localizable.xcstrings.

Keep scan metadata and drafts intact on cancellation. Derive portions and unlisted remainder from Loam/Domain/ItemSplit.swift and ItemSplitDraft.swift using integer minor units and existing payer rounding. Preserve automatic two-person percentage complements. Separate paid amounts from personal shares.

## Identity

Weave has the clearest crossing at 29 pt. Fan most closely mirrors Home. Fold uses a continuous ribbon, Strata a layered circle, Turn a geometric flower. Editable SVG and opaque 1024 px PNG files live under LoamIcons/Icons alongside the local gallery.
