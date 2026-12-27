import type { FlushResult } from "./billing.ts";

export function areChargeInputsDisabled(params: {
  isFinalized: boolean;
  isMutating: boolean;
}): boolean {
  return params.isFinalized || params.isMutating;
}

export function canFinalizeCheckout(params: {
  capturedOrderId: number;
  activeOrderId: number | null;
}): boolean {
  return params.activeOrderId !== null && params.activeOrderId === params.capturedOrderId;
}

export function shouldApplySelectionResponse(params: {
  capturedSeq: number;
  currentSeq: number;
  capturedOrderId: number;
  activeOrderId: number | null;
}): boolean {
  return (
    params.capturedSeq === params.currentSeq &&
    params.activeOrderId !== null &&
    params.activeOrderId === params.capturedOrderId
  );
}

export interface SequenceGuard {
  next: () => number;
  isLatest: (seq: number) => boolean;
  invalidate: () => void;
}

export function createSequenceGuard(): SequenceGuard {
  let seq = 0;
  return {
    next() {
      seq += 1;
      return seq;
    },
    isLatest(candidate) {
      return candidate === seq;
    },
    invalidate() {
      seq += 1;
    },
  };
}

export interface PrepareItemCancellationParams {
  hasValidationError: boolean;
  discardInvalidConfirmed: boolean;
  flushCharges: () => Promise<FlushResult>;
  cancelPending: () => void;
  waitForInFlight: () => Promise<void>;
}

export type PrepareItemCancellationResult =
  | { ok: true; discardedInvalidEdits: boolean }
  | { ok: false; reason: "validation_confirmation_required" | "flush_failed"; error: string };

/**
 * Ensure pending charge edits are never silently discarded during item cancellation:
 * - Valid pending/in-flight/failed charge edits must flush successfully first.
 * - Invalid edits block cancellation unless the user explicitly confirms discarding them.
 * - Always waits for any in-flight charge PATCH to settle before proceeding.
 */
export async function prepareItemCancellation(
  params: PrepareItemCancellationParams
): Promise<PrepareItemCancellationResult> {
  if (params.hasValidationError) {
    if (!params.discardInvalidConfirmed) {
      return {
        ok: false,
        reason: "validation_confirmation_required",
        error: "Resolve invalid charge inputs or confirm discarding them before cancelling the item.",
      };
    }
    params.cancelPending();
    await params.waitForInFlight();
    return { ok: true, discardedInvalidEdits: true };
  }

  const flushRes = await params.flushCharges();
  if (!flushRes.ok) {
    return {
      ok: false,
      reason: "flush_failed",
      error: flushRes.error || "Failed to save pending charges.",
    };
  }
  await params.waitForInFlight();
  return { ok: true, discardedInvalidEdits: false };
}

export interface ExecuteCustomerLinkParams<TCustomer, TOrder> {
  hasActiveOrder: boolean;
  flushCharges: () => Promise<FlushResult>;
  fetchOrCreateCustomer: () => Promise<TCustomer>;
  linkCustomerToOrder: (customer: TCustomer) => Promise<TOrder>;
  customerErrorMessage: (error: unknown) => string;
  orderUpdateErrorMessage: (error: unknown) => string;
}

export type ExecuteCustomerLinkResult<TCustomer, TOrder> =
  | { ok: true; customer: TCustomer; updatedOrder: TOrder | null }
  | { ok: false; stage: "charges" | "customer" | "order_update"; error: string };

/**
 * Strictly orders customer lookup/create + order linking:
 * 1. Flush pending/failed charges first (never mutate customer UI if this fails).
 * 2. Lookup or register the customer.
 * 3. Persist customer_id onto the order.
 * Returns distinct failure stages so order-update errors are never misreported
 * as "Customer not found".
 */
export async function executeCustomerLink<TCustomer, TOrder>(
  params: ExecuteCustomerLinkParams<TCustomer, TOrder>
): Promise<ExecuteCustomerLinkResult<TCustomer, TOrder>> {
  if (params.hasActiveOrder) {
    const flushed = await params.flushCharges();
    if (!flushed.ok) {
      return {
        ok: false,
        stage: "charges",
        error: flushed.error || "Failed to save pending charges.",
      };
    }
  }

  let customer: TCustomer;
  try {
    customer = await params.fetchOrCreateCustomer();
  } catch (error) {
    return {
      ok: false,
      stage: "customer",
      error: params.customerErrorMessage(error),
    };
  }

  if (!params.hasActiveOrder) {
    return { ok: true, customer, updatedOrder: null };
  }

  try {
    const updatedOrder = await params.linkCustomerToOrder(customer);
    return { ok: true, customer, updatedOrder };
  } catch (error) {
    return {
      ok: false,
      stage: "order_update",
      error: params.orderUpdateErrorMessage(error),
    };
  }
}

export interface RunItemMutationWithFlushParams<TOrder> {
  flushCharges: () => Promise<FlushResult>;
  mutateItem: () => Promise<void>;
  reloadOrder: () => Promise<TOrder>;
}

export type RunItemMutationWithFlushResult<TOrder> =
  | { ok: true; updatedOrder: TOrder }
  | { ok: false; stage: "charges" | "mutation"; error: string; rawError?: unknown };

/**
 * Unconditionally flushes pending/in-flight/failed charge state before running an
 * item add/update/delete mutation so failed edits are never silently overwritten.
 */
export async function runItemMutationWithFlush<TOrder>(
  params: RunItemMutationWithFlushParams<TOrder>
): Promise<RunItemMutationWithFlushResult<TOrder>> {
  const flushed = await params.flushCharges();
  if (!flushed.ok) {
    return {
      ok: false,
      stage: "charges",
      error: flushed.error || "Failed to save pending charges.",
    };
  }

  try {
    await params.mutateItem();
    const updatedOrder = await params.reloadOrder();
    return { ok: true, updatedOrder };
  } catch (error) {
    return { ok: false, stage: "mutation", error: "", rawError: error };
  }
}
