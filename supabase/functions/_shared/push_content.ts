// Turns an activity event into the text of a push. Mirrors ActivityEvent.headline
// in the app and the category rules in private.notification_category.

export interface PushEvent {
  kind: string;
  actor_id: string;
  actor_name: string;
  recipient_id: string | null;
  recipient_name: string | null;
  expense_id: string | null;
  repayment_id: string | null;
  expense_title: string;
  affected_share_minor: number;
  currency: string;
}

export interface PushContent {
  title: string;
  body: string;
  category: "requests" | "replies" | "changes" | "repayments";
  // The same text as keys of the app's string catalog, for builds that can translate it.
  titleLocKey?: string;
  locKey: string;
  locArgs: string[];
}

// Keys in Loam/Resources/Localizable.xcstrings; the English text is the key.
// scripts/check-localizations.py checks each is there. A build only knows the keys it shipped with,
// so a new key needs a higher version here and in SupabaseNotificationRepository, and pushAlert must
// send it only to devices at that version.
export const PUSH_STRINGS_VERSION = 1;
export const PUSH_STRINGS = {
  expense: "Expense",
  repayment: "Repayment",
  shared: "%@ shared this with you",
  accepted: "%@ accepted this expense",
  rejected: "%@ declined this expense",
  acceptedYours: "%@ accepted your changes",
  acceptedTheirs: "%@ accepted %@'s changes",
  rejectedYours: "%@ declined your changes",
  rejectedTheirs: "%@ declined %@'s changes",
  edited: "%@ edited this expense",
  participantRemoved: "%@ removed you from this expense",
  deleted: "%@ deleted this expense",
  proposalCreated: "%@ suggested changes",
  autoAccepted: "This expense was accepted automatically",
  proposalSuperseded: "%@'s suggested changes were replaced",
  refunded: "%@ marked this as a refund — check your balance",
  refundUndone: "%@ undid the refund on this expense",
  repaymentRecorded: "%@ paid you back %@",
  repaymentReceived: "%@ recorded that you paid them back %@",
  repaymentReversed: "%@ reversed a repayment of %@",
} as const;

const REQUESTS = new Set(["shared", "proposal_created"]);
const REPLIES = new Set(["accepted", "rejected", "proposal_accepted", "proposal_rejected", "auto_accepted"]);
const REPAYMENTS = new Set(["repayment_recorded", "repayment_reversed", "repayment_received"]);

export function notificationCategory(kind: string): PushContent["category"] {
  if (REQUESTS.has(kind)) return "requests";
  if (REPLIES.has(kind)) return "replies";
  if (REPAYMENTS.has(kind)) return "repayments";
  return "changes";
}

function possessive(name: string): string {
  return name.endsWith("s") ? `${name}'` : `${name}'s`;
}

function money(minor: number, currency: string): string {
  try {
    return new Intl.NumberFormat("pl-PL", { style: "currency", currency }).format(minor / 100);
  } catch {
    return `${(minor / 100).toFixed(2)} ${currency}`;
  }
}

// Fills a key's %@ placeholders in order, as iOS does, but writes "Chris'" rather than "Chris's".
function english(key: string, args: string[]): string {
  let next = 0;
  return key.replace(/%@('s)?/g, (_, owns) => owns ? possessive(args[next++]) : args[next++]);
}

// Returns null for kinds this build doesn't know, so a newer app version's events never send garbage.
export function pushContent(event: PushEvent, viewerId: string): PushContent | null {
  const actor = event.actor_name || "Someone";
  const recipient = event.recipient_name ?? "a participant";
  const yours = event.recipient_id === viewerId;
  const expenseTitle = event.expense_title.trim();
  const category = notificationCategory(event.kind);
  const push = (locKey: string, locArgs: string[], title: string, titleLocKey?: string): PushContent => ({
    title, body: english(locKey, locArgs), category, locKey, locArgs, ...(titleLocKey ? { titleLocKey } : {}),
  });
  const expense = (locKey: string, ...args: string[]) =>
    expenseTitle ? push(locKey, args, expenseTitle) : push(locKey, args, PUSH_STRINGS.expense, PUSH_STRINGS.expense);
  const repayment = (locKey: string) =>
    push(locKey, [actor, money(event.affected_share_minor, event.currency)], PUSH_STRINGS.repayment, PUSH_STRINGS.repayment);
  switch (event.kind) {
    case "shared": return expense(PUSH_STRINGS.shared, actor);
    case "accepted": return expense(PUSH_STRINGS.accepted, actor);
    case "rejected": return expense(PUSH_STRINGS.rejected, actor);
    case "proposal_accepted":
      return yours ? expense(PUSH_STRINGS.acceptedYours, actor) : expense(PUSH_STRINGS.acceptedTheirs, actor, recipient);
    case "proposal_rejected":
      return yours ? expense(PUSH_STRINGS.rejectedYours, actor) : expense(PUSH_STRINGS.rejectedTheirs, actor, recipient);
    case "edited": return expense(PUSH_STRINGS.edited, actor);
    case "participant_removed": return expense(PUSH_STRINGS.participantRemoved, actor);
    case "deleted": return expense(PUSH_STRINGS.deleted, actor);
    case "proposal_created": return expense(PUSH_STRINGS.proposalCreated, actor);
    case "auto_accepted": return expense(PUSH_STRINGS.autoAccepted);
    case "proposal_superseded": return expense(PUSH_STRINGS.proposalSuperseded, actor);
    case "refunded": return expense(PUSH_STRINGS.refunded, actor);
    case "refund_undone": return expense(PUSH_STRINGS.refundUndone, actor);
    case "repayment_recorded": return repayment(PUSH_STRINGS.repaymentRecorded);
    case "repayment_received": return repayment(PUSH_STRINGS.repaymentReceived);
    case "repayment_reversed": return repayment(PUSH_STRINGS.repaymentReversed);
    default: return null;
  }
}

// Keys only for builds that registered as having them: older ones would show the key, not a
// translation, so they keep getting English text.
export function pushAlert(content: PushContent, pushStrings: number): Record<string, unknown> {
  if (pushStrings < PUSH_STRINGS_VERSION) return { title: content.title, body: content.body };
  return {
    ...(content.titleLocKey ? { "title-loc-key": content.titleLocKey } : { title: content.title }),
    "loc-key": content.locKey,
    "loc-args": content.locArgs,
  };
}
