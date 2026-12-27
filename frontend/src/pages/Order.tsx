import { useEffect, useRef, useState } from "react";
import {
  Box,
  Button,
  Card,
  CardContent,
  TextField,
  Divider,
  Typography,
  Grid,
  IconButton,
  Paper,
  Chip,
  Dialog,
  DialogTitle,
  DialogContent,
  DialogActions,
  MenuItem,
  InputAdornment,
  Alert,
} from "@mui/material";
import {
  Add,
  Delete,
  Search,
  ShoppingCart,
  Fastfood,
  Cancel,
  PointOfSale,
  Close,
  PersonAdd,
} from "@mui/icons-material";
import {
  getDiningTables,
  getProducts,
  getCategories,
  getOrder,
  addOrderItem,
  deleteOrderItem,
  updateOrderItem,
  cancelOrderItem,
  createOrder,
  updateOrder,
  getOrders,
  sendKot,
  payOrder,
  cancelOrder,
  searchCustomerByPhone,
  createCustomer,
  DiningTable,
  Product,
  Category,
  OrderItem,
  Order,
  Customer,
  PayOrderPayload,
} from "@/services/api.service";
import { useToast } from "@/contexts/ToastContext";
import {
  areChargeInputsDisabled,
  canFinalizeCheckout,
  createSequenceGuard,
  executeCustomerLink,
  prepareItemCancellation,
  runItemMutationWithFlush,
  shouldApplySelectionResponse,
} from "@/lib/orderActions";
import {
  ChargeSaveController,
  createChargeSaveController,
  extractApiError,
  formatINR,
  formatOrderItemCount,
  formatPercentOfSubtotal,
  parseDecimal,
  validateFixedChargeInput,
} from "@/lib/billing";

type PaymentMode = PayOrderPayload["payment_mode"];

const CHARGE_SAVE_DEBOUNCE_MS = 350;

export const OrderPage = () => {
  const [tables, setTables] = useState<DiningTable[]>([]);
  const [products, setProducts] = useState<Product[]>([]);
  const [categories, setCategories] = useState<Category[]>([]);
  const [selectedTable, setSelectedTable] = useState<DiningTable | null>(null);
  const [currentOrder, setCurrentOrder] = useState<Order | null>(null);
  const [searchQuery, setSearchQuery] = useState("");
  const [selectedCategory, setSelectedCategory] = useState<number | null>(null);
  const [loading, setLoading] = useState(false);

  // Takeaway states
  const [orderType, setOrderType] = useState<"dine_in" | "parcel">("dine_in");
  const [activeParcelOrders, setActiveParcelOrders] = useState<Order[]>([]);

  // Customer Management
  const [customerPhone, setCustomerPhone] = useState("");
  const [selectedCustomer, setSelectedCustomer] = useState<Customer | null>(null);
  const [openCustDialog, setOpenCustDialog] = useState(false);
  const [newCustName, setNewCustName] = useState("");
  const [newCustEmail, setNewCustEmail] = useState("");

  // Item Cancellation
  const [openCancelItemDialog, setOpenCancelItemDialog] = useState(false);
  const [cancelItemTarget, setCancelItemTarget] = useState<OrderItem | null>(null);
  const [cancelQty, setCancelQty] = useState(1);
  const [cancelReason, setCancelReason] = useState("");

  // Order Cancellation
  const [openCancelOrderDialog, setOpenCancelOrderDialog] = useState(false);
  const [orderCancelReason, setOrderCancelReason] = useState("");

  // Fixed Monetary Charges (strings preserve user editing cleanly)
  const [discountInput, setDiscountInput] = useState("0.00");
  const [serviceChargeInput, setServiceChargeInput] = useState("0.00");
  const [discountError, setDiscountError] = useState("");
  const [serviceChargeError, setServiceChargeError] = useState("");
  const [isSavingCharges, setIsSavingCharges] = useState(false);
  const [hasPendingCharges, setHasPendingCharges] = useState(false);
  const [chargesSaveError, setChargesSaveError] = useState("");

  // Mutation / Checkout guards
  const [isMutating, setIsMutating] = useState(false);
  const isMutatingRef = useRef(false);
  const [openCheckoutDialog, setOpenCheckoutDialog] = useState(false);
  const [paymentMode, setPaymentMode] = useState<PaymentMode>("cash");
  const [cashReceivedInput, setCashReceivedInput] = useState("0.00");
  const [paymentNotes, setPaymentNotes] = useState("");

  const orderSelectionSeqRef = useRef(0);
  const parcelListGuardRef = useRef(createSequenceGuard());
  const activeOrderIdRef = useRef<number | null>(null);
  const chargeControllerRef = useRef<ChargeSaveController | null>(null);

  const { showToast } = useToast();
  const showToastRef = useRef(showToast);

  useEffect(() => {
    showToastRef.current = showToast;
  }, [showToast]);

  const isFinalized =
    currentOrder?.status === "completed" || currentOrder?.status === "cancelled";

  const beginMutation = (): boolean => {
    if (isMutatingRef.current) return false;
    isMutatingRef.current = true;
    setIsMutating(true);
    return true;
  };

  const endMutation = () => {
    isMutatingRef.current = false;
    setIsMutating(false);
  };

  const getChargeController = (): ChargeSaveController => {
    if (chargeControllerRef.current === null) {
      chargeControllerRef.current = createChargeSaveController<Order>({
        debounceMs: CHARGE_SAVE_DEBOUNCE_MS,
        saveFn: (orderId, snapshot) =>
          updateOrder(orderId, {
            discount: snapshot.discount,
            service_charge: snapshot.serviceCharge,
          }),
        onSaved: (orderId, updated, _snapshot, meta) => {
          if (activeOrderIdRef.current !== orderId) return;
          setCurrentOrder(updated);
          if (meta.supersededByNewerEdit) {
            return;
          }
          setDiscountInput(updated.discount ?? "0.00");
          setServiceChargeInput(updated.service_charge ?? "0.00");
          setDiscountError("");
          setServiceChargeError("");
          setChargesSaveError("");
        },
        onError: (orderId, msg) => {
          if (activeOrderIdRef.current !== orderId) return;
          setChargesSaveError(msg);
          showToastRef.current(msg, "error");
        },
        onStateChange: (status) => {
          setIsSavingCharges(status.isSaving);
          setHasPendingCharges(status.isPending);
          if (!status.error && !status.isPending && !status.isSaving) {
            setChargesSaveError("");
          }
        },
      });
    }
    return chargeControllerRef.current;
  };

  const hydrateOrderState = (orderData: Order) => {
    activeOrderIdRef.current = orderData.id;
    getChargeController().setActiveOrder(orderData.id);
    setCurrentOrder(orderData);
    setDiscountInput(orderData.discount ?? "0.00");
    setServiceChargeInput(orderData.service_charge ?? "0.00");
    setDiscountError("");
    setServiceChargeError("");
    setChargesSaveError("");
    if (orderData.customer) {
      setSelectedCustomer(orderData.customer);
      setCustomerPhone(orderData.customer.phone);
    } else {
      setSelectedCustomer(null);
      setCustomerPhone("");
    }
  };

  const applyServerOrderFinancials = (updated: Order) => {
    if (activeOrderIdRef.current !== updated.id) return;
    setCurrentOrder(updated);

    const controller = getChargeController();
    const status = controller.getStatus();

    if (status.isPending || status.isSaving) {
      const recheck = controller.revalidateAgainstSubtotal(updated.subtotal);
      if (!recheck.valid) {
        setDiscountError(recheck.error);
        setChargesSaveError(recheck.error);
        showToast(recheck.error, "error");
      }
      return;
    }

    if (discountError || serviceChargeError) {
      const dCheck = validateFixedChargeInput(discountInput, updated.subtotal, "discount");
      const sCheck = validateFixedChargeInput(serviceChargeInput, updated.subtotal, "service_charge");
      setDiscountError(dCheck.error);
      setServiceChargeError(sCheck.error);
      if (!dCheck.error && !sCheck.error && !isFinalized) {
        setChargesSaveError("");
        controller.schedule(updated.id, {
          discount: dCheck.normalizedValue!,
          serviceCharge: sCheck.normalizedValue!,
        });
      }
      return;
    }

    setDiscountInput(updated.discount ?? "0.00");
    setServiceChargeInput(updated.service_charge ?? "0.00");
    setDiscountError("");
    setServiceChargeError("");
    setChargesSaveError("");
  };

  const flushCurrentOrderChargesResult = async (): Promise<{ ok: boolean; error: string }> => {
    if (!currentOrder || isFinalized) return { ok: true, error: "" };
    if (discountError || serviceChargeError) {
      const msg = "Please resolve discount or service charge errors before continuing.";
      showToast(msg, "warning");
      return { ok: false, error: msg };
    }

    const result = await getChargeController().flush(currentOrder.id);
    if (!result.ok) {
      const msg = result.error || "Failed to save pending charges.";
      setChargesSaveError(msg);
      showToast(`Unable to save pending charges: ${msg}`, "error");
      return { ok: false, error: msg };
    }
    return { ok: true, error: "" };
  };

  const flushCurrentOrderCharges = async (): Promise<boolean> => {
    const result = await flushCurrentOrderChargesResult();
    return result.ok;
  };

  useEffect(() => {
    const controller = getChargeController();
    const handleBeforeUnload = (event: BeforeUnloadEvent) => {
      if (controller.hasPendingOrInFlight()) {
        event.preventDefault();
        event.returnValue = "";
      }
    };
    window.addEventListener("beforeunload", handleBeforeUnload);
    return () => {
      window.removeEventListener("beforeunload", handleBeforeUnload);
      controller.dispose();
    };
  }, []);

  const loadActiveParcelOrders = async () => {
    const reqSeq = parcelListGuardRef.current.next();
    try {
      const [activeOrders, draftOrders] = await Promise.all([
        getOrders({ status: "active", order_type: "parcel" }),
        getOrders({ status: "draft", order_type: "parcel" }),
      ]);
      if (!parcelListGuardRef.current.isLatest(reqSeq)) return;
      setActiveParcelOrders([...draftOrders, ...activeOrders]);
    } catch (error) {
      if (!parcelListGuardRef.current.isLatest(reqSeq)) return;
      console.error(error);
      showToast(extractApiError(error, "Failed to load active takeaway orders."), "error");
    }
  };

  const loadInitialData = async () => {
    setLoading(true);
    try {
      const [tbls, prods, cats] = await Promise.all([
        getDiningTables(),
        getProducts(),
        getCategories(),
      ]);
      setTables(tbls);
      setProducts(prods);
      setCategories(cats);
      await loadActiveParcelOrders();
    } catch (error) {
      console.error(error);
      showToast(extractApiError(error, "Error fetching POS startup data."), "error");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadInitialData();
  }, []);

  const handleCreateTakeawayOrder = async () => {
    if (!beginMutation()) return;
    const selectionSeq = ++orderSelectionSeqRef.current;
    try {
      if (!(await flushCurrentOrderCharges())) return;
      const newOrder = await createOrder({ order_type: "parcel", dining_table_id: null });
      if (selectionSeq !== orderSelectionSeqRef.current) return;
      setSelectedTable(null);
      hydrateOrderState(newOrder);
      showToast("Takeaway order created.", "success");
      void loadActiveParcelOrders();
    } catch (error) {
      console.error(error);
      showToast(extractApiError(error, "Failed to initialize takeaway order."), "error");
    } finally {
      endMutation();
    }
  };

  const handleSelectTable = async (table: DiningTable) => {
    if (!beginMutation()) return;
    const selectionSeq = ++orderSelectionSeqRef.current;
    try {
      if (!(await flushCurrentOrderCharges())) return;

      if (table.current_order_id) {
        const orderData = await getOrder(table.current_order_id);
        if (selectionSeq !== orderSelectionSeqRef.current) return;
        setSelectedTable(table);
        hydrateOrderState(orderData);
      } else {
        const draftOrder = await createOrder({ dining_table_id: table.id });
        if (selectionSeq !== orderSelectionSeqRef.current) return;
        setSelectedTable(table);
        hydrateOrderState(draftOrder);
        const tbls = await getDiningTables();
        if (selectionSeq === orderSelectionSeqRef.current) {
          setTables(tbls);
        }
      }
    } catch (error) {
      console.error(error);
      showToast(
        extractApiError(
          error,
          table.current_order_id
            ? "Failed to load active order for table."
            : "Failed to initialize draft order."
        ),
        "error"
      );
    } finally {
      endMutation();
    }
  };

  const handleSelectParcelOrder = async (ord: Order) => {
    if (!beginMutation()) return;
    const selectionSeq = ++orderSelectionSeqRef.current;
    try {
      if (!(await flushCurrentOrderCharges())) return;
      const freshOrder = await getOrder(ord.id);
      if (selectionSeq !== orderSelectionSeqRef.current) return;
      setSelectedTable(null);
      hydrateOrderState(freshOrder);
    } catch (error) {
      console.error(error);
      showToast(extractApiError(error, "Failed to load takeaway order."), "error");
    } finally {
      endMutation();
    }
  };

  const clearPosSelection = () => {
    orderSelectionSeqRef.current += 1;
    activeOrderIdRef.current = null;
    getChargeController().setActiveOrder(null);
    setSelectedTable(null);
    setCurrentOrder(null);
    setSelectedCustomer(null);
    setCustomerPhone("");
    setDiscountInput("0.00");
    setServiceChargeInput("0.00");
    setDiscountError("");
    setServiceChargeError("");
    setChargesSaveError("");
    void loadInitialData();
  };

  const handleExitPOS = async () => {
    if (!beginMutation()) return;
    try {
      if (!(await flushCurrentOrderCharges())) return;
      clearPosSelection();
    } finally {
      endMutation();
    }
  };

  const handleChargeChange = (kind: "discount" | "service_charge", rawValue: string) => {
    if (!currentOrder || isFinalized) return;

    const nextDiscountRaw = kind === "discount" ? rawValue : discountInput;
    const nextServiceRaw = kind === "service_charge" ? rawValue : serviceChargeInput;

    if (kind === "discount") {
      setDiscountInput(rawValue);
    } else {
      setServiceChargeInput(rawValue);
    }

    const discountCheck = validateFixedChargeInput(
      nextDiscountRaw,
      currentOrder.subtotal,
      "discount"
    );
    const serviceCheck = validateFixedChargeInput(
      nextServiceRaw,
      currentOrder.subtotal,
      "service_charge"
    );

    setDiscountError(discountCheck.error);
    setServiceChargeError(serviceCheck.error);

    if (discountCheck.error || serviceCheck.error) {
      getChargeController().cancelPending();
      setChargesSaveError("");
      return;
    }

    setChargesSaveError("");
    getChargeController().schedule(currentOrder.id, {
      discount: discountCheck.normalizedValue!,
      serviceCharge: serviceCheck.normalizedValue!,
    });
  };

  const handleReloadOrderFromServer = async () => {
    if (!currentOrder || !beginMutation()) return;
    const targetOrderId = currentOrder.id;
    const selectionSeq = ++orderSelectionSeqRef.current;
    try {
      getChargeController().cancelPending();
      await getChargeController().waitForInFlight();
      const fresh = await getOrder(targetOrderId);
      if (selectionSeq !== orderSelectionSeqRef.current) return;
      hydrateOrderState(fresh);
      showToast("Order reloaded from server.", "info");
    } catch (error) {
      console.error(error);
      showToast(extractApiError(error, "Failed to reload order."), "error");
    } finally {
      endMutation();
    }
  };

  const handleAddProduct = async (product: Product) => {
    if (!currentOrder) {
      showToast("Please select or create an order first.", "warning");
      return;
    }
    if (isFinalized) {
      showToast("Finalized orders cannot be modified.", "warning");
      return;
    }
    if (!product.is_available) {
      showToast(`${product.name} is currently unavailable.`, "warning");
      return;
    }
    if (!beginMutation()) return;

    const orderId = currentOrder.id;
    try {
      const outcome = await runItemMutationWithFlush<Order>({
        flushCharges: flushCurrentOrderChargesResult,
        mutateItem: async () => {
          await addOrderItem(null, product.id, 1, "", orderId);
        },
        reloadOrder: () => getOrder(orderId),
      });
      if (!outcome.ok) {
        if (outcome.stage === "charges") return;
        console.error(outcome.rawError);
        showToast(extractApiError(outcome.rawError, "Failed to add product."), "error");
        return;
      }
      applyServerOrderFinancials(outcome.updatedOrder);
      showToast(`${product.name} added to cart.`, "success");
    } finally {
      endMutation();
    }
  };

  const handleUpdateQty = async (item: OrderItem, targetQty: number) => {
    if (!currentOrder || isFinalized) return;

    if (item.kot_id) {
      setCancelItemTarget(item);
      setCancelQty(1);
      setCancelReason("");
      setOpenCancelItemDialog(true);
      return;
    }
    if (!beginMutation()) return;

    const orderId = currentOrder.id;
    try {
      const outcome = await runItemMutationWithFlush<Order>({
        flushCharges: flushCurrentOrderChargesResult,
        mutateItem: async () => {
          if (targetQty <= 0) {
            await deleteOrderItem(item.id);
          } else {
            await updateOrderItem(item.id, { quantity: targetQty });
          }
        },
        reloadOrder: () => getOrder(orderId),
      });
      if (!outcome.ok) {
        if (outcome.stage === "charges") return;
        console.error(outcome.rawError);
        showToast(extractApiError(outcome.rawError, "Failed to update item quantity."), "error");
        return;
      }
      if (targetQty <= 0) {
        showToast("Item removed from cart.", "success");
      }
      applyServerOrderFinancials(outcome.updatedOrder);
    } finally {
      endMutation();
    }
  };

  const handleConfirmCancelItem = async (discardInvalidConfirmed = false) => {
    if (!cancelItemTarget || !currentOrder || isFinalized || !beginMutation()) return;
    const orderId = currentOrder.id;
    const selectionSeq = orderSelectionSeqRef.current;
    try {
      const prep = await prepareItemCancellation({
        hasValidationError: Boolean(discountError || serviceChargeError),
        discardInvalidConfirmed,
        flushCharges: async () => {
          const result = await getChargeController().flush(orderId);
          if (!result.ok) {
            setChargesSaveError(result.error || "Failed to save pending charges.");
          }
          return result;
        },
        cancelPending: () => getChargeController().cancelPending(),
        waitForInFlight: () => getChargeController().waitForInFlight(),
      });
      if (!prep.ok) {
        showToast(prep.error, prep.reason === "flush_failed" ? "error" : "warning");
        return;
      }
      await cancelOrderItem(cancelItemTarget.id, cancelQty, cancelReason);
      showToast(
        prep.discardedInvalidEdits
          ? "Kitchen item cancelled; invalid unsaved charge edits were discarded."
          : "Kitchen item cancellation processed.",
        "success"
      );
      setOpenCancelItemDialog(false);
      const updatedOrder = await getOrder(orderId);
      if (
        shouldApplySelectionResponse({
          capturedSeq: selectionSeq,
          currentSeq: orderSelectionSeqRef.current,
          capturedOrderId: updatedOrder.id,
          activeOrderId: activeOrderIdRef.current,
        })
      ) {
        hydrateOrderState(updatedOrder);
      }
    } catch (error) {
      console.error(error);
      showToast(extractApiError(error, "Failed to cancel kitchen item."), "error");
    } finally {
      endMutation();
    }
  };

  const handleSendKOT = async () => {
    if (!currentOrder || isFinalized || !beginMutation()) return;
    const orderId = currentOrder.id;
    const selectionSeq = orderSelectionSeqRef.current;
    try {
      if (!(await flushCurrentOrderCharges())) return;
      const activeOrder = await sendKot(orderId);
      if (
        !shouldApplySelectionResponse({
          capturedSeq: selectionSeq,
          currentSeq: orderSelectionSeqRef.current,
          capturedOrderId: orderId,
          activeOrderId: activeOrderIdRef.current,
        })
      ) {
        return;
      }
      applyServerOrderFinancials(activeOrder);
      const tbls = await getDiningTables();
      if (
        !shouldApplySelectionResponse({
          capturedSeq: selectionSeq,
          currentSeq: orderSelectionSeqRef.current,
          capturedOrderId: orderId,
          activeOrderId: activeOrderIdRef.current,
        })
      ) {
        return;
      }
      setTables(tbls);
      showToast("KOT sent to kitchen successfully.", "success");
    } catch (error) {
      console.error(error);
      showToast(extractApiError(error, "Failed to send KOT."), "error");
    } finally {
      endMutation();
    }
  };

  const handleCancelEntireOrder = async () => {
    if (!currentOrder || isFinalized || !beginMutation()) return;
    const orderId = currentOrder.id;
    const hadUnsavedEdits =
      hasPendingCharges ||
      isSavingCharges ||
      Boolean(chargesSaveError) ||
      Boolean(discountError) ||
      Boolean(serviceChargeError);
    try {
      // Stop queued charge saves and wait for any in-flight PATCH to finish so
      // it cannot race with order cancellation on the server.
      getChargeController().cancelPending();
      await getChargeController().waitForInFlight();
      await cancelOrder(orderId, orderCancelReason);
      showToast(
        hadUnsavedEdits
          ? "Order cancelled; unsaved charge edits were discarded."
          : "Order cancelled and table freed.",
        "success"
      );
      setOpenCancelOrderDialog(false);
      setOrderCancelReason("");
      clearPosSelection();
    } catch (error) {
      console.error(error);
      showToast(extractApiError(error, "Failed to cancel order."), "error");
    } finally {
      endMutation();
    }
  };

  const handleCheckout = async () => {
    if (!currentOrder || (currentOrder.order_items ?? []).length === 0) {
      showToast("Cart is empty.", "warning");
      return;
    }
    if (isFinalized) {
      showToast("This order is already finalized.", "warning");
      return;
    }
    if (!beginMutation()) return;
    try {
      if (!(await flushCurrentOrderCharges())) return;
      if (activeOrderIdRef.current !== currentOrder.id) return;
      setCashReceivedInput(currentOrder.total ?? "0.00");
      setOpenCheckoutDialog(true);
    } finally {
      endMutation();
    }
  };

  const handleCompleteCheckout = async () => {
    if (!currentOrder || isFinalized || !beginMutation()) return;
    const orderId = currentOrder.id;
    try {
      if (!(await flushCurrentOrderCharges())) return;
      if (!canFinalizeCheckout({ capturedOrderId: orderId, activeOrderId: activeOrderIdRef.current })) {
        showToast("Active order changed. Checkout aborted.", "error");
        return;
      }
      // Omit discount/service_charge so the backend preserves persisted saved values.
      await payOrder(orderId, {
        payment_mode: paymentMode,
        notes: paymentNotes,
      });
      showToast("Payment recorded. Receipt finalized.", "success");
      setOpenCheckoutDialog(false);
      setPaymentNotes("");
      clearPosSelection();
    } catch (error) {
      console.error(error);
      showToast(extractApiError(error, "Checkout failed. Please try again."), "error");
    } finally {
      endMutation();
    }
  };

  const handleLookupCustomer = async () => {
    if (!customerPhone || isFinalized || !beginMutation()) return;
    const orderId = currentOrder?.id ?? null;
    try {
      const outcome = await executeCustomerLink<Customer, Order>({
        hasActiveOrder: orderId !== null,
        flushCharges: flushCurrentOrderChargesResult,
        fetchOrCreateCustomer: () => searchCustomerByPhone(customerPhone),
        linkCustomerToOrder: (cust) => updateOrder(orderId!, { customer_id: cust.id }),
        customerErrorMessage: () => "Customer not found. Create a new loyalty card.",
        orderUpdateErrorMessage: (err) => extractApiError(err, "Failed to link customer to order."),
      });
      if (!outcome.ok) {
        if (outcome.stage === "charges") return;
        showToast(outcome.error, outcome.stage === "customer" ? "warning" : "error");
        return;
      }
      setSelectedCustomer(outcome.customer);
      if (outcome.updatedOrder) {
        applyServerOrderFinancials(outcome.updatedOrder);
      }
      showToast(`Linked Customer: ${outcome.customer.name}`, "success");
    } finally {
      endMutation();
    }
  };

  const handleCreateCustomer = async () => {
    if (!newCustName || !customerPhone) {
      showToast("Name and Phone are required.", "warning");
      return;
    }
    if (!beginMutation()) return;
    const orderId = currentOrder && !isFinalized ? currentOrder.id : null;
    try {
      const outcome = await executeCustomerLink<Customer, Order>({
        hasActiveOrder: orderId !== null,
        flushCharges: flushCurrentOrderChargesResult,
        fetchOrCreateCustomer: () =>
          createCustomer({
            name: newCustName,
            phone: customerPhone,
            email: newCustEmail,
          }),
        linkCustomerToOrder: (cust) => updateOrder(orderId!, { customer_id: cust.id }),
        customerErrorMessage: (err) => extractApiError(err, "Failed to register customer."),
        orderUpdateErrorMessage: (err) =>
          extractApiError(err, "Customer registered, but failed to link to order."),
      });
      if (!outcome.ok) {
        if (outcome.stage === "charges") return;
        if (outcome.stage === "order_update") {
          setOpenCustDialog(false);
          setNewCustName("");
          setNewCustEmail("");
        }
        showToast(outcome.error, "error");
        return;
      }
      setSelectedCustomer(outcome.customer);
      if (outcome.updatedOrder) {
        applyServerOrderFinancials(outcome.updatedOrder);
      }
      setOpenCustDialog(false);
      setNewCustName("");
      setNewCustEmail("");
      showToast("Customer registered & linked!", "success");
    } finally {
      endMutation();
    }
  };

  const filteredProducts = products.filter((p) => {
    const matchesSearch = p.name.toLowerCase().includes(searchQuery.toLowerCase());
    const matchesCat = selectedCategory ? p.category_id === selectedCategory : true;
    return matchesSearch && matchesCat;
  });

  const orderItems = currentOrder?.order_items ?? [];
  const discountHelper = currentOrder
    ? formatPercentOfSubtotal(discountInput, currentOrder.subtotal)
    : "—";
  const serviceHelper = currentOrder
    ? formatPercentOfSubtotal(serviceChargeInput, currentOrder.subtotal)
    : "—";
  const orderTotalNumeric = parseDecimal(currentOrder?.total);
  const cashReceivedNumeric = parseDecimal(cashReceivedInput);
  const serverDiscountNumeric = parseDecimal(currentOrder?.discount) ?? 0;
  const serverServiceNumeric = parseDecimal(currentOrder?.service_charge) ?? 0;
  const chargeInputsDisabled = areChargeInputsDisabled({
    isFinalized: Boolean(isFinalized),
    isMutating,
  });
  const hasUnsavedChargeState =
    isSavingCharges ||
    hasPendingCharges ||
    Boolean(discountError) ||
    Boolean(serviceChargeError) ||
    Boolean(chargesSaveError);
  const chargesBlocked = hasUnsavedChargeState;

  return (
    <Box className="flex flex-col h-full w-full min-h-0 min-w-0 p-3 md:p-4 bg-slate-100 rounded-xl shadow-sm border border-slate-200 overflow-hidden">
      {/* Top action buttons */}
      <Box className="flex justify-between items-center mb-4">
        <Typography variant="h5" className="font-bold text-slate-800">
          Billing POS Screen
        </Typography>
        <Box className="flex gap-2">
          {currentOrder && (
            <>
              <Button
                variant="outlined"
                color="secondary"
                disabled={isMutating}
                onClick={handleExitPOS}
              >
                Back
              </Button>
              {!isFinalized && (
                <Button
                  variant="outlined"
                  color="error"
                  startIcon={<Cancel />}
                  disabled={isMutating}
                  onClick={() => setOpenCancelOrderDialog(true)}
                >
                  Cancel Order
                </Button>
              )}
            </>
          )}
        </Box>
      </Box>

      {!currentOrder ? (
        <Box className="flex-1 flex flex-col overflow-hidden">
          <Box className="flex gap-2 mb-4 border-b border-slate-200 pb-2 flex-shrink-0">
            <Button
              variant={orderType === "dine_in" ? "contained" : "outlined"}
              onClick={() => setOrderType("dine_in")}
            >
              Dine-In Tables
            </Button>
            <Button
              variant={orderType === "parcel" ? "contained" : "outlined"}
              onClick={() => {
                setOrderType("parcel");
                void loadActiveParcelOrders();
              }}
            >
              Takeaway / Counter
            </Button>
          </Box>

          {orderType === "dine_in" ? (
            <Box className="flex-1 overflow-y-auto pr-1">
              <Typography variant="h6" className="font-semibold text-slate-700 mb-3">
                Select a Table to start billing:
              </Typography>
              {loading ? (
                <Typography className="text-slate-500">Loading tables...</Typography>
              ) : (
                <Grid container spacing={3}>
                  {tables.map((t) => (
                    <Grid size={{ xs: 6, sm: 4, md: 3, lg: 2 }} key={t.id}>
                      <Card
                        variant="outlined"
                        onClick={isMutating ? undefined : () => void handleSelectTable(t)}
                        className={`cursor-pointer transition-all duration-200 hover:scale-[1.03] ${
                          t.status === "occupied"
                            ? "bg-amber-50 border-amber-300"
                            : t.status === "billed"
                              ? "bg-emerald-50 border-emerald-300"
                              : "bg-white border-slate-200"
                        }`}
                      >
                        <CardContent className="text-center p-6">
                          <Typography variant="h6" className="font-bold text-slate-800">
                            {t.name}
                          </Typography>
                          <Chip
                            size="small"
                            label={t.status.toUpperCase()}
                            color={
                              t.status === "occupied"
                                ? "warning"
                                : t.status === "billed"
                                  ? "success"
                                  : "default"
                            }
                            className="mt-2"
                          />
                        </CardContent>
                      </Card>
                    </Grid>
                  ))}
                </Grid>
              )}
            </Box>
          ) : (
            <Box className="flex-1 overflow-y-auto pr-1">
              <Box className="flex justify-between items-center mb-3">
                <Typography variant="h6" className="font-semibold text-slate-700">
                  Active Takeaway Orders:
                </Typography>
                <Button
                  variant="contained"
                  color="primary"
                  startIcon={<Add />}
                  disabled={isMutating}
                  onClick={handleCreateTakeawayOrder}
                >
                  New Takeaway Order
                </Button>
              </Box>

              {activeParcelOrders.length === 0 ? (
                <Paper variant="outlined" className="p-6 text-center text-slate-500">
                  No active takeaway orders. Click &quot;New Takeaway Order&quot; to start.
                </Paper>
              ) : (
                <Grid container spacing={3}>
                  {activeParcelOrders.map((ord) => (
                    <Grid size={{ xs: 12, sm: 6, md: 4, lg: 3 }} key={ord.id}>
                      <Card
                        variant="outlined"
                        onClick={isMutating ? undefined : () => void handleSelectParcelOrder(ord)}
                        className="cursor-pointer transition-all duration-200 hover:scale-[1.03] bg-white border-slate-200"
                      >
                        <CardContent className="p-4">
                          <Typography variant="h6" className="font-bold text-slate-800 mb-1">
                            Order #{ord.id}
                          </Typography>
                          <Typography variant="body2" className="text-slate-600 mb-1">
                            Customer: {ord.customer?.name || "Walk-in"}
                          </Typography>
                          <Typography variant="body2" className="text-slate-600 mb-2">
                            Items: {formatOrderItemCount(ord)}
                          </Typography>
                          <Box className="flex justify-between items-center mt-2">
                            <Chip
                              size="small"
                              label={ord.status.toUpperCase()}
                              color={ord.status === "active" ? "warning" : "default"}
                            />
                            <Typography className="font-bold text-emerald-600">
                              {formatINR(ord.total)}
                            </Typography>
                          </Box>
                        </CardContent>
                      </Card>
                    </Grid>
                  ))}
                </Grid>
              )}
            </Box>
          )}
        </Box>
      ) : (
        <Box className="flex-1 flex gap-4 overflow-hidden min-h-0 w-full">
          {/* Left Panel: Category Tabs & Product Grid */}
          <Box className="flex-1 flex flex-col min-h-0 min-w-0 overflow-hidden">
            <Paper
              variant="outlined"
              className="p-2.5 mb-3 flex gap-2 overflow-x-auto shadow-sm flex-shrink-0 w-full min-w-0 border-slate-200"
              style={{ maxWidth: "100%", whiteSpace: "nowrap", scrollbarWidth: "thin" }}
            >
              <Chip
                label="All Categories"
                color={selectedCategory === null ? "primary" : "default"}
                onClick={() => setSelectedCategory(null)}
                className="cursor-pointer font-medium shrink-0"
              />
              {categories.map((c) => (
                <Chip
                  key={c.id}
                  label={c.name}
                  color={selectedCategory === c.id ? "primary" : "default"}
                  onClick={() => setSelectedCategory(c.id)}
                  className="cursor-pointer font-medium shrink-0"
                />
              ))}
            </Paper>

            <TextField
              variant="outlined"
              size="small"
              placeholder="Search dishes, drinks..."
              fullWidth
              className="bg-white mb-3"
              slotProps={{
                input: {
                  startAdornment: (
                    <InputAdornment position="start">
                      <Search />
                    </InputAdornment>
                  ),
                },
              }}
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
            />

            <Box className="flex-1 overflow-y-auto pr-1">
              <Grid container spacing={2}>
                {filteredProducts.map((p) => {
                  const isUnavailable = !p.is_available || isFinalized;
                  return (
                    <Grid size={{ xs: 6, sm: 4 }} key={p.id}>
                      <Card
                        variant="outlined"
                        onClick={isUnavailable ? undefined : () => void handleAddProduct(p)}
                        aria-disabled={isUnavailable}
                        className={`transition-all duration-200 ${
                          isUnavailable
                            ? "bg-slate-50 opacity-60 cursor-not-allowed border-slate-200"
                            : "cursor-pointer hover:border-blue-400 bg-white"
                        }`}
                      >
                        <CardContent className="p-3 relative">
                          <Box className="flex items-center gap-1.5 min-w-0">
                            <span
                              style={{
                                width: "8px",
                                height: "8px",
                                borderRadius: "50%",
                                backgroundColor: p.is_veg ? "#2e7d32" : "#d32f2f",
                                display: "inline-block",
                                flexShrink: 0,
                              }}
                            />
                            <Typography variant="body1" className="font-bold text-slate-800 truncate">
                              {p.name}
                            </Typography>
                          </Box>
                          <Typography variant="body2" className="text-slate-600 mt-1 font-semibold">
                            {formatINR(p.price)}
                          </Typography>
                          <Box className="mt-3 flex justify-between items-center gap-1">
                            <Chip size="small" label={`${p.gst_rate}% GST`} variant="outlined" />
                            {!p.is_available && (
                              <Chip size="small" label="UNAVAILABLE" color="error" variant="outlined" />
                            )}
                          </Box>
                        </CardContent>
                      </Card>
                    </Grid>
                  );
                })}
              </Grid>
            </Box>
          </Box>

          {/* Right Panel: Cart & Calculations */}
          <Box className="w-[330px] md:w-[370px] lg:w-[400px] flex flex-col min-h-0 flex-shrink-0 overflow-hidden">
            <Paper variant="outlined" className="p-4 flex flex-col h-full bg-white shadow-md border-l-4 border-l-blue-600">
              <Box className="flex justify-between items-center mb-2 gap-2">
                <Box className="min-w-0">
                  <Typography variant="h6" className="font-bold text-slate-900 flex items-center gap-2 truncate">
                    <ShoppingCart /> {selectedTable ? `${selectedTable.name} Cart` : `Order #${currentOrder.id} Cart`}
                  </Typography>
                  <Box className="flex items-center gap-1.5 mt-1">
                    <Chip
                      size="small"
                      label={currentOrder.gst_applicable ? "GST Enabled" : "GST Disabled"}
                      color={currentOrder.gst_applicable ? "info" : "default"}
                      variant="outlined"
                    />
                    <Chip size="small" label={currentOrder.status.toUpperCase()} variant="outlined" />
                  </Box>
                </Box>
                <IconButton disabled={isMutating} onClick={handleExitPOS}>
                  <Close />
                </IconButton>
              </Box>

              {isFinalized && (
                <Alert severity="info" className="mb-2 py-0.5 text-xs">
                  This order is finalized and cannot be edited.
                </Alert>
              )}

              {/* Loyalty customer search */}
              <Box className="flex gap-2 mb-2 mt-1">
                <TextField
                  placeholder="Customer Phone (Loyalty)"
                  size="small"
                  fullWidth
                  disabled={isFinalized || isMutating}
                  value={customerPhone}
                  onChange={(e) => setCustomerPhone(e.target.value)}
                />
                <Button variant="outlined" size="small" disabled={isFinalized || isMutating} onClick={handleLookupCustomer}>
                  Link
                </Button>
                <IconButton color="primary" disabled={isFinalized || isMutating} onClick={() => setOpenCustDialog(true)}>
                  <PersonAdd />
                </IconButton>
              </Box>
              {selectedCustomer && (
                <Box className="mb-2 px-3 py-1 bg-amber-50 rounded border border-amber-200 flex justify-between items-center">
                  <Typography variant="caption" className="font-semibold text-amber-800">
                    Linked: {selectedCustomer.name}
                  </Typography>
                  <Typography variant="caption" className="font-bold text-amber-600">
                    Loyalty: {selectedCustomer.loyalty_points} pts
                  </Typography>
                </Box>
              )}

              <Divider className="mb-2" />

              {/* Cart Items list */}
              <Box className="flex-1 w-full overflow-y-auto overflow-x-hidden mb-2 pr-1">
                {orderItems.length === 0 ? (
                  <Typography className="text-center text-slate-400 mt-10 font-medium">
                    Cart is empty. Select items from the menu.
                  </Typography>
                ) : (
                  orderItems.map((item) => (
                    <Box key={item.id} className="py-2 border-b border-slate-100 flex items-center justify-between min-w-0">
                      <Box className="flex-1 pr-2 min-w-0">
                        <Box className="flex items-center gap-1.5 min-w-0">
                          <Typography variant="body2" className="font-bold text-slate-800 truncate">
                            {item.name ?? "Unnamed item"}
                          </Typography>
                          {item.kot_id && (
                            <Chip size="small" label="KITCHEN" color="success" className="h-4 text-[9px] shrink-0" />
                          )}
                        </Box>
                        <Typography variant="caption" className="text-slate-400 block mt-0.5">
                          {formatINR(item.price)} | GST {Number(item.gst_rate)}%
                        </Typography>
                        {item.notes && (
                          <Typography variant="caption" className="text-slate-500 italic block truncate">
                            Note: {item.notes}
                          </Typography>
                        )}
                      </Box>
                      <Box className="flex items-center gap-1.5 flex-shrink-0">
                        <IconButton
                          size="small"
                          color="error"
                          disabled={isFinalized || isMutating || item.quantity <= 0}
                          onClick={() => void handleUpdateQty(item, item.quantity - 1)}
                        >
                          <Delete className="w-4 h-4" />
                        </IconButton>
                        <Typography variant="body2" className="font-bold w-6 text-center text-slate-800">
                          {item.quantity}
                        </Typography>
                        <IconButton
                          size="small"
                          color="primary"
                          disabled={isFinalized || isMutating || !!item.kot_id}
                          onClick={() => void handleUpdateQty(item, item.quantity + 1)}
                        >
                          <Add className="w-4 h-4" />
                        </IconButton>
                      </Box>
                    </Box>
                  ))
                )}
              </Box>

              {/* Server-calculated financial breakdown + fixed monetary inputs */}
              <Box className="bg-slate-50 p-3 rounded-lg border border-slate-200 text-sm flex-shrink-0">
                <Box className="flex justify-between items-center mb-1">
                  <Typography className="text-slate-600 text-xs">Subtotal</Typography>
                  <Typography className="font-bold text-slate-800 text-xs">
                    {formatINR(currentOrder.subtotal)}
                  </Typography>
                </Box>

                {/* Discount (₹) */}
                <Box className="mt-2">
                  <Box className="flex justify-between items-center gap-2">
                    <Typography className="text-slate-600 text-xs">Discount (₹)</Typography>
                    <TextField
                      type="number"
                      size="small"
                      disabled={chargeInputsDisabled}
                      error={Boolean(discountError)}
                      style={{ width: 120 }}
                      slotProps={{
                        input: {
                          startAdornment: <InputAdornment position="start">₹</InputAdornment>,
                        },
                        htmlInput: {
                          min: 0,
                          step: "0.01",
                          "aria-label": "Discount amount in INR",
                          style: { padding: "4px 8px", fontSize: "12px", textAlign: "right" },
                        },
                      }}
                      value={discountInput}
                      onChange={(e) => handleChargeChange("discount", e.target.value)}
                    />
                  </Box>
                  <Typography
                    variant="caption"
                    className={`block text-right text-[10px] mt-0.5 ${
                      discountError ? "text-red-600 font-medium" : "text-slate-500"
                    }`}
                  >
                    {discountError || discountHelper}
                  </Typography>
                </Box>

                {/* Service Charge (₹) */}
                <Box className="mt-2">
                  <Box className="flex justify-between items-center gap-2">
                    <Typography className="text-slate-600 text-xs">Service Charge (₹)</Typography>
                    <TextField
                      type="number"
                      size="small"
                      disabled={chargeInputsDisabled}
                      error={Boolean(serviceChargeError)}
                      style={{ width: 120 }}
                      slotProps={{
                        input: {
                          startAdornment: <InputAdornment position="start">₹</InputAdornment>,
                        },
                        htmlInput: {
                          min: 0,
                          step: "0.01",
                          "aria-label": "Service charge amount in INR",
                          style: { padding: "4px 8px", fontSize: "12px", textAlign: "right" },
                        },
                      }}
                      value={serviceChargeInput}
                      onChange={(e) => handleChargeChange("service_charge", e.target.value)}
                    />
                  </Box>
                  <Typography
                    variant="caption"
                    className={`block text-right text-[10px] mt-0.5 ${
                      serviceChargeError ? "text-red-600 font-medium" : "text-slate-500"
                    }`}
                  >
                    {serviceChargeError || serviceHelper}
                  </Typography>
                </Box>

                {chargesSaveError && (
                  <Alert
                    severity="error"
                    className="mt-2 py-0.5 px-2 text-[11px]"
                    action={
                      <Button
                        color="inherit"
                        size="small"
                        disabled={isMutating}
                        onClick={handleReloadOrderFromServer}
                        className="text-[10px] min-w-0 p-1"
                      >
                        Reset
                      </Button>
                    }
                  >
                    Unsaved: {chargesSaveError} (Server holds {formatINR(currentOrder.discount)} discount,{" "}
                    {formatINR(currentOrder.service_charge)} service charge)
                  </Alert>
                )}

                <Divider className="my-2" />

                <Box className="flex justify-between items-center mb-0.5">
                  <Typography className="text-slate-600 text-xs">
                    {currentOrder.gst_applicable ? "GST / Tax" : "GST / Tax (Disabled)"}
                  </Typography>
                  <Typography className="font-semibold text-slate-800 text-xs">
                    {formatINR(currentOrder.tax)}
                  </Typography>
                </Box>

                <Box className="flex justify-between items-center text-slate-500 italic">
                  <Typography variant="caption" className="text-[11px]">
                    Round-off
                  </Typography>
                  <Typography variant="caption" className="text-[11px]">
                    {formatINR(currentOrder.round_off)}
                  </Typography>
                </Box>

                <Divider className="my-1.5" />

                <Box className="flex justify-between items-center font-bold text-slate-900">
                  <Typography className="text-xs font-bold">
                    Final Total {isSavingCharges ? "(saving...)" : ""}
                  </Typography>
                  <Typography className="text-blue-600 text-base font-bold">
                    {formatINR(currentOrder.total)}
                  </Typography>
                </Box>
              </Box>

              {/* POS Cart Actions */}
              <Box className="mt-3 flex gap-2">
                <Button
                  variant="contained"
                  color="warning"
                  startIcon={<Fastfood />}
                  disabled={isFinalized || isMutating || isSavingCharges}
                  onClick={handleSendKOT}
                  fullWidth
                >
                  Send KOT
                </Button>
                <Button
                  variant="contained"
                  color="success"
                  startIcon={<PointOfSale />}
                  disabled={isFinalized || isMutating || chargesBlocked}
                  onClick={handleCheckout}
                  fullWidth
                >
                  Checkout
                </Button>
              </Box>
            </Paper>
          </Box>
        </Box>
      )}

      {/* Cancel Sent Item Dialog */}
      <Dialog
        open={openCancelItemDialog}
        onClose={() => {
          if (!isMutating) setOpenCancelItemDialog(false);
        }}
      >
        <DialogTitle className="font-bold text-slate-800">Cancel Sent Kitchen Item</DialogTitle>
        <DialogContent className="py-2 flex flex-col gap-3">
          <Typography variant="body2" className="text-slate-600">
            Dishes already sent to the kitchen cannot be reduced directly. Specify the cancelled quantity and reason to update the kitchen ticket.
          </Typography>
          {(discountError || serviceChargeError) && (
            <Alert severity="warning">
              You have invalid unsaved discount/service charge edits. Fix them before cancelling, or explicitly choose &quot;Discard Charge Edits &amp; Cancel Item&quot;.
            </Alert>
          )}
          {!(discountError || serviceChargeError) && (hasPendingCharges || isSavingCharges || chargesSaveError) && (
            <Alert severity="info">
              Pending discount/service charge edits will be saved before this item cancellation proceeds. If saving fails, cancellation will stop.
            </Alert>
          )}
          <TextField
            label="Quantity to Cancel"
            type="number"
            variant="outlined"
            size="small"
            fullWidth
            slotProps={{
              htmlInput: { min: 1, max: cancelItemTarget?.quantity || 1 },
            }}
            value={cancelQty}
            onChange={(e) => setCancelQty(Math.max(1, Math.min(Number(e.target.value), cancelItemTarget?.quantity || 1)))}
          />
          <TextField
            label="Reason for Cancellation"
            variant="outlined"
            size="small"
            fullWidth
            value={cancelReason}
            onChange={(e) => setCancelReason(e.target.value)}
          />
        </DialogContent>
        <DialogActions>
          <Button disabled={isMutating} onClick={() => setOpenCancelItemDialog(false)}>Dismiss</Button>
          {discountError || serviceChargeError ? (
            <Button
              onClick={() => void handleConfirmCancelItem(true)}
              color="error"
              variant="contained"
              disabled={isMutating}
            >
              Discard Charge Edits &amp; Cancel Item
            </Button>
          ) : (
            <Button
              onClick={() => void handleConfirmCancelItem(false)}
              color="error"
              variant="contained"
              disabled={isMutating}
            >
              Confirm Cancel
            </Button>
          )}
        </DialogActions>
      </Dialog>

      {/* Cancel Order Dialog */}
      <Dialog
        open={openCancelOrderDialog}
        onClose={() => {
          if (!isMutating) setOpenCancelOrderDialog(false);
        }}
      >
        <DialogTitle className="font-bold text-slate-800">Cancel Entire Order</DialogTitle>
        <DialogContent className="py-2">
          <Typography variant="body2" className="text-slate-600 mb-3">
            Are you sure you want to cancel the entire order? This will release the table and notify the kitchen of item voids.
          </Typography>
          {hasUnsavedChargeState && (
            <Alert severity="warning" className="mb-3">
              Unsaved discount/service charge edits will be discarded when this order is voided.
            </Alert>
          )}
          <TextField
            label="Cancellation Reason"
            variant="outlined"
            size="small"
            fullWidth
            value={orderCancelReason}
            onChange={(e) => setOrderCancelReason(e.target.value)}
          />
        </DialogContent>
        <DialogActions>
          <Button disabled={isMutating} onClick={() => setOpenCancelOrderDialog(false)}>Dismiss</Button>
          <Button onClick={handleCancelEntireOrder} color="error" variant="contained" disabled={isMutating}>
            Void Order
          </Button>
        </DialogActions>
      </Dialog>

      {/* Checkout Dialog */}
      <Dialog
        open={openCheckoutDialog}
        onClose={() => {
          if (!isMutating) setOpenCheckoutDialog(false);
        }}
        maxWidth="md"
        fullWidth
      >
        <DialogTitle className="font-bold text-slate-800">Record Checkout Payment</DialogTitle>
        <DialogContent className="py-2">
          <Grid container spacing={3}>
            <Grid size={{ xs: 12, md: 6 }}>
              <Box className="flex flex-col gap-4 mt-2">
                <TextField
                  select
                  label="Payment Method"
                  variant="outlined"
                  size="small"
                  fullWidth
                  disabled={isMutating}
                  value={paymentMode}
                  onChange={(e) => setPaymentMode(e.target.value as PaymentMode)}
                >
                  <MenuItem value="cash">Cash</MenuItem>
                  <MenuItem value="upi">UPI</MenuItem>
                  <MenuItem value="card">Card</MenuItem>
                  <MenuItem value="mixed">Mixed Split Mode</MenuItem>
                  <MenuItem value="nc">No Charge (NC)</MenuItem>
                </TextField>

                {paymentMode === "cash" && (
                  <>
                    <TextField
                      label="Amount Received (₹)"
                      type="number"
                      variant="outlined"
                      size="small"
                      fullWidth
                      disabled={isMutating}
                      slotProps={{
                        htmlInput: { min: 0, step: "0.01" },
                      }}
                      value={cashReceivedInput}
                      onChange={(e) => setCashReceivedInput(e.target.value)}
                    />
                    <Box className="p-3 bg-slate-50 rounded border border-slate-200">
                      <Typography variant="caption" className="text-slate-600 block">
                        Change Return Amount
                      </Typography>
                      <Typography variant="h6" className="font-bold text-slate-800">
                        {orderTotalNumeric === null || cashReceivedNumeric === null
                          ? "—"
                          : formatINR(Math.max(0, cashReceivedNumeric - orderTotalNumeric))}
                      </Typography>
                    </Box>
                  </>
                )}

                <TextField
                  label="Billing Notes"
                  variant="outlined"
                  size="small"
                  multiline
                  rows={3}
                  fullWidth
                  disabled={isMutating}
                  value={paymentNotes}
                  onChange={(e) => setPaymentNotes(e.target.value)}
                />
              </Box>
            </Grid>

            {/* Server-authoritative Receipt Preview */}
            <Grid size={{ xs: 12, md: 6 }}>
              {currentOrder && (
                <Paper variant="outlined" className="p-4 bg-yellow-50/30 border-yellow-200 font-mono text-xs max-h-96 overflow-y-auto">
                  <Typography className="text-center font-bold mb-1">*** RECEIPT PREVIEW ***</Typography>
                  <Typography className="text-center mb-3">BhojanBill Billing System</Typography>
                  <Divider className="my-1 border-dashed" />
                  <Typography>Order ID: #{currentOrder.id}</Typography>
                  <Typography>{selectedTable ? `Table: ${selectedTable.name}` : "Type: Takeaway"}</Typography>
                  <Typography>GST: {currentOrder.gst_applicable ? "Applicable" : "Disabled"}</Typography>
                  {selectedCustomer && <Typography>Customer: {selectedCustomer.name}</Typography>}
                  <Divider className="my-2 border-dashed" />
                  {orderItems.map((oi) => {
                    const priceNumeric = parseDecimal(oi.price);
                    return (
                      <Box key={oi.id} className="flex justify-between my-1">
                        <span>
                          {oi.name ?? "Unnamed item"} x{oi.quantity}
                        </span>
                        <span>
                          {priceNumeric === null ? "—" : formatINR(priceNumeric * oi.quantity)}
                        </span>
                      </Box>
                    );
                  })}
                  <Divider className="my-2 border-dashed" />
                  <Box className="flex justify-between">
                    <span>Subtotal</span>
                    <span>{formatINR(currentOrder.subtotal)}</span>
                  </Box>
                  {serverDiscountNumeric > 0 && (
                    <Box className="flex justify-between text-emerald-700">
                      <span>Discount ({formatPercentOfSubtotal(currentOrder.discount, currentOrder.subtotal)})</span>
                      <span>-{formatINR(currentOrder.discount)}</span>
                    </Box>
                  )}
                  {serverServiceNumeric > 0 && (
                    <Box className="flex justify-between">
                      <span>Service Charge ({formatPercentOfSubtotal(currentOrder.service_charge, currentOrder.subtotal)})</span>
                      <span>+{formatINR(currentOrder.service_charge)}</span>
                    </Box>
                  )}
                  <Box className="flex justify-between">
                    <span>{currentOrder.gst_applicable ? "Tax (GST)" : "Tax (GST Disabled)"}</span>
                    <span>{formatINR(currentOrder.tax)}</span>
                  </Box>
                  <Box className="flex justify-between text-slate-500 italic">
                    <span>Round-off</span>
                    <span>{formatINR(currentOrder.round_off)}</span>
                  </Box>
                  <Divider className="my-2 border-dashed" />
                  <Box className="flex justify-between font-bold text-sm">
                    <span>GRAND TOTAL</span>
                    <span>{formatINR(currentOrder.total)}</span>
                  </Box>
                </Paper>
              )}
            </Grid>
          </Grid>
        </DialogContent>
        <DialogActions className="p-4">
          <Button onClick={() => setOpenCheckoutDialog(false)} color="inherit" disabled={isMutating}>
            Cancel
          </Button>
          <Button
            onClick={handleCompleteCheckout}
            variant="contained"
            color="success"
            disabled={isMutating || chargesBlocked}
          >
            {isMutating ? "Processing..." : "Complete Bill & Print"}
          </Button>
        </DialogActions>
      </Dialog>

      {/* Add Customer Dialog (nested) */}
      <Dialog open={openCustDialog} onClose={() => setOpenCustDialog(false)}>
        <DialogTitle className="font-bold text-slate-800">Register Loyalty customer</DialogTitle>
        <DialogContent className="py-2 flex flex-col gap-3">
          <TextField
            label="Phone number"
            variant="outlined"
            size="small"
            fullWidth
            value={customerPhone}
            onChange={(e) => setCustomerPhone(e.target.value)}
          />
          <TextField
            label="Customer Name"
            variant="outlined"
            size="small"
            fullWidth
            value={newCustName}
            onChange={(e) => setNewCustName(e.target.value)}
          />
          <TextField
            label="Email Address"
            variant="outlined"
            size="small"
            fullWidth
            value={newCustEmail}
            onChange={(e) => setNewCustEmail(e.target.value)}
          />
        </DialogContent>
        <DialogActions>
          <Button onClick={() => setOpenCustDialog(false)}>Cancel</Button>
          <Button onClick={handleCreateCustomer} color="primary" variant="contained" disabled={isMutating}>
            Save Customer
          </Button>
        </DialogActions>
      </Dialog>
    </Box>
  );
};
