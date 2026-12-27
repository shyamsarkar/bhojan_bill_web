export const MAX_MONETARY_AMOUNT = 99999999.99;
export const MAX_MONETARY_CENTS = 9999999999n;
export const MISSING_VALUE_DISPLAY = "—";

export type MoneyLike = string | number | null | undefined;

export interface ChargeValidationResult {
  normalizedValue: string | null;
  error: string;
}

export interface ChargeSnapshot {
  discount: string;
  serviceCharge: string;
}

export interface ChargeSaveStatus {
  isPending: boolean;
  isSaving: boolean;
  error: string;
  pendingSnapshot: ChargeSnapshot | null;
}

export interface FlushResult {
  ok: boolean;
  error: string;
}

const STRICT_NUMBER_PATTERN = /^-?\d+(?:\.\d+)?$/;
const DECIMAL_PARTS_PATTERN = /^(-?)(\d+)(?:\.(\d+))?$/;

interface ParsedDecimalParts {
  negative: boolean;
  intPart: string;
  fracPart: string;
}

function expandNumberToDecimalString(num: number): string | null {
  if (!Number.isFinite(num)) return null;
  if (num === 0) return "0";
  const raw = String(num);
  if (STRICT_NUMBER_PATTERN.test(raw)) return raw;
  const match = /^(-?)(\d+)(?:\.(\d+))?[eE]([+-]?\d+)$/.exec(raw);
  if (!match) return null;
  const sign = match[1];
  const intPart = match[2];
  const fracPart = match[3] ?? "";
  const exp = Number(match[4]);
  const digits = intPart + fracPart;
  const decimalPos = intPart.length + exp;
  if (decimalPos <= 0) {
    return `${sign}0.${"0".repeat(-decimalPos)}${digits}`;
  }
  if (decimalPos >= digits.length) {
    return `${sign}${digits}${"0".repeat(decimalPos - digits.length)}`;
  }
  return `${sign}${digits.slice(0, decimalPos)}.${digits.slice(decimalPos)}`;
}

function toStrictDecimalString(value: MoneyLike): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value === "number") {
    return expandNumberToDecimalString(value);
  }
  const trimmed = value.trim();
  if (!trimmed || !STRICT_NUMBER_PATTERN.test(trimmed)) return null;
  return trimmed;
}

function parseDecimalParts(value: MoneyLike): ParsedDecimalParts | null {
  const raw = toStrictDecimalString(value);
  if (raw === null) return null;
  const match = DECIMAL_PARTS_PATTERN.exec(raw);
  if (!match) return null;
  const negative = match[1] === "-";
  const intPart = match[2].replace(/^0+(?=\d)/, "");
  const fracPart = match[3] ?? "";
  return { negative, intPart, fracPart };
}

function compareNonNegativeParts(a: ParsedDecimalParts, b: ParsedDecimalParts): number {
  const maxFrac = Math.max(a.fracPart.length, b.fracPart.length);
  const aScaled = BigInt(a.intPart + a.fracPart.padEnd(maxFrac, "0"));
  const bScaled = BigInt(b.intPart + b.fracPart.padEnd(maxFrac, "0"));
  if (aScaled < bScaled) return -1;
  if (aScaled > bScaled) return 1;
  return 0;
}

function isZeroParts(parts: ParsedDecimalParts): boolean {
  return BigInt(parts.intPart + (parts.fracPart || "0")) === 0n;
}

/**
 * Round a valid decimal string/number to 2 decimal places using half-up
 * rounding (away from zero on exact .xx5 ties), matching Rails BigDecimal.
 */
export function roundToCentsHalfUp(value: MoneyLike): { negative: boolean; cents: bigint } | null {
  const parts = parseDecimalParts(value);
  if (!parts) return null;

  const firstTwo = parts.fracPart.slice(0, 2).padEnd(2, "0");
  let cents = BigInt(parts.intPart + firstTwo);
  if (parts.fracPart.length > 2 && parts.fracPart.charCodeAt(2) >= 53 /* '5' */) {
    cents += 1n;
  }
  const negative = parts.negative && cents > 0n;
  return { negative, cents };
}

export function formatCentsPlain(cents: bigint, negative = false): string {
  const intPart = (cents / 100n).toString();
  const fracPart = (cents % 100n).toString().padStart(2, "0");
  return `${negative && cents > 0n ? "-" : ""}${intPart}.${fracPart}`;
}

function groupIndianDigits(digits: string): string {
  if (digits.length <= 3) return digits;
  const lastThree = digits.slice(-3);
  const rest = digits.slice(0, -3);
  const groupedRest = rest.replace(/\B(?=(\d{2})+(?!\d))/g, ",");
  return `${groupedRest},${lastThree}`;
}

/**
 * Strictly parse a backend decimal string or number into a finite JS number.
 * Returns null for blank, malformed, non-finite, or unsupported values instead
 * of silently coercing them to 0.
 */
export function parseDecimal(value: MoneyLike): number | null {
  const raw = toStrictDecimalString(value);
  if (raw === null) return null;
  const parsed = Number(raw);
  return Number.isFinite(parsed) ? parsed : null;
}

/**
 * Format a backend decimal string or number as INR currency (e.g., ₹1,234.50, -₹0.50)
 * using exact half-up decimal rounding. Returns "—" for null, undefined, blank,
 * or malformed values so missing data is never disguised as ₹0.00.
 */
export function formatINR(value: MoneyLike): string {
  const rounded = roundToCentsHalfUp(value);
  if (!rounded) return MISSING_VALUE_DISPLAY;

  const intPart = groupIndianDigits((rounded.cents / 100n).toString());
  const fracPart = (rounded.cents % 100n).toString().padStart(2, "0");
  return `${rounded.negative ? "-" : ""}₹${intPart}.${fracPart}`;
}

/**
 * Derive percentage-of-subtotal helper text from fixed monetary amounts.
 * Returns "—" when subtotal is zero/invalid or amount is invalid/negative.
 */
export function formatPercentOfSubtotal(amount: MoneyLike, subtotal: MoneyLike): string {
  const sub = parseDecimal(subtotal);
  const amt = parseDecimal(amount);
  if (sub === null || sub <= 0) return MISSING_VALUE_DISPLAY;
  if (amt === null || amt < 0) return MISSING_VALUE_DISPLAY;

  const pct = Number(((amt / sub) * 100).toFixed(2));
  return `${pct}% of ${formatINR(subtotal)} subtotal`;
}

/**
 * Validate a fixed monetary discount or service charge input string using exact
 * decimal comparison and half-up rounding to 2 decimal places.
 *
 * Empty/whitespace is explicitly rejected (never silently coerced to "0.00").
 * Negative, malformed, scientific notation, over-limit, or (for discount)
 * over-subtotal values return a clear validation error.
 */
export function validateFixedChargeInput(
  rawInput: string,
  subtotalValue: MoneyLike,
  kind: "discount" | "service_charge"
): ChargeValidationResult {
  const label = kind === "discount" ? "Discount" : "Service charge";
  const trimmed = rawInput.trim();
  if (trimmed === "") {
    return { normalizedValue: null, error: `${label} is required (enter 0 for none).` };
  }

  const parts = parseDecimalParts(trimmed);
  if (!parts) {
    return { normalizedValue: null, error: `${label} must be a valid monetary amount.` };
  }
  if (parts.negative && !isZeroParts(parts)) {
    return { normalizedValue: null, error: `${label} cannot be negative.` };
  }

  const maxParts = parseDecimalParts("99999999.99")!;
  if (compareNonNegativeParts(parts, maxParts) > 0) {
    return {
      normalizedValue: null,
      error: `${label} cannot exceed ${formatINR(MAX_MONETARY_AMOUNT)}.`,
    };
  }

  const rounded = roundToCentsHalfUp(trimmed);
  if (!rounded || rounded.cents > MAX_MONETARY_CENTS) {
    return {
      normalizedValue: null,
      error: `${label} cannot exceed ${formatINR(MAX_MONETARY_AMOUNT)}.`,
    };
  }

  if (kind === "discount") {
    const subParts = parseDecimalParts(subtotalValue);
    if (!subParts || subParts.negative) {
      return {
        normalizedValue: null,
        error: "Eligible subtotal is unavailable.",
      };
    }
    const normalizedParts = parseDecimalParts(formatCentsPlain(rounded.cents, false))!;
    if (
      compareNonNegativeParts(parts, subParts) > 0 ||
      compareNonNegativeParts(normalizedParts, subParts) > 0
    ) {
      return {
        normalizedValue: null,
        error: `Discount cannot exceed subtotal (${formatINR(subtotalValue)}).`,
      };
    }
  }

  return { normalizedValue: formatCentsPlain(rounded.cents, false), error: "" };
}

/**
 * Resolve an order's item count safely for order list cards.
 * Uses backend-supplied item_count when available; falls back to summing
 * order_items only if present. Returns null when neither is available.
 */
export function resolveOrderItemCount(order: {
  item_count?: number | null;
  order_items?: { quantity: number }[] | null;
}): number | null {
  if (typeof order.item_count === "number" && Number.isFinite(order.item_count) && order.item_count >= 0) {
    return Math.trunc(order.item_count);
  }
  if (Array.isArray(order.order_items)) {
    return order.order_items.reduce((sum, item) => sum + (Number.isFinite(item.quantity) ? item.quantity : 0), 0);
  }
  return null;
}

export function formatOrderItemCount(order: {
  item_count?: number | null;
  order_items?: { quantity: number }[] | null;
}): string {
  const count = resolveOrderItemCount(order);
  return count === null ? MISSING_VALUE_DISPLAY : String(count);
}

/**
 * Monotonic sequence guard preventing stale/out-of-order async responses
 * from overwriting newer user input or a different order.
 */
export interface LatestRequestGuard {
  next: (orderId: number | string) => number;
  isLatest: (orderId: number | string, seq: number) => boolean;
  invalidate: () => void;
}

export function createLatestRequestGuard(): LatestRequestGuard {
  let currentSeq = 0;
  let activeOrderId: string | null = null;

  return {
    next(orderId) {
      currentSeq += 1;
      activeOrderId = String(orderId);
      return currentSeq;
    },
    isLatest(orderId, seq) {
      return seq === currentSeq && activeOrderId === String(orderId);
    },
    invalidate() {
      currentSeq += 1;
      activeOrderId = null;
    },
  };
}

export interface ChargeSaveMeta {
  /** True when a newer edit or invalidation happened after this PATCH was issued. */
  supersededByNewerEdit: boolean;
}

export interface ChargeSaveControllerOptions<TOrder> {
  saveFn: (orderId: number, snapshot: ChargeSnapshot) => Promise<TOrder>;
  debounceMs?: number;
  onSaved?: (
    orderId: number,
    updated: TOrder,
    snapshot: ChargeSnapshot,
    meta: ChargeSaveMeta
  ) => void;
  onError?: (orderId: number, message: string, snapshot: ChargeSnapshot) => void;
  onStateChange?: (status: ChargeSaveStatus) => void;
  extractError?: (error: unknown) => string;
}

export interface ChargeSaveController {
  setActiveOrder: (orderId: number | null) => void;
  schedule: (orderId: number, snapshot: ChargeSnapshot) => void;
  cancelPending: () => void;
  flush: (orderId?: number) => Promise<FlushResult>;
  waitForInFlight: () => Promise<void>;
  revalidateAgainstSubtotal: (subtotal: MoneyLike) => { valid: boolean; error: string };
  hasPendingOrInFlight: () => boolean;
  getStatus: () => ChargeSaveStatus;
  dispose: () => void;
}

/**
 * Serialized debounced charge-save controller.
 *
 * Guarantees at most ONE discount/service-charge PATCH is in flight at any time.
 * If newer valid values arrive while a request is in flight, they are retained in
 * `desired` and sent only after the previous request settles. Flush awaits both
 * the in-flight request and any subsequent desired snapshot before returning ok.
 */
export function createChargeSaveController<TOrder>(
  options: ChargeSaveControllerOptions<TOrder>
): ChargeSaveController {
  const debounceMs = options.debounceMs ?? 350;
  const extractErr =
    options.extractError ?? ((error: unknown) => extractApiError(error, "Failed to update charges."));

  let activeOrderId: number | null = null;
  let generation = 0;
  let editVersion = 0;
  let desiredVersion = 0;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let desired: ChargeSnapshot | null = null;
  let inFlightPromise: Promise<FlushResult> | null = null;
  let inFlightOrderId: number | null = null;
  let lastError = "";

  const clearTimer = () => {
    if (timer !== null) {
      clearTimeout(timer);
      timer = null;
    }
  };

  const getStatus = (): ChargeSaveStatus => ({
    isPending: desired !== null || timer !== null,
    isSaving: inFlightPromise !== null || desired !== null || timer !== null,
    error: lastError,
    pendingSnapshot: desired ? { ...desired } : null,
  });

  const emit = () => {
    options.onStateChange?.(getStatus());
  };

  const runDrain = (orderId: number): Promise<FlushResult> => {
    if (inFlightPromise && inFlightOrderId === orderId) {
      return inFlightPromise;
    }

    const startGen = generation;
    inFlightOrderId = orderId;
    let currentPromise: Promise<FlushResult> | null = null;

    const promise = (async (): Promise<FlushResult> => {
      try {
        while (generation === startGen && activeOrderId === orderId && desired !== null) {
          const snapshot = desired;
          const snapshotVersion = desiredVersion;
          desired = null;
          clearTimer();
          emit();

          try {
            const updated = await options.saveFn(orderId, snapshot);
            if (generation !== startGen || activeOrderId !== orderId) {
              return { ok: true, error: "" };
            }
            const supersededByNewerEdit =
              editVersion !== snapshotVersion || desired !== null;
            if (desired === null) {
              if (!supersededByNewerEdit) {
                lastError = "";
              }
              options.onSaved?.(orderId, updated, snapshot, { supersededByNewerEdit });
            }
          } catch (error) {
            if (generation !== startGen || activeOrderId !== orderId) {
              return { ok: false, error: "" };
            }
            // If user entered a newer valid snapshot while the older request failed,
            // continue draining so the latest valid input is still attempted.
            if (desired !== null) {
              continue;
            }
            // If the user invalidated the input while this older request failed,
            // do not overwrite their validation error state with the stale failure.
            if (editVersion !== snapshotVersion) {
              return { ok: false, error: "" };
            }
            const msg = extractErr(error);
            lastError = msg;
            options.onError?.(orderId, msg, snapshot);
            return { ok: false, error: msg };
          }
        }
        return { ok: true, error: "" };
      } finally {
        if (inFlightPromise === currentPromise) {
          inFlightPromise = null;
          inFlightOrderId = null;
        }
        emit();
      }
    })();

    currentPromise = promise;
    inFlightPromise = promise;
    emit();
    return promise;
  };

  const setActiveOrder = (orderId: number | null) => {
    clearTimer();
    generation += 1;
    editVersion += 1;
    desiredVersion = editVersion;
    activeOrderId = orderId;
    desired = null;
    lastError = "";
    emit();
  };

  const schedule = (orderId: number, snapshot: ChargeSnapshot) => {
    if (activeOrderId !== orderId) {
      activeOrderId = orderId;
      generation += 1;
    }
    editVersion += 1;
    desiredVersion = editVersion;
    desired = { ...snapshot };
    lastError = "";
    clearTimer();
    emit();

    timer = setTimeout(() => {
      timer = null;
      if (activeOrderId === orderId && desired !== null) {
        void runDrain(orderId);
      } else {
        emit();
      }
    }, debounceMs);
  };

  const cancelPending = () => {
    clearTimer();
    editVersion += 1;
    desired = null;
    lastError = "";
    emit();
  };

  const flush = async (orderId?: number): Promise<FlushResult> => {
    const targetOrderId = orderId ?? activeOrderId;
    clearTimer();

    if (inFlightPromise && inFlightOrderId !== null) {
      const currentInFlightOrderId = inFlightOrderId;
      const priorResult = await inFlightPromise;
      if (targetOrderId === null || currentInFlightOrderId === targetOrderId) {
        if (desired === null) {
          if (!priorResult.ok) return priorResult;
          if (lastError) return { ok: false, error: lastError };
          return { ok: true, error: "" };
        }
      }
    }

    if (targetOrderId === null) {
      return lastError ? { ok: false, error: lastError } : { ok: true, error: "" };
    }

    if (desired !== null) {
      return runDrain(targetOrderId);
    }

    if (lastError) {
      return { ok: false, error: lastError };
    }

    emit();
    return { ok: true, error: "" };
  };

  const waitForInFlight = async (): Promise<void> => {
    if (inFlightPromise) {
      await inFlightPromise;
    }
  };

  const revalidateAgainstSubtotal = (subtotal: MoneyLike): { valid: boolean; error: string } => {
    if (!desired) return { valid: true, error: "" };
    const check = validateFixedChargeInput(desired.discount, subtotal, "discount");
    if (check.error) {
      clearTimer();
      desired = null;
      lastError = check.error;
      emit();
      return { valid: false, error: check.error };
    }
    return { valid: true, error: "" };
  };

  const hasPendingOrInFlight = () => desired !== null || timer !== null || inFlightPromise !== null;

  const dispose = () => {
    clearTimer();
    generation += 1;
    desired = null;
    activeOrderId = null;
  };

  return {
    setActiveOrder,
    schedule,
    cancelPending,
    flush,
    waitForInFlight,
    revalidateAgainstSubtotal,
    hasPendingOrInFlight,
    getStatus,
    dispose,
  };
}

export function extractApiError(error: unknown, fallback: string): string {
  const err = error as {
    response?: { data?: { error?: string; errors?: unknown; message?: string } };
    message?: string;
  };
  const errors = err?.response?.data?.errors;
  if (Array.isArray(errors) && errors.length > 0) {
    return errors.map(String).join(", ");
  }
  const errorMsg = err?.response?.data?.error;
  if (typeof errorMsg === "string" && errorMsg.trim()) {
    return errorMsg;
  }
  const message = err?.response?.data?.message;
  if (typeof message === "string" && message.trim()) {
    return message;
  }
  return fallback;
}
