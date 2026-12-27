import test from "node:test";
import assert from "node:assert/strict";
import {
  createChargeSaveController,
  createLatestRequestGuard,
  extractApiError,
  formatINR,
  formatOrderItemCount,
  formatPercentOfSubtotal,
  MAX_MONETARY_AMOUNT,
  MISSING_VALUE_DISPLAY,
  parseDecimal,
  resolveOrderItemCount,
  validateFixedChargeInput,
  type ChargeSnapshot,
} from "./billing.ts";

interface Deferred<T> {
  promise: Promise<T>;
  resolve: (value: T) => void;
  reject: (reason: unknown) => void;
}

function createDeferred<T>(): Deferred<T> {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

test("parseDecimal strictly parses backend decimal strings and rejects malformed values", () => {
  assert.equal(parseDecimal("473.00"), 473);
  assert.equal(parseDecimal("-0.50"), -0.5);
  assert.equal(parseDecimal("250.0"), 250);
  assert.equal(parseDecimal(12.5), 12.5);

  assert.equal(parseDecimal(""), null);
  assert.equal(parseDecimal("   "), null);
  assert.equal(parseDecimal("abc"), null);
  assert.equal(parseDecimal("12.34abc"), null);
  assert.equal(parseDecimal("1e2"), null);
  assert.equal(parseDecimal(null), null);
  assert.equal(parseDecimal(undefined), null);
  assert.equal(parseDecimal(Number.NaN), null);
  assert.equal(parseDecimal(Number.POSITIVE_INFINITY), null);
});

test("formatINR distinguishes missing/malformed values from real zero and rounds half-up", () => {
  assert.equal(formatINR("0.00"), "₹0.00");
  assert.equal(formatINR(0), "₹0.00");
  assert.equal(formatINR("1000.00"), "₹1,000.00");
  assert.equal(formatINR("1234567.8"), "₹12,34,567.80");
  assert.equal(formatINR("-0.50"), "-₹0.50");
  assert.equal(formatINR("1.005"), "₹1.01");
  assert.equal(formatINR("1.004"), "₹1.00");
  assert.equal(formatINR("250.5"), "₹250.50");

  assert.equal(formatINR(1e-7), "₹0.00");
  assert.equal(formatINR(-1e-7), "₹0.00");
  assert.equal(formatINR(5e-3), "₹0.01");
  assert.equal(formatINR(1.23e4), "₹12,300.00");

  assert.equal(formatINR(null), MISSING_VALUE_DISPLAY);
  assert.equal(formatINR(undefined), MISSING_VALUE_DISPLAY);
  assert.equal(formatINR(""), MISSING_VALUE_DISPLAY);
  assert.equal(formatINR("abc"), MISSING_VALUE_DISPLAY);
  assert.equal(formatINR("1e2"), MISSING_VALUE_DISPLAY);
  assert.equal(formatINR("1e-7"), MISSING_VALUE_DISPLAY);
  assert.equal(formatINR("12.3x"), MISSING_VALUE_DISPLAY);
  assert.equal(formatINR(Number.NaN), MISSING_VALUE_DISPLAY);
});

test("formatPercentOfSubtotal computes helper percentages and returns em dash for zero subtotal", () => {
  assert.equal(formatPercentOfSubtotal("100.00", "500.00"), "20% of ₹500.00 subtotal");
  assert.equal(formatPercentOfSubtotal("50.00", "500.00"), "10% of ₹500.00 subtotal");
  assert.equal(formatPercentOfSubtotal("100.00", "300.00"), "33.33% of ₹300.00 subtotal");
  assert.equal(formatPercentOfSubtotal("50.00", "0.00"), MISSING_VALUE_DISPLAY);
  assert.equal(formatPercentOfSubtotal("0.00", "0.00"), MISSING_VALUE_DISPLAY);
  assert.equal(formatPercentOfSubtotal("abc", "500.00"), MISSING_VALUE_DISPLAY);
  assert.equal(formatPercentOfSubtotal("-10", "500.00"), MISSING_VALUE_DISPLAY);
});

test("validateFixedChargeInput uses half-up rounding and rejects empty, negative, malformed, and over-limit inputs", () => {
  // Half-up rounding matching Rails BigDecimal
  assert.deepEqual(validateFixedChargeInput("1.005", "100.00", "discount"), {
    normalizedValue: "1.01",
    error: "",
  });
  assert.deepEqual(validateFixedChargeInput("1.004", "100.00", "discount"), {
    normalizedValue: "1.00",
    error: "",
  });
  assert.deepEqual(validateFixedChargeInput("0", "500.00", "discount"), {
    normalizedValue: "0.00",
    error: "",
  });

  // Empty input is explicitly rejected (never silently coerced to "0.00")
  assert.match(validateFixedChargeInput("", "500.00", "discount").error, /required/i);
  assert.match(validateFixedChargeInput("   ", "500.00", "service_charge").error, /required/i);
  assert.equal(validateFixedChargeInput("", "500.00", "discount").normalizedValue, null);

  // Discount vs subtotal
  assert.deepEqual(validateFixedChargeInput("500", "500.00", "discount"), {
    normalizedValue: "500.00",
    error: "",
  });
  assert.match(validateFixedChargeInput("500.01", "500.00", "discount").error, /exceed subtotal/i);
  assert.match(validateFixedChargeInput("-5", "500.00", "discount").error, /negative/i);
  assert.match(validateFixedChargeInput("abc", "500.00", "discount").error, /valid monetary/i);
  assert.match(validateFixedChargeInput("1e2", "500.00", "discount").error, /valid monetary/i);

  // Max monetary amount and one cent above it
  assert.deepEqual(validateFixedChargeInput("99999999.99", "100.00", "service_charge"), {
    normalizedValue: "99999999.99",
    error: "",
  });
  assert.match(
    validateFixedChargeInput("100000000.00", "100.00", "service_charge").error,
    /cannot exceed/i
  );
  assert.match(
    validateFixedChargeInput(String(MAX_MONETARY_AMOUNT + 0.01), "100.00", "service_charge").error,
    /cannot exceed/i
  );
  assert.match(
    validateFixedChargeInput("99999999.995", "100.00", "service_charge").error,
    /cannot exceed/i
  );
  assert.match(validateFixedChargeInput("-1", "100.00", "service_charge").error, /negative/i);
});

test("resolveOrderItemCount and formatOrderItemCount use item_count safely", () => {
  assert.equal(resolveOrderItemCount({ item_count: 3 }), 3);
  assert.equal(resolveOrderItemCount({ item_count: 0 }), 0);
  assert.equal(formatOrderItemCount({ item_count: 0 }), "0");
  assert.equal(formatOrderItemCount({ item_count: 4 }), "4");

  // Fallback to order_items when present
  assert.equal(resolveOrderItemCount({ order_items: [{ quantity: 2 }, { quantity: 1 }] }), 3);

  // Missing both never invents 0
  assert.equal(resolveOrderItemCount({}), null);
  assert.equal(formatOrderItemCount({}), MISSING_VALUE_DISPLAY);
});

test("createLatestRequestGuard prevents stale PATCH responses from overwriting newer state", () => {
  const guard = createLatestRequestGuard();
  const seq1 = guard.next(10);
  const seq2 = guard.next(10);

  assert.equal(guard.isLatest(10, seq1), false);
  assert.equal(guard.isLatest(10, seq2), true);

  const seq3 = guard.next(20);
  assert.equal(guard.isLatest(10, seq2), false);
  assert.equal(guard.isLatest(20, seq3), true);

  guard.invalidate();
  assert.equal(guard.isLatest(20, seq3), false);
});

test("createChargeSaveController serializes PATCH requests and persists latest snapshot", async () => {
  const calls: { orderId: number; snapshot: ChargeSnapshot; deferred: Deferred<ChargeSnapshot> }[] = [];
  const savedSnapshots: ChargeSnapshot[] = [];
  let inFlightCount = 0;
  let maxConcurrent = 0;

  const controller = createChargeSaveController<ChargeSnapshot>({
    debounceMs: 5,
    saveFn: (orderId, snapshot) => {
      inFlightCount += 1;
      maxConcurrent = Math.max(maxConcurrent, inFlightCount);
      const deferred = createDeferred<ChargeSnapshot>();
      calls.push({ orderId, snapshot, deferred });
      return deferred.promise.finally(() => {
        inFlightCount -= 1;
      });
    },
    onSaved: (_orderId, updated) => {
      savedSnapshots.push(updated);
    },
  });

  controller.setActiveOrder(1);
  controller.schedule(1, { discount: "100.00", serviceCharge: "0.00" });

  // Trigger PATCH A immediately via flush
  const flushA = controller.flush(1);
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].snapshot, { discount: "100.00", serviceCharge: "0.00" });

  // While PATCH A is in flight, user enters B then C; neither starts yet
  controller.schedule(1, { discount: "50.00", serviceCharge: "10.00" });
  controller.schedule(1, { discount: "20.00", serviceCharge: "15.00" });
  assert.equal(calls.length, 1);

  // Resolve PATCH A; older snapshot must NOT invoke onSaved because newer desired exists
  calls[0].deferred.resolve(calls[0].snapshot);
  await new Promise((r) => setTimeout(r, 10));

  assert.equal(calls.length, 2);
  assert.equal(maxConcurrent, 1);
  assert.deepEqual(calls[1].snapshot, { discount: "20.00", serviceCharge: "15.00" });
  assert.equal(savedSnapshots.length, 0);

  // Resolve PATCH B (the latest snapshot C)
  calls[1].deferred.resolve(calls[1].snapshot);
  const res = await flushA;
  assert.deepEqual(res, { ok: true, error: "" });
  assert.deepEqual(savedSnapshots, [{ discount: "20.00", serviceCharge: "15.00" }]);
  assert.equal(controller.hasPendingOrInFlight(), false);
  controller.dispose();
});

test("createChargeSaveController clears pending/in-flight state on failure and blocks flush", async () => {
  const errors: string[] = [];
  const controller = createChargeSaveController<ChargeSnapshot>({
    debounceMs: 5,
    saveFn: async () => {
      throw { response: { data: { error: "Discount exceeds subtotal" } } };
    },
    onError: (_orderId, msg) => {
      errors.push(msg);
    },
  });

  controller.setActiveOrder(7);
  controller.schedule(7, { discount: "800.00", serviceCharge: "0.00" });

  const result = await controller.flush(7);
  assert.equal(result.ok, false);
  assert.equal(result.error, "Discount exceeds subtotal");
  assert.deepEqual(errors, ["Discount exceeds subtotal"]);
  assert.equal(controller.hasPendingOrInFlight(), false);
  assert.equal(controller.getStatus().pendingSnapshot, null);

  // Subsequent flush stays blocked until error is cleared or replaced by a valid save
  const blockedAgain = await controller.flush(7);
  assert.equal(blockedAgain.ok, false);
  assert.equal(blockedAgain.error, "Discount exceeds subtotal");

  controller.dispose();
});

test("createChargeSaveController ignores stale order response after switching orders", async () => {
  const deferred1 = createDeferred<ChargeSnapshot>();
  const savedFor: number[] = [];

  const controller = createChargeSaveController<ChargeSnapshot>({
    debounceMs: 5,
    saveFn: (orderId, snapshot) => {
      if (orderId === 1) return deferred1.promise;
      return Promise.resolve(snapshot);
    },
    onSaved: (orderId) => {
      savedFor.push(orderId);
    },
  });

  controller.setActiveOrder(1);
  controller.schedule(1, { discount: "10.00", serviceCharge: "0.00" });
  const flush1 = controller.flush(1);

  // Switch active order to 2 before order 1's response resolves
  controller.setActiveOrder(2);
  deferred1.resolve({ discount: "10.00", serviceCharge: "0.00" });
  await flush1;

  assert.deepEqual(savedFor, []);
  controller.dispose();
});

test("createChargeSaveController revalidates pending discount when subtotal decreases", async () => {
  let saveCalls = 0;
  const controller = createChargeSaveController<ChargeSnapshot>({
    debounceMs: 20,
    saveFn: async (_orderId, snapshot) => {
      saveCalls += 1;
      return snapshot;
    },
  });

  controller.setActiveOrder(3);
  controller.schedule(3, { discount: "50.00", serviceCharge: "0.00" });

  // Subtotal drops below pending discount
  const check = controller.revalidateAgainstSubtotal("30.00");
  assert.equal(check.valid, false);
  assert.match(check.error, /exceed subtotal/i);

  const flushRes = await controller.flush(3);
  assert.equal(flushRes.ok, false);
  assert.equal(saveCalls, 0);
  assert.equal(controller.hasPendingOrInFlight(), false);
  controller.dispose();
});

test("createChargeSaveController clears debounce timer when draining B after A (M1)", async () => {
  const calls: { orderId: number; snapshot: ChargeSnapshot; deferred: Deferred<ChargeSnapshot> }[] = [];
  const savedSnapshots: ChargeSnapshot[] = [];

  const controller = createChargeSaveController<ChargeSnapshot>({
    debounceMs: 25,
    saveFn: (orderId, snapshot) => {
      const deferred = createDeferred<ChargeSnapshot>();
      calls.push({ orderId, snapshot, deferred });
      return deferred.promise;
    },
    onSaved: (_orderId, updated) => {
      savedSnapshots.push(updated);
    },
  });

  controller.setActiveOrder(1);
  controller.schedule(1, { discount: "100.00", serviceCharge: "0.00" });

  // 1. Start PATCH A immediately via flush
  const flushPromise = controller.flush(1);
  assert.equal(calls.length, 1);

  // 2. Schedule B while A is in flight (starts debounce timer)
  controller.schedule(1, { discount: "20.00", serviceCharge: "10.00" });

  // 3. Resolve A -> B is drained immediately and its debounce timer is cleared
  calls[0].deferred.resolve(calls[0].snapshot);
  await new Promise((r) => setTimeout(r, 5));
  assert.equal(calls.length, 2);
  assert.deepEqual(calls[1].snapshot, { discount: "20.00", serviceCharge: "10.00" });

  // 4. Resolve B and await flush
  calls[1].deferred.resolve(calls[1].snapshot);
  const res = await flushPromise;
  assert.deepEqual(res, { ok: true, error: "" });
  assert.equal(controller.hasPendingOrInFlight(), false);
  assert.equal(controller.getStatus().isPending, false);
  assert.equal(controller.getStatus().isSaving, false);
  assert.deepEqual(savedSnapshots, [{ discount: "20.00", serviceCharge: "10.00" }]);

  // 5. Wait past debounce interval -> no duplicate PATCH occurs
  await new Promise((r) => setTimeout(r, 40));
  assert.equal(calls.length, 2);
  controller.dispose();
});

test("createChargeSaveController saves newer snapshot B after PATCH A fails and leaves no timer (M1)", async () => {
  const calls: ChargeSnapshot[] = [];
  const saved: ChargeSnapshot[] = [];
  const errors: string[] = [];

  const controller = createChargeSaveController<ChargeSnapshot>({
    debounceMs: 25,
    saveFn: async (_orderId, snapshot) => {
      calls.push(snapshot);
      if (calls.length === 1) {
        controller.schedule(1, { discount: "20.00", serviceCharge: "0.00" });
        throw { response: { data: { error: "Temporary failure" } } };
      }
      return snapshot;
    },
    onSaved: (_orderId, updated) => saved.push(updated),
    onError: (_orderId, msg) => errors.push(msg),
  });

  controller.setActiveOrder(1);
  controller.schedule(1, { discount: "10.00", serviceCharge: "0.00" });
  const res = await controller.flush(1);

  assert.deepEqual(res, { ok: true, error: "" });
  assert.equal(calls.length, 2);
  assert.deepEqual(saved, [{ discount: "20.00", serviceCharge: "0.00" }]);
  assert.deepEqual(errors, []);
  assert.equal(controller.hasPendingOrInFlight(), false);
  assert.equal(controller.getStatus().isPending, false);

  await new Promise((r) => setTimeout(r, 40));
  assert.equal(calls.length, 2);
  controller.dispose();
});

test("createChargeSaveController marks earlier PATCH as superseded when invalidated mid-flight (M4)", async () => {
  const deferredA = createDeferred<ChargeSnapshot>();
  const savedEvents: { snapshot: ChargeSnapshot; superseded: boolean }[] = [];

  const controller = createChargeSaveController<ChargeSnapshot>({
    debounceMs: 10,
    saveFn: () => deferredA.promise,
    onSaved: (_orderId, updated, _snapshot, meta) => {
      savedEvents.push({ snapshot: updated, superseded: meta.supersededByNewerEdit });
    },
  });

  controller.setActiveOrder(1);
  // Valid discount A sent
  controller.schedule(1, { discount: "50.00", serviceCharge: "10.00" });
  const flushA = controller.flush(1);

  // User types invalid value for discount (or service charge) while A is in flight
  controller.cancelPending();

  // PATCH A resolves on server
  deferredA.resolve({ discount: "50.00", serviceCharge: "10.00" });
  await flushA;

  assert.equal(savedEvents.length, 1);
  assert.equal(savedEvents[0].superseded, true);
  assert.deepEqual(savedEvents[0].snapshot, { discount: "50.00", serviceCharge: "10.00" });
  controller.dispose();
});

test("createChargeSaveController suppresses stale failure after input was invalidated mid-flight (M4)", async () => {
  const deferredA = createDeferred<ChargeSnapshot>();
  const errors: string[] = [];

  const controller = createChargeSaveController<ChargeSnapshot>({
    debounceMs: 10,
    saveFn: () => deferredA.promise,
    onError: (_orderId, msg) => errors.push(msg),
  });

  controller.setActiveOrder(1);
  controller.schedule(1, { discount: "50.00", serviceCharge: "0.00" });
  const flushA = controller.flush(1);

  controller.cancelPending();
  deferredA.reject({ response: { data: { error: "Server 500" } } });
  await flushA;

  assert.deepEqual(errors, []);
  controller.dispose();
});

test("extractApiError reads backend errors array, error string, and message cleanly", () => {
  assert.equal(
    extractApiError({ response: { data: { error: "Discount cannot exceed the eligible subtotal" } } }, "Fallback"),
    "Discount cannot exceed the eligible subtotal"
  );
  assert.equal(
    extractApiError({ response: { data: { errors: ["Unit can't be blank", "Price invalid"] } } }, "Fallback"),
    "Unit can't be blank, Price invalid"
  );
  assert.equal(
    extractApiError({ response: { data: { message: "Forbidden" } } }, "Fallback"),
    "Forbidden"
  );
  assert.equal(extractApiError({}, "Fallback"), "Fallback");
});
