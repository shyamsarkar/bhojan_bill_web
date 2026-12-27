import test from "node:test";
import assert from "node:assert/strict";
import {
  areChargeInputsDisabled,
  canFinalizeCheckout,
  createSequenceGuard,
  executeCustomerLink,
  prepareItemCancellation,
  runItemMutationWithFlush,
  shouldApplySelectionResponse,
} from "./orderActions.ts";

test("areChargeInputsDisabled disables charge inputs during mutations and finalized orders (M5)", () => {
  assert.equal(areChargeInputsDisabled({ isFinalized: false, isMutating: false }), false);
  assert.equal(areChargeInputsDisabled({ isFinalized: false, isMutating: true }), true);
  assert.equal(areChargeInputsDisabled({ isFinalized: true, isMutating: false }), true);
  assert.equal(areChargeInputsDisabled({ isFinalized: true, isMutating: true }), true);
});

test("runItemMutationWithFlush blocks add-product and qty update when charge flush fails (M2)", async () => {
  let mutated = false;
  let reloaded = false;

  const outcome = await runItemMutationWithFlush({
    flushCharges: async () => ({ ok: false, error: "Discount save failed" }),
    mutateItem: async () => {
      mutated = true;
    },
    reloadOrder: async () => {
      reloaded = true;
      return { id: 1 };
    },
  });

  assert.equal(outcome.ok, false);
  assert.equal(outcome.stage, "charges");
  assert.equal(outcome.error, "Discount save failed");
  assert.equal(mutated, false);
  assert.equal(reloaded, false);
});

test("runItemMutationWithFlush executes mutation and reload after successful flush (M2)", async () => {
  const steps: string[] = [];

  const outcome = await runItemMutationWithFlush({
    flushCharges: async () => {
      steps.push("flush");
      return { ok: true, error: "" };
    },
    mutateItem: async () => {
      steps.push("mutate");
    },
    reloadOrder: async () => {
      steps.push("reload");
      return { id: 42 };
    },
  });

  assert.deepEqual(outcome, { ok: true, updatedOrder: { id: 42 } });
  assert.deepEqual(steps, ["flush", "mutate", "reload"]);
});

test("prepareItemCancellation flushes valid pending edits and aborts on flush failure (M3)", async () => {
  const calls: string[] = [];

  const failOutcome = await prepareItemCancellation({
    hasValidationError: false,
    discardInvalidConfirmed: false,
    flushCharges: async () => {
      calls.push("flush");
      return { ok: false, error: "Network error" };
    },
    cancelPending: () => calls.push("cancelPending"),
    waitForInFlight: async () => {
      calls.push("wait");
    },
  });
  assert.equal(failOutcome.ok, false);
  assert.equal(failOutcome.reason, "flush_failed");
  assert.deepEqual(calls, ["flush"]);

  calls.length = 0;
  const okOutcome = await prepareItemCancellation({
    hasValidationError: false,
    discardInvalidConfirmed: false,
    flushCharges: async () => {
      calls.push("flush");
      return { ok: true, error: "" };
    },
    cancelPending: () => calls.push("cancelPending"),
    waitForInFlight: async () => {
      calls.push("wait");
    },
  });
  assert.deepEqual(okOutcome, { ok: true, discardedInvalidEdits: false });
  assert.deepEqual(calls, ["flush", "wait"]);
});

test("prepareItemCancellation requires explicit confirmation to discard invalid charge edits (M3)", async () => {
  const calls: string[] = [];

  const blocked = await prepareItemCancellation({
    hasValidationError: true,
    discardInvalidConfirmed: false,
    flushCharges: async () => {
      calls.push("flush");
      return { ok: true, error: "" };
    },
    cancelPending: () => calls.push("cancelPending"),
    waitForInFlight: async () => {
      calls.push("wait");
    },
  });
  assert.equal(blocked.ok, false);
  assert.equal(blocked.reason, "validation_confirmation_required");
  assert.deepEqual(calls, []);

  const confirmedCalls: string[] = [];
  const confirmed = await prepareItemCancellation({
    hasValidationError: true,
    discardInvalidConfirmed: true,
    flushCharges: async () => {
      confirmedCalls.push("flush");
      return { ok: true, error: "" };
    },
    cancelPending: () => confirmedCalls.push("cancelPending"),
    waitForInFlight: async () => {
      confirmedCalls.push("wait");
    },
  });
  assert.deepEqual(confirmed, { ok: true, discardedInvalidEdits: true });
  assert.deepEqual(confirmedCalls, ["cancelPending", "wait"]);
});

test("executeCustomerLink flushes before customer fetch/link and preserves distinct error stages (M6, L4)", async () => {
  const steps: string[] = [];

  // Charge flush failure stops before touching customer APIs
  const flushFail = await executeCustomerLink({
    hasActiveOrder: true,
    flushCharges: async () => {
      steps.push("flush");
      return { ok: false, error: "Charge save failed" };
    },
    fetchOrCreateCustomer: async () => {
      steps.push("customer");
      return { id: 10, name: "Asha" };
    },
    linkCustomerToOrder: async () => {
      steps.push("updateOrder");
      return { id: 1 };
    },
    customerErrorMessage: () => "Customer not found",
    orderUpdateErrorMessage: () => "Failed to link customer to order",
  });
  assert.deepEqual(flushFail, { ok: false, stage: "charges", error: "Charge save failed" });
  assert.deepEqual(steps, ["flush"]);

  // Customer lookup error is classified as stage "customer"
  steps.length = 0;
  const lookupFail = await executeCustomerLink({
    hasActiveOrder: true,
    flushCharges: async () => {
      steps.push("flush");
      return { ok: true, error: "" };
    },
    fetchOrCreateCustomer: async () => {
      steps.push("customer");
      throw new Error("404");
    },
    linkCustomerToOrder: async () => {
      steps.push("updateOrder");
      return { id: 1 };
    },
    customerErrorMessage: () => "Customer not found. Create a new loyalty card.",
    orderUpdateErrorMessage: () => "Failed to link customer to order.",
  });
  assert.deepEqual(lookupFail, {
    ok: false,
    stage: "customer",
    error: "Customer not found. Create a new loyalty card.",
  });
  assert.deepEqual(steps, ["flush", "customer"]);

  // Order update error is NOT misreported as "Customer not found"
  steps.length = 0;
  const updateFail = await executeCustomerLink({
    hasActiveOrder: true,
    flushCharges: async () => {
      steps.push("flush");
      return { ok: true, error: "" };
    },
    fetchOrCreateCustomer: async () => {
      steps.push("customer");
      return { id: 10, name: "Asha" };
    },
    linkCustomerToOrder: async () => {
      steps.push("updateOrder");
      throw new Error("500");
    },
    customerErrorMessage: () => "Customer not found. Create a new loyalty card.",
    orderUpdateErrorMessage: () => "Failed to link customer to order.",
  });
  assert.deepEqual(updateFail, {
    ok: false,
    stage: "order_update",
    error: "Failed to link customer to order.",
  });
  assert.deepEqual(steps, ["flush", "customer", "updateOrder"]);

  // Success runs flush -> customer -> updateOrder in strict order
  steps.length = 0;
  const ok = await executeCustomerLink({
    hasActiveOrder: true,
    flushCharges: async () => {
      steps.push("flush");
      return { ok: true, error: "" };
    },
    fetchOrCreateCustomer: async () => {
      steps.push("customer");
      return { id: 10, name: "Asha" };
    },
    linkCustomerToOrder: async (cust) => {
      steps.push(`updateOrder:${cust.id}`);
      return { id: 1, customer_id: cust.id };
    },
    customerErrorMessage: () => "Customer not found",
    orderUpdateErrorMessage: () => "Failed to link customer to order",
  });
  assert.deepEqual(ok, {
    ok: true,
    customer: { id: 10, name: "Asha" },
    updatedOrder: { id: 1, customer_id: 10 },
  });
  assert.deepEqual(steps, ["flush", "customer", "updateOrder:10"]);
});

test("canFinalizeCheckout aborts when active order changed after flush (L1)", () => {
  assert.equal(canFinalizeCheckout({ capturedOrderId: 12, activeOrderId: 12 }), true);
  assert.equal(canFinalizeCheckout({ capturedOrderId: 12, activeOrderId: 99 }), false);
  assert.equal(canFinalizeCheckout({ capturedOrderId: 12, activeOrderId: null }), false);
});

test("createSequenceGuard prevents older parcel-list response from overwriting newer one (L2)", () => {
  const guard = createSequenceGuard();
  const seq1 = guard.next();
  const seq2 = guard.next();
  assert.equal(guard.isLatest(seq1), false);
  assert.equal(guard.isLatest(seq2), true);
  guard.invalidate();
  assert.equal(guard.isLatest(seq2), false);
});

test("shouldApplySelectionResponse prevents stale KOT completion from updating newer selection (L3)", () => {
  assert.equal(
    shouldApplySelectionResponse({
      capturedSeq: 5,
      currentSeq: 5,
      capturedOrderId: 10,
      activeOrderId: 10,
    }),
    true
  );
  assert.equal(
    shouldApplySelectionResponse({
      capturedSeq: 5,
      currentSeq: 6,
      capturedOrderId: 10,
      activeOrderId: 10,
    }),
    false
  );
  assert.equal(
    shouldApplySelectionResponse({
      capturedSeq: 5,
      currentSeq: 5,
      capturedOrderId: 10,
      activeOrderId: 20,
    }),
    false
  );
});
