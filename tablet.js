"use strict";

const $ = id => document.getElementById(id);
let db;
let products = [];
let cart = new Map();
let token = "";
let syncing = false;
let saving = false;
let paymentServerOutdated = false;
let cashSession = null;
let cashLoaded = false;
let cashBusy = false;
let messageTimer;
let historySales = [];
let historyHasMore = false;
let historyBusy = false;
let historyDownloadedAt = "";
let inventory = [];
let inventoryDownloadedAt = "";
let inventoryBusy = false;
let editingInventoryItem = null;
let selectedCategory = "";
let recipes = [];
let recipesLoaded = false;
let recipesBusy = false;
let dishIngredients = [];
let dishImage = null;
let editingImageDish = null;
let newDishImage = null;
const money = cents => "RD$ " + (cents / 100).toLocaleString("es-DO", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const normalize = text => String(text).normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLocaleLowerCase();

function message(text) {
  const element = $("message");
  element.textContent = text;
  element.classList.add("visible");
  clearTimeout(messageTimer);
  messageTimer = setTimeout(() => element.classList.remove("visible"), 7000);
}

function openDatabase() {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open("restaurant-tablet", 1);
    request.onupgradeneeded = () => {
      request.result.createObjectStore("settings", { keyPath: "key" });
      request.result.createObjectStore("pending", { keyPath: "id" });
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
    request.onblocked = () => reject(new Error("Cierra otras pestañas de la aplicación."));
  });
}

function read(store, method, key) {
  return new Promise((resolve, reject) => {
    const transaction = db.transaction(store, "readonly");
    const request = key === undefined ? transaction.objectStore(store)[method]() : transaction.objectStore(store)[method](key);
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
    transaction.onabort = () => reject(transaction.error);
  });
}

function write(store, method, value) {
  return new Promise((resolve, reject) => {
    const transaction = db.transaction(store, "readwrite");
    transaction.objectStore(store)[method](value);
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error);
    transaction.onabort = () => reject(transaction.error || new Error("No se pudo guardar."));
  });
}

async function setting(key) {
  const result = await read("settings", "get", key);
  return result ? result.value : null;
}

function saveSetting(key, value) {
  return write("settings", "put", { key, value });
}

function totals() {
  let subtotal = 0;
  for (const line of cart.values()) subtotal += line.priceCents * line.quantity;
  return { subtotal, total: subtotal };
}

function cashCents(value) {
  const match = /^(\d{1,8})(?:[.,](\d{1,2}))?$/.exec(value.trim());
  if (!match) return null;
  const cents = Number(match[1]) * 100 + Number((match[2] || "").padEnd(2, "0"));
  return cents <= 9999999999 ? cents : null;
}

function renderPayment() {
  const selected = document.querySelector('input[name="payment-method"]:checked');
  const cash = selected && selected.value === "Efectivo";
  $("cash-fields").hidden = !cash;
  const received = cashCents($("cash-received").value);
  const change = received === null ? null : received - totals().total;
  $("cash-change").textContent = change === null || change < 0 ? "—" : money(change);
}

function paymentError(text) {
  $("payment-error").textContent = text;
  $("payment-error").hidden = !text;
}

function openPayment() {
  if (saving || !cart.size) return;
  if (!cashLoaded || !cashSession || cashSession.closedAt) {
    message("Abre la caja antes de cobrar.");
    showSection("cash");
    return;
  }
  $("payment-form").reset();
  paymentError("");
  $("payment-total").textContent = money(totals().total);
  $("payment-warning").hidden = !paymentServerOutdated;
  renderPayment();
  $("payment-dialog").showModal();
}

function renderReceipt(receipt) {
  $("receipt").hidden = !receipt;
  if (!receipt) return;
  const details = $("receipt-details");
  details.replaceChildren();
  const add = (label, value, className) => {
    const row = document.createElement("div");
    row.className = className || "receipt-row";
    const left = document.createElement("span");
    const right = document.createElement("strong");
    left.textContent = label;
    right.textContent = value;
    row.append(left, right);
    details.append(row);
  };
  add("Fecha", new Date(receipt.createdAt).toLocaleString("es-DO"), "receipt-row receipt-meta");
  add("Referencia", receipt.id, "receipt-row receipt-reference");
  const heading = document.createElement("p");
  heading.className = "receipt-label";
  heading.textContent = "DETALLE DEL PEDIDO";
  details.append(heading);
  for (const line of receipt.items)
    add(line.quantity + " × " + line.name, money(line.priceCents * line.quantity));
  add("Total", money(receipt.total), "receipt-row receipt-total");
  add("Método de pago", receipt.paymentMethod);
  if (receipt.paymentMethod === "Efectivo") {
    add("Recibido", money(receipt.amountReceivedCents));
    add("Cambio", money(receipt.amountReceivedCents - receipt.total));
  }
}

function savePendingSale(pending, receipt) {
  return new Promise((resolve, reject) => {
    const transaction = db.transaction(["pending", "settings"], "readwrite");
    transaction.objectStore("pending").add(pending);
    transaction.objectStore("settings").put({ key: "lastReceipt", value: receipt });
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error);
    transaction.onabort = () => reject(transaction.error || new Error("No se pudo guardar la venta."));
  });
}

function renderCategories() {
  const categories = [...new Set(products.map(p => p.category).filter(Boolean))]
    .sort((a, b) => a.localeCompare(b, "es"));
  if (selectedCategory && !categories.includes(selectedCategory)) selectedCategory = "";
  const filter = $("category-filter");
  filter.replaceChildren();
  filter.hidden = categories.length === 0;
  for (const name of ["", ...categories]) {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = name || "Todas";
    button.setAttribute("aria-pressed", String(name === selectedCategory));
    button.addEventListener("click", () => {
      selectedCategory = name;
      renderProducts();
    });
    filter.append(button);
  }
}

function renderProducts() {
  renderCategories();
  const list = $("product-list");
  list.replaceChildren();
  const search = $("search").value.trim().toLocaleLowerCase();
  const visible = products.filter(p => (!selectedCategory || p.category === selectedCategory) &&
    (p.name + " " + p.category).toLocaleLowerCase().includes(search));
  for (const product of visible) {
    const button = document.createElement("button");
    button.type = "button";
    if (product.image) {
      const picture = document.createElement("img");
      picture.className = "product-img";
      picture.src = product.image;
      picture.alt = "";
      picture.loading = "lazy";
      picture.addEventListener("error", () => picture.remove());
      button.append(picture);
    }
    button.append(document.createTextNode(product.name));
    const price = document.createElement("span");
    price.textContent = money(product.priceCents);
    button.append(price);
    button.addEventListener("click", () => {
      if (saving) return;
      if (product.priceCents > 100000000) {
        message("El precio de este producto supera el límite permitido.");
        return;
      }
      const current = cart.get(product.id);
      if (!current && cart.size >= 100) {
        message("Máximo 100 productos diferentes por venta.");
        return;
      }
      if (current && current.quantity >= 100) {
        message("Máximo 100 unidades por producto.");
        return;
      }
      if (current) current.quantity++;
      else cart.set(product.id, { productId: product.id, name: product.name, quantity: 1, priceCents: product.priceCents });
      renderCart();
    });
    list.append(button);
  }
  $("catalog-info").textContent = products.length ? products.length + " productos descargados." : "No hay productos descargados. Conecta la tablet y sincroniza.";
}

function renderCart() {
  const list = $("cart-list");
  list.replaceChildren();
  for (const line of cart.values()) {
    const row = document.createElement("div");
    row.className = "cart-line";
    const detail = document.createElement("span");
    detail.textContent = line.name + " × " + line.quantity + " — " + money(line.priceCents * line.quantity);
    const remove = document.createElement("button");
    remove.type = "button";
    remove.textContent = "−";
    remove.setAttribute("aria-label", "Quitar una unidad de " + line.name);
    remove.addEventListener("click", () => {
      if (saving) return;
      if (--line.quantity === 0) cart.delete(line.productId);
      renderCart();
    });
    row.append(detail, remove);
    list.append(row);
  }
  const amounts = totals();
  $("subtotal").textContent = money(amounts.subtotal);
  $("total").textContent = money(amounts.total);
  $("save-sale").disabled = !cart.size || saving || !db;
  $("payment-methods").disabled = saving;
  $("cash-received").disabled = saving;
  $("cancel-payment").disabled = saving;
  $("confirm-payment").disabled = saving;
  renderPayment();
}

async function renderPending() {
  const pending = await read("pending", "getAll");
  pending.sort((a, b) => a.createdAt.localeCompare(b.createdAt));
  $("pending-count").textContent = pending.length;
  const list = $("pending-list");
  list.replaceChildren();
  for (const sale of pending) {
    const item = document.createElement("li");
    item.textContent = new Date(sale.createdAt).toLocaleString("es-DO") + " — " + money(sale.total) +
      " — " + sale.id + (sale.error ? " — " + sale.error : "");
    if (sale.error) item.className = "error";
    list.append(item);
  }
  return pending;
}

async function api(path, options = {}) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 10000);
  try {
    const response = await fetch("./api/" + path, {
      ...options,
      headers: { "Authorization": "Bearer " + token, ...(options.headers || {}) },
      cache: "no-store",
      signal: controller.signal
    });
    const data = await response.json();
    if (!response.ok) {
      const error = new Error(data.error || "Error de sincronización.");
      error.status = response.status;
      throw error;
    }
    return data;
  } finally {
    clearTimeout(timeout);
  }
}

function renderHistory() {
  const list = $("history-list");
  list.replaceChildren();
  for (const sale of historySales) {
    const item = document.createElement("li");
    item.textContent = "Venta #" + sale.id + " — " + (sale.createdAt || "Fecha no disponible") +
      " (hora de la PC) — " + money(sale.totalCents) +
      (sale.orderId === null ? "" : " — Pedido #" + sale.orderId);
    list.append(item);
  }
  $("history-more").hidden = !historyHasMore;
  $("history-more").disabled = historyBusy;
  $("refresh-history").disabled = historyBusy;
}

async function loadHistory(more) {
  if (historyBusy || !db || !token) return;
  historyBusy = true;
  renderHistory();
  try {
    const cursor = more && historySales.length ? "?before=" + historySales[historySales.length - 1].id : "";
    const result = await api("history" + cursor);
    if (!Array.isArray(result.sales) || result.sales.some(s =>
      !Number.isSafeInteger(s.id) || s.id <= 0 ||
      !(s.orderId === null || Number.isSafeInteger(s.orderId)) ||
      !(s.createdAt === null || typeof s.createdAt === "string") ||
      !Number.isSafeInteger(s.totalCents)) || typeof result.hasMore !== "boolean")
      throw new Error("El historial recibido no es válido.");
    if (!more) {
      const snapshot = { sales: result.sales, hasMore: result.hasMore, downloadedAt: new Date().toISOString() };
      await saveSetting("history", snapshot);
      historySales = result.sales;
      historyDownloadedAt = snapshot.downloadedAt;
    } else {
      historySales = historySales.concat(result.sales);
    }
    historyHasMore = result.hasMore;
    $("history-status").textContent = historySales.length
      ? "Historial de la PC. Actualizado: " + new Date(historyDownloadedAt).toLocaleString("es-DO") + ". Las ventas pendientes aparecen en Ventas."
      : "No hay ventas registradas en la PC. Las ventas pendientes aparecen en Ventas.";
  } catch (error) {
    $("history-status").textContent = historyDownloadedAt
      ? "No se pudo actualizar. Se muestra el historial descargado: " + new Date(historyDownloadedAt).toLocaleString("es-DO") + "."
      : "No se pudo descargar el historial de la PC.";
    message("No se pudo cargar el historial: " + error.message);
  } finally {
    historyBusy = false;
    renderHistory();
  }
}

function setInventoryBusy(busy) {
  inventoryBusy = busy;
  $("refresh-inventory").disabled = busy;
  $("save-inventory").disabled = busy;
  $("cancel-inventory").disabled = busy;
  for (const button of $("inventory-list").querySelectorAll("button")) button.disabled = busy;
}

function openInventoryEdit(item) {
  editingInventoryItem = item;
  $("inventory-edit-title").textContent = "Editar: " + item.name;
  $("inventory-name").value = item.name;
  $("inventory-category").value = item.category;
  $("inventory-quantity").value = item.quantity;
  $("inventory-quantity").step = item.quantityScale < 0 ? "any" : String(10 ** -item.quantityScale);
  $("inventory-quantity-note").textContent = item.quantityScale === 0
    ? "La base de la PC solo admite cantidades enteras." :
    item.quantityScale < 0 ? "El tipo de cantidad de la PC no permite editar desde la tablet." :
    "La base de la PC admite hasta " + item.quantityScale + " decimales.";
  $("inventory-minimum").value = item.minimumStock;
  $("inventory-cost").value = item.cost;
  $("inventory-unit").textContent = item.unit;
  $("inventory-purchase-unit").textContent = item.purchaseUnit;
  $("inventory-password").value = "";
  $("inventory-form").hidden = false;
  $("inventory-name").focus();
}

function closeInventoryEdit() {
  editingInventoryItem = null;
  $("inventory-form").hidden = true;
  $("inventory-password").value = "";
}

function renderInventory() {
  const list = $("inventory-list");
  list.replaceChildren();
  const searchText = $("inventory-search").value.trim();
  const terms = normalize(searchText).split(/\s+/).filter(Boolean);
  const matching = inventory.filter(item => {
    const state = item.quantity <= item.minimumStock ? "stock bajo" : "ok";
    const haystack = normalize([item.name, item.category, item.unit, item.purchaseUnit, state].join(" "));
    return terms.every(term => haystack.includes(term));
  });
  $("clear-inventory-search").hidden = !searchText;
  $("inventory-count").textContent = inventory.length
    ? "Mostrando " + matching.length + " de " + inventory.length + " ingredientes."
    : "";
  for (const item of matching) {
    const row = document.createElement("tr");
    const lowStock = item.quantity <= item.minimumStock;
    for (const value of [item.id, item.name, item.category, item.purchaseUnit, item.unit,
      item.conversionFactor, item.quantity, item.cost.toFixed(2), item.minimumStock]) {
      const cell = document.createElement("td");
      cell.textContent = String(value);
      row.append(cell);
    }
    const state = document.createElement("td");
    state.textContent = lowStock ? "Stock bajo" : "OK";
    if (lowStock) state.className = "low-stock";
    row.append(state);
    const action = document.createElement("td");
    const edit = document.createElement("button");
    edit.type = "button";
    edit.textContent = "Editar";
    edit.setAttribute("aria-label", "Editar " + item.name);
    edit.disabled = inventoryBusy;
    edit.addEventListener("click", () => openInventoryEdit(item));
    action.append(edit);
    row.append(action);
    list.append(row);
  }
  $("inventory-empty").hidden = matching.length > 0;
  $("inventory-empty").textContent = inventory.length
    ? "No hay ingredientes que coincidan con la búsqueda."
    : inventoryDownloadedAt ? "No hay ingredientes en el inventario descargado." : "Aún no se ha descargado el inventario.";
}

function validInventoryItems(items) {
  return Array.isArray(items) && items.every(item => item &&
    Number.isSafeInteger(item.id) && item.id > 0 &&
    typeof item.name === "string" && typeof item.category === "string" &&
    typeof item.unit === "string" && typeof item.purchaseUnit === "string" &&
    Number.isFinite(item.quantity) && Number.isFinite(item.minimumStock) &&
    Number.isFinite(item.cost) && Number.isFinite(item.conversionFactor) &&
    Number.isInteger(item.quantityScale) && item.quantityScale >= -1 && item.quantityScale <= 4);
}

async function loadInventory() {
  if (inventoryBusy || !db) return null;
  if (!token) {
    $("inventory-status").textContent = "Autoriza la tablet con la clave del servidor de la PC para descargar el inventario.";
    $("setup").hidden = false;
    return null;
  }
  setInventoryBusy(true);
  try {
    const result = await api("inventory");
    if (!validInventoryItems(result.items))
      throw new Error("El inventario recibido no es válido.");
    const snapshot = { items: result.items, downloadedAt: new Date().toISOString() };
    await saveSetting("inventory", snapshot);
    inventory = snapshot.items;
    inventoryDownloadedAt = snapshot.downloadedAt;
    $("inventory-status").textContent = "Actualizado: " + new Date(inventoryDownloadedAt).toLocaleString("es-DO") + ".";
    renderInventory();
    return true;
  } catch (error) {
    if (error.status === 401) $("setup").hidden = false;
    $("inventory-status").textContent = inventoryDownloadedAt
      ? "No se pudo actualizar. Datos descargados: " + new Date(inventoryDownloadedAt).toLocaleString("es-DO") + "."
      : "No se pudo descargar el inventario.";
    message("No se pudo cargar el inventario: " + error.message);
    return false;
  } finally {
    setInventoryBusy(false);
  }
}

async function saveInventory(event) {
  event.preventDefault();
  const item = editingInventoryItem;
  if (!item || inventoryBusy) return;
  const edit = {
    id: item.id,
    name: $("inventory-name").value,
    category: $("inventory-category").value,
    quantity: Number($("inventory-quantity").value),
    minimumStock: Number($("inventory-minimum").value),
    cost: Number($("inventory-cost").value),
    expectedName: item.name,
    expectedCategory: item.category,
    expectedQuantity: item.quantity,
    expectedMinimumStock: item.minimumStock,
    expectedCost: item.cost,
    expectedUnit: item.unit,
    expectedPurchaseUnit: item.purchaseUnit,
    expectedConversionFactor: item.conversionFactor,
    password: $("inventory-password").value
  };
  $("inventory-password").value = "";
  setInventoryBusy(true);
  try {
    await api("inventory", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(edit) });
    message("Ingrediente actualizado en la PC.");
    closeInventoryEdit();
    setInventoryBusy(false);
    await loadInventory();
  } catch (error) {
    message("No se confirmó el cambio de inventario: " + error.message + " Actualiza y verifica antes de volver a guardar.");
  } finally {
    setInventoryBusy(false);
  }
}

async function loadCatalog() {
  const catalog = await api("catalog");
  if (!Array.isArray(catalog.products) || catalog.products.some(p =>
    !Number.isSafeInteger(p.id) || typeof p.name !== "string" || !(p.image == null || typeof p.image === "string") ||
    typeof p.category !== "string" || !Number.isSafeInteger(p.priceCents) || p.priceCents < 0))
    throw new Error("El catálogo recibido no es válido.");
  await saveSetting("products", catalog.products);
  products = catalog.products;
  renderProducts();
}

function validRecipes(dishes) {
  return Array.isArray(dishes) && dishes.every(dish => dish &&
    Number.isSafeInteger(dish.id) && typeof dish.name === "string" && typeof dish.category === "string" &&
    Number.isSafeInteger(dish.priceCents) && typeof dish.isCombo === "boolean" && Array.isArray(dish.ingredients) &&
    (dish.image == null || typeof dish.image === "string") &&
    dish.ingredients.every(item => item && typeof item.name === "string" &&
      Number.isFinite(item.quantity) && typeof item.unit === "string"));
}

function renderRecipes() {
  const list = $("recipes-list");
  list.replaceChildren();
  const search = $("recipes-search").value.trim().toLocaleLowerCase();
  const matching = recipes.filter(dish => (dish.name + " " + dish.category).toLocaleLowerCase().includes(search));
  let currentCategory = null;
  for (const dish of matching) {
    if (dish.category !== currentCategory) {
      currentCategory = dish.category;
      const heading = document.createElement("h3");
      heading.className = "recipe-category";
      heading.textContent = currentCategory || "Sin sección";
      list.append(heading);
    }
    const card = document.createElement("article");
    card.className = "recipe-card";
    const thumb = document.createElement(dish.image ? "img" : "div");
    thumb.className = "recipe-thumb";
    if (dish.image) {
      thumb.src = dish.image;
      thumb.alt = "Imagen de " + dish.name;
      thumb.loading = "lazy";
    } else {
      thumb.textContent = "🍽️";
      thumb.setAttribute("aria-hidden", "true");
    }
    const body = document.createElement("div");
    body.className = "recipe-body";
    const title = document.createElement("div");
    title.className = "recipe-title";
    const name = document.createElement("strong");
    name.textContent = dish.name;
    const price = document.createElement("span");
    price.textContent = money(dish.priceCents);
    title.append(name, price);
    body.append(title);
    const items = document.createElement("ul");
    if (dish.isCombo) {
      const item = document.createElement("li");
      item.textContent = "Combo: descuenta los ingredientes de los platos que lo forman.";
      items.append(item);
    } else if (!dish.ingredients.length) {
      const item = document.createElement("li");
      item.className = "error";
      item.textContent = "Sin receta: no se puede vender hasta añadir ingredientes en la PC.";
      items.append(item);
    }
    for (const ingredient of dish.ingredients) {
      const item = document.createElement("li");
      item.textContent = ingredient.name + " — " + ingredient.quantity + " " + ingredient.unit;
      items.append(item);
    }
    body.append(items);
    const editImage = document.createElement("button");
    editImage.type = "button";
    editImage.className = "edit-image";
    editImage.textContent = dish.image ? "Cambiar imagen" : "Añadir imagen";
    editImage.setAttribute("aria-label", editImage.textContent + " de " + dish.name);
    editImage.addEventListener("click", () => openImageForm(dish));
    body.append(editImage);
    card.append(thumb, body);
    list.append(card);
  }
  $("recipes-empty").hidden = matching.length > 0;
  $("recipes-empty").textContent = !recipesLoaded
    ? "Aún no se han descargado las recetas."
    : recipes.length ? "No hay platos que coincidan con la búsqueda." : "Todavía no hay platos en el menú.";
}

function setRecipesBusy(busy) {
  recipesBusy = busy;
  for (const id of ["refresh-recipes", "new-dish", "save-dish", "cancel-dish", "add-ingredient", "save-image", "remove-image", "cancel-image"]) $(id).disabled = busy;
  for (const button of document.querySelectorAll(".edit-image")) button.disabled = busy;
}

async function loadRecipes() {
  if (recipesBusy || !db) return false;
  if (!token) {
    $("recipes-status").textContent = "Autoriza la tablet con la clave del servidor de la PC para descargar las recetas.";
    $("setup").hidden = false;
    return false;
  }
  setRecipesBusy(true);
  try {
    const result = await api("recipes");
    if (!validRecipes(result.dishes)) throw new Error("Las recetas recibidas no son válidas.");
    recipes = result.dishes;
    recipesLoaded = true;
    $("recipes-status").textContent = recipes.length + " platos en el menú. Actualizado: " + new Date().toLocaleString("es-DO");
    renderRecipes();
    return true;
  } catch (error) {
    if (error.status === 401) $("setup").hidden = false;
    $("recipes-status").textContent = recipesLoaded
      ? "No se pudo actualizar. Se muestran las recetas descargadas."
      : "No se pudieron descargar las recetas de la PC.";
    message("No se pudieron cargar las recetas: " + error.message);
    return false;
  } finally {
    setRecipesBusy(false);
  }
}

function selectedIngredient() {
  const id = Number($("dish-ingredient").value);
  return inventory.find(item => item.id === id) || null;
}

function updateIngredientHint() {
  const item = selectedIngredient();
  $("dish-unit").textContent = item ? "(" + item.unit + ")" : "";
  $("dish-ingredient-note").textContent = item
    ? "Existencia actual: " + item.quantity + " " + item.unit + "." +
      (item.quantityScale === 0 ? " Esta existencia solo admite enteros: las ventas redondearán el descuento de cantidades con decimales." : "")
    : "";
}

function renderDishIngredients() {
  const list = $("dish-ingredients");
  list.replaceChildren();
  for (const line of dishIngredients) {
    const row = document.createElement("li");
    const text = document.createElement("span");
    text.textContent = line.name + " — " + line.quantity + " " + line.unit;
    const remove = document.createElement("button");
    remove.type = "button";
    remove.textContent = "Quitar";
    remove.setAttribute("aria-label", "Quitar " + line.name + " de la receta");
    remove.addEventListener("click", () => {
      dishIngredients = dishIngredients.filter(other => other.id !== line.id);
      renderDishIngredients();
    });
    row.append(text, remove);
    list.append(row);
  }
  $("dish-ingredients-empty").hidden = dishIngredients.length > 0;
}

function readImageAsJpeg(file) {
  return new Promise((resolve, reject) => {
    if (!file.type.startsWith("image/")) {
      reject(new Error("Elige un archivo de imagen."));
      return;
    }
    if (file.size > 25 * 1024 * 1024) {
      reject(new Error("La imagen es demasiado grande."));
      return;
    }
    const url = URL.createObjectURL(file);
    const image = new Image();
    image.onload = () => {
      URL.revokeObjectURL(url);
      const scale = Math.min(1, 800 / Math.max(image.naturalWidth, image.naturalHeight));
      const canvas = document.createElement("canvas");
      canvas.width = Math.max(1, Math.round(image.naturalWidth * scale));
      canvas.height = Math.max(1, Math.round(image.naturalHeight * scale));
      const context = canvas.getContext("2d");
      context.fillStyle = "#ffffff";
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.drawImage(image, 0, 0, canvas.width, canvas.height);
      let quality = 0.85;
      let dataUrl = canvas.toDataURL("image/jpeg", quality);
      while (dataUrl.length > 1300000 && quality > 0.4) {
        quality -= 0.15;
        dataUrl = canvas.toDataURL("image/jpeg", quality);
      }
      if (dataUrl.length > 1300000) reject(new Error("La imagen es demasiado pesada. Elige otra."));
      else resolve(dataUrl);
    };
    image.onerror = () => {
      URL.revokeObjectURL(url);
      reject(new Error("No se pudo leer la imagen. Usa una foto en formato JPG o PNG."));
    };
    image.src = url;
  });
}

async function chooseImage(input, preview, onChange) {
  const file = input.files && input.files[0];
  preview.hidden = true;
  preview.removeAttribute("src");
  if (!file) {
    onChange(null);
    return;
  }
  try {
    const dataUrl = await readImageAsJpeg(file);
    preview.src = dataUrl;
    preview.hidden = false;
    onChange(dataUrl);
  } catch (error) {
    input.value = "";
    onChange(null);
    message(error.message);
  }
}

const imageBase64 = dataUrl => dataUrl.slice(dataUrl.indexOf(",") + 1);

function resetDishImage() {
  dishImage = null;
  $("dish-image").value = "";
  $("dish-image-preview").hidden = true;
  $("dish-image-preview").removeAttribute("src");
  $("dish-image-clear").hidden = true;
}

function closeImageForm() {
  $("image-form").hidden = true;
  $("image-password").value = "";
  $("image-file").value = "";
  $("image-new-preview").hidden = true;
  $("image-new-preview").removeAttribute("src");
  editingImageDish = null;
  newDishImage = null;
}

function openImageForm(dish) {
  if (recipesBusy) return;
  if (!token) {
    $("setup").hidden = false;
    message("Autoriza la tablet con la clave del servidor de la PC para cambiar imágenes.");
    return;
  }
  closeDishForm();
  closeImageForm();
  editingImageDish = dish;
  $("image-form-title").textContent = "Imagen de: " + dish.name;
  $("image-current").hidden = !dish.image;
  if (dish.image) $("image-current").src = dish.image;
  else $("image-current").removeAttribute("src");
  $("image-current-empty").hidden = !!dish.image;
  $("remove-image").hidden = !dish.image;
  $("image-form").hidden = false;
  $("image-form").scrollIntoView({ block: "center" });
  $("image-file").focus();
}

async function sendDishImage(body, successText) {
  if (recipesBusy) return;
  setRecipesBusy(true);
  try {
    await api("recipes/image", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  } catch (error) {
    setRecipesBusy(false);
    message("No se guardó el cambio de imagen: " + error.message);
    return;
  }
  setRecipesBusy(false);
  closeImageForm();
  try { await loadCatalog(); } catch (error) { /* se actualizará al sincronizar */ }
  await loadRecipes();
  message(successText);
}

function saveDishImage(event) {
  event.preventDefault();
  if (!editingImageDish) return;
  if (!newDishImage) {
    message("Elige una imagen nueva para el plato.");
    return;
  }
  const body = { id: editingImageDish.id, image: imageBase64(newDishImage), password: $("image-password").value };
  $("image-password").value = "";
  return sendDishImage(body, "Imagen de «" + editingImageDish.name + "» guardada.");
}

function removeDishImage() {
  if (!editingImageDish) return;
  const body = { id: editingImageDish.id, remove: true, password: $("image-password").value };
  $("image-password").value = "";
  return sendDishImage(body, "Imagen de «" + editingImageDish.name + "» quitada.");
}

function closeDishForm() {
  $("dish-form").hidden = true;
  $("dish-password").value = "";
  dishIngredients = [];
  resetDishImage();
  renderDishIngredients();
}

function fillIngredientOptions() {
  const select = $("dish-ingredient");
  const previous = select.value;
  const terms = normalize($("dish-ingredient-search").value.trim()).split(/\s+/).filter(Boolean);
  select.replaceChildren();
  const matching = [...inventory]
    .sort((a, b) => a.name.localeCompare(b.name, "es"))
    .filter(item => {
      const haystack = normalize(item.name + " " + item.category);
      return terms.every(term => haystack.includes(term));
    });
  for (const item of matching) {
    const option = document.createElement("option");
    option.value = String(item.id);
    option.textContent = item.name + " (" + item.unit + ")";
    select.append(option);
  }
  if (!matching.length) {
    const option = document.createElement("option");
    option.disabled = true;
    option.selected = true;
    option.textContent = "Ningún ingrediente coincide";
    select.append(option);
  } else if (matching.some(item => String(item.id) === previous)) {
    select.value = previous;
  }
  updateIngredientHint();
}

async function openDishForm() {
  if (recipesBusy) return;
  if (!token) {
    $("setup").hidden = false;
    message("Autoriza la tablet con la clave del servidor de la PC para crear platos.");
    return;
  }
  if (!inventory.length && !(await loadInventory())) {
    message("Se necesita el inventario de la PC para elegir los ingredientes.");
    return;
  }
  $("dish-form").reset();
  resetDishImage();
  closeImageForm();
  fillIngredientOptions();
  const categories = new Set([...products.map(p => p.category), ...recipes.map(d => d.category)].filter(Boolean));
  const datalist = $("dish-categories");
  datalist.replaceChildren();
  for (const name of [...categories].sort((a, b) => a.localeCompare(b, "es"))) {
    const option = document.createElement("option");
    option.value = name;
    datalist.append(option);
  }
  dishIngredients = [];
  renderDishIngredients();
  $("dish-form").hidden = false;
  $("dish-name").focus();
}

function addDishIngredient() {
  const item = selectedIngredient();
  const quantity = Number($("dish-quantity").value);
  if (!item) {
    message("Elige un ingrediente del inventario.");
    return;
  }
  if (!(quantity > 0) || quantity > 1000000 || Math.round(quantity * 10000) / 10000 !== quantity) {
    message("Escribe una cantidad mayor que cero, de hasta 4 decimales.");
    $("dish-quantity").focus();
    return;
  }
  const existing = dishIngredients.find(line => line.id === item.id);
  if (existing) existing.quantity = quantity;
  else dishIngredients.push({ id: item.id, name: item.name, unit: item.unit, quantity });
  $("dish-quantity").value = "";
  renderDishIngredients();
  $("dish-quantity").focus();
}

async function saveDish(event) {
  event.preventDefault();
  if (recipesBusy) return;
  const price = Number($("dish-price").value);
  const priceCents = Math.round(price * 100);
  if (!(price > 0) || priceCents > 100000000) {
    message("Escribe un precio válido.");
    return;
  }
  if (!dishIngredients.length) {
    message("Añade al menos un ingrediente del inventario.");
    return;
  }
  const dish = {
    name: $("dish-name").value.trim(),
    category: $("dish-category").value.trim(),
    priceCents,
    ingredients: dishIngredients.map(line => ({ id: line.id, quantity: line.quantity })),
    image: dishImage ? imageBase64(dishImage) : undefined,
    password: $("dish-password").value
  };
  $("dish-password").value = "";
  setRecipesBusy(true);
  let result;
  try {
    result = await api("recipes", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(dish) });
  } catch (error) {
    setRecipesBusy(false);
    message("No se creó el plato: " + error.message);
    return;
  }
  setRecipesBusy(false);
  closeDishForm();
  selectedCategory = dish.category;
  let refreshed = true;
  try { await loadCatalog(); } catch (error) { refreshed = false; }
  await loadRecipes();
  const imageNote = dish.image && result.imageSaved === false
    ? " La imagen no se pudo guardar: añádela con «Añadir imagen»."
    : "";
  message((refreshed
    ? "Plato «" + dish.name + "» agregado al menú, en la sección «" + dish.category + "»."
    : "Plato creado en la PC. Pulsa Sincronizar para verlo en Ventas.") + imageNote);
}

function showSection(section) {
  if (section !== "inventory") $("inventory-password").value = "";
  if (section !== "recipes") {
    $("dish-password").value = "";
    $("image-password").value = "";
  }
  $("home").hidden = section !== "home";
  document.querySelector("main").hidden = section !== "sales";
  document.querySelector(".pending").hidden = section !== "sales";
  $("history").hidden = section !== "history";
  $("inventory").hidden = section !== "inventory";
  $("recipes").hidden = section !== "recipes";
  $("cash").hidden = section !== "cash";
  if (section !== "cash") $("cash-password").value = "";
  for (const name of ["home", "sales", "history", "inventory", "recipes", "cash"]) {
    if (name === section) $("show-" + name).setAttribute("aria-current", "page");
    else $("show-" + name).removeAttribute("aria-current");
  }
  if (section === "history") loadHistory(false);
  if (section === "inventory") loadInventory();
  if (section === "recipes") loadRecipes();
  if (section === "cash") refreshCash(true);
}

function validCashSession(session) {
  return session === null || (session && Number.isSafeInteger(session.id) && session.id > 0 &&
    typeof session.openedAt === "string" && (session.closedAt === null || typeof session.closedAt === "string") &&
    Number.isSafeInteger(session.openingCents) && Number.isSafeInteger(session.cashCents) &&
    Number.isSafeInteger(session.expectedCents) && (session.countedCents === null || Number.isSafeInteger(session.countedCents)));
}

function renderCash() {
  const open = cashSession && !cashSession.closedAt;
  $("cash-form").hidden = !cashLoaded;
  $("cash-status").textContent = !cashLoaded ? "Conecta con la PC para consultar la caja." :
    open ? "Caja abierta" : "Caja cerrada";
  $("cash-summary").hidden = !cashSession;
  if (cashSession) {
    $("cash-opened").textContent = new Date(cashSession.openedAt).toLocaleString("es-DO");
    $("cash-opening").textContent = money(cashSession.openingCents);
    $("cash-sales").textContent = money(cashSession.cashCents);
    $("cash-expected").textContent = money(cashSession.expectedCents);
    $("cash-counted-row").hidden = cashSession.countedCents === null;
    $("cash-difference-row").hidden = cashSession.countedCents === null;
    if (cashSession.countedCents !== null) {
      $("cash-counted").textContent = money(cashSession.countedCents);
      $("cash-difference").textContent = money(cashSession.countedCents - cashSession.expectedCents);
    }
  }
  $("cash-form-title").textContent = open ? "Cerrar caja" : "Abrir caja";
  $("cash-amount-label").textContent = open ? "Efectivo contado" : "Monto inicial";
  $("cash-submit").textContent = open ? "Cerrar caja" : "Abrir caja";
  $("cash-submit").disabled = cashBusy;
  $("refresh-cash").disabled = cashBusy;
}

async function refreshCash(withHistory) {
  if (cashBusy || !db || !token) return false;
  cashBusy = true;
  renderCash();
  try {
    const result = await api("cash");
    if (!validCashSession(result.session)) throw new Error("La caja recibida no es válida.");
    await saveSetting("cash", result.session);
    cashSession = result.session;
    cashLoaded = true;
    if (withHistory) {
      const history = await api("cash/history");
      if (!Array.isArray(history.sessions)) throw new Error("El historial de caja no es válido.");
      const list = $("cash-history");
      list.replaceChildren();
      for (const item of history.sessions) {
        const row = document.createElement("li");
        row.textContent = "Turno #" + item.id + " · " + new Date(item.closedAt).toLocaleString("es-DO") +
          " · Esperado " + (item.expectedCents === null ? "—" : money(item.expectedCents)) +
          " · Contado " + (item.countedCents === null ? "—" : money(item.countedCents));
        list.append(row);
      }
    }
    return true;
  } catch (error) {
    if (error.status === 401) $("setup").hidden = false;
    message("No se pudo actualizar la caja: " + error.message);
    return false;
  } finally {
    cashBusy = false;
    renderCash();
  }
}

async function changeCash(event) {
  event.preventDefault();
  if (cashBusy || !cashLoaded) return;
  const amount = cashCents($("cash-amount").value);
  if (amount === null) {
    message("Introduce un monto válido para la caja.");
    return;
  }
  const closingId = cashSession && !cashSession.closedAt ? cashSession.id : null;
  const password = $("cash-password").value;
  $("cash-password").value = "";
  if (closingId) {
    await sync();
    if ((await renderPending()).length) {
      message("Sincroniza o resuelve las ventas pendientes de esta tablet antes de cerrar.");
      return;
    }
    if (!cashSession || cashSession.id !== closingId || cashSession.closedAt) {
      message("El turno cambió. Actualiza la caja antes de continuar.");
      return;
    }
  }
  cashBusy = true;
  renderCash();
  try {
    const result = await api(closingId ? "cash/close" : "cash/open", {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ amountCents: amount, sessionId: closingId, password })
    });
    if (!validCashSession(result.session) || !result.session)
      throw new Error("La respuesta de la caja no es válida.");
    await saveSetting("cash", result.session);
    cashSession = result.session;
    $("cash-amount").value = "";
    message(closingId ? "Caja cerrada." : "Caja abierta.");
  } catch (error) {
    message("No se confirmó el cambio de caja: " + error.message + " Actualiza antes de volver a intentar.");
  } finally {
    cashBusy = false;
    renderCash();
    await refreshCash(true);
  }
}

async function sync() {
  if (syncing || !db || !token) return;
  syncing = true;
  $("sync").disabled = true;
  $("status").textContent = "Sincronizando…";
  let issue = false;
  try {
    const pending = await renderPending();
    for (const sale of pending) {
      try {
        const route = sale.apiPath === "sales/v3" ? "sales/v3" : sale.apiPath === "sales/v2" ? "sales/v2" : "sales";
        await api(route, { method: "POST", headers: { "Content-Type": "application/json" }, body: sale.body });
        await write("pending", "delete", sale.id);
      } catch (error) {
        if (!error.status || error.status >= 500 || error.status === 401) throw error;
        sale.error = (sale.apiPath === "sales/v2" || sale.apiPath === "sales/v3") && error.status === 404
          ? "Actualiza y reinicia el servidor de la PC para enviar esta venta."
          : error.message;
        await write("pending", "put", sale);
        issue = true;
      }
    }
    await loadCatalog();
    const inventoryResult = await loadInventory();
    const cashResult = await refreshCash(false);
    try {
      const capability = await api("sales/v2");
      if (capability.version !== 2) throw new Error("Respuesta de cobro no válida.");
      paymentServerOutdated = false;
    } catch (error) {
      if (error.status !== 404) throw error;
      paymentServerOutdated = true;
    }
    const remaining = await renderPending();
    $("status").textContent = issue || remaining.length ? "Conectado: hay ventas pendientes de revisión" :
      paymentServerOutdated ? "Servidor desactualizado: compila y reinicia para sincronizar ventas" :
      !cashResult ? "Conectado: caja sin actualizar" :
      inventoryResult === false ? "Conectado: inventario sin actualizar" :
      inventoryResult === null ? "Conectado: inventario en proceso" : "Catálogo e inventario sincronizados";
    if (issue) message("Hay ventas pendientes de revisión. Consulta el detalle al final de la pantalla.");
  } catch (error) {
    if (error.status === 401) $("setup").hidden = false;
    $("status").textContent = "Sin sincronizar: " + error.message;
    message("No se pudo sincronizar: " + error.message + " Las ventas permanecen en la tablet.");
    try { await renderPending(); } catch (storageError) { message("Error de almacenamiento: " + storageError.message); }
  } finally {
    syncing = false;
    $("sync").disabled = false;
  }
}

async function saveSale() {
  if (saving || !cart.size) return;
  if (!cashSession || cashSession.closedAt) {
    paymentError("Abre la caja antes de cobrar.");
    return;
  }
  const amounts = totals();
  if (cart.size > 100 || amounts.total > 9999999999) {
    paymentError("La venta supera el límite permitido.");
    return;
  }
  const selected = document.querySelector('input[name="payment-method"]:checked');
  const paymentMethod = selected && selected.value;
  if (!["Efectivo", "Tarjeta", "Transferencia"].includes(paymentMethod)) {
    paymentError("Selecciona un método de pago.");
    return;
  }
  const received = paymentMethod === "Efectivo" ? cashCents($("cash-received").value) : amounts.total;
  if (received === null || received < amounts.total) {
    paymentError("Introduce un monto recibido válido que cubra el total.");
    $("cash-received").focus();
    return;
  }
  paymentError("");
  saving = true;
  renderCart();
  let saved = false;
  try {
    const sale = {
      id: crypto.randomUUID(),
      createdAt: new Date().toISOString(),
      cashSessionId: cashSession.id,
      paymentMethod,
      amountReceivedCents: received,
      items: Array.from(cart.values(), line => ({ productId: line.productId, quantity: line.quantity, priceCents: line.priceCents }))
    };
    const receipt = { ...sale, total: amounts.total, items: Array.from(cart.values(), line => ({ ...line })) };
    await savePendingSale({ id: sale.id, createdAt: sale.createdAt, total: amounts.total, body: JSON.stringify(sale), apiPath: "sales/v3", error: "" }, receipt);
    saved = true;
    cart.clear();
    $("payment-dialog").close();
    renderReceipt(receipt);
    message("Venta guardada en la tablet; pendiente de sincronización.");
    await renderPending();
    sync();
  } catch (error) {
    if (saved) message("Venta guardada, pero no se pudo actualizar la lista: " + error.message);
    else paymentError("No se guardó la venta: " + error.message);
  } finally {
    saving = false;
    renderCart();
  }
}

async function start() {
  if (location.protocol === "file:") {
    throw new Error("No abras el archivo directamente. Inicia el servidor de la PC y abre http://localhost:8765/MainSystem.html en esa PC.");
  }
  if (!window.isSecureContext || !("serviceWorker" in navigator) || !("indexedDB" in window)) {
    throw new Error("La aplicación necesita Chrome con HTTPS o localhost, almacenamiento y service worker habilitados.");
  }
  db = await openDatabase();
  db.onversionchange = () => { db.close(); message("Cierra y vuelve a abrir la aplicación para actualizarla."); };
  await navigator.serviceWorker.register("./service-worker.js");
  await navigator.serviceWorker.ready;
  if (navigator.storage && navigator.storage.persist && !(await navigator.storage.persist())) {
    $("pending-message").textContent += " Chrome no garantizó almacenamiento persistente; no borres los datos del navegador.";
  }
  token = await setting("token") || "";
  products = await setting("products") || [];
  const cachedCash = await read("settings", "get", "cash");
  if (cachedCash && validCashSession(cachedCash.value)) {
    cashSession = cachedCash.value;
    cashLoaded = true;
  }
  renderReceipt(await setting("lastReceipt"));
  const cachedHistory = await setting("history");
  if (cachedHistory) {
    historySales = cachedHistory.sales;
    historyHasMore = cachedHistory.hasMore;
    historyDownloadedAt = cachedHistory.downloadedAt;
    $("history-status").textContent = "Último historial descargado: " +
      new Date(historyDownloadedAt).toLocaleString("es-DO") + ". Las ventas pendientes aparecen en Ventas.";
  }
  const cachedInventory = await setting("inventory");
  if (cachedInventory && validInventoryItems(cachedInventory.items) &&
      typeof cachedInventory.downloadedAt === "string" && Number.isFinite(Date.parse(cachedInventory.downloadedAt))) {
    inventory = cachedInventory.items;
    inventoryDownloadedAt = cachedInventory.downloadedAt;
    $("inventory-status").textContent = "Último inventario descargado: " +
      new Date(inventoryDownloadedAt).toLocaleString("es-DO") + ".";
  } else if (cachedInventory) {
    $("inventory-status").textContent = "La copia guardada no es compatible. Conecta la tablet para actualizar el inventario.";
    message("Conecta la tablet para actualizar el inventario descargado.");
  }
  $("setup").hidden = !!token;
  renderProducts();
  renderCart();
  renderHistory();
  renderInventory();
  renderCash();
  await renderPending();
  $("status").textContent = token ? "Sin sincronizar" : "Autoriza la tablet para comenzar";
  if (token) sync();
}

$("setup-form").addEventListener("submit", async event => {
  event.preventDefault();
  try {
    token = $("token").value;
    await saveSetting("token", token);
    $("token").value = "";
    $("setup").hidden = true;
    await sync();
  } catch (error) { message("No se pudo autorizar la tablet: " + error.message); }
});
$("search").addEventListener("input", renderProducts);
$("sync").addEventListener("click", () => {
  if (!token) {
    $("setup").hidden = false;
    message("Autoriza la tablet con la clave del servidor de la PC para sincronizar.");
    return;
  }
  sync();
});
$("save-sale").addEventListener("click", openPayment);
$("payment-form").addEventListener("submit", event => { event.preventDefault(); saveSale(); });
$("cancel-payment").addEventListener("click", () => { if (!saving) $("payment-dialog").close(); });
$("payment-dialog").addEventListener("cancel", event => { if (saving) event.preventDefault(); });
$("payment-methods").addEventListener("change", () => { paymentError(""); renderPayment(); });
$("cash-received").addEventListener("input", () => { paymentError(""); renderPayment(); });
$("print-receipt").addEventListener("click", () => window.print());
$("show-home").addEventListener("click", () => showSection("home"));
document.querySelectorAll(".home-card[data-section]").forEach(button => {
  button.addEventListener("click", () => showSection(button.dataset.section));
});
$("show-sales").addEventListener("click", () => showSection("sales"));
$("show-history").addEventListener("click", () => showSection("history"));
$("show-inventory").addEventListener("click", () => showSection("inventory"));
$("show-recipes").addEventListener("click", () => showSection("recipes"));
$("show-cash").addEventListener("click", () => showSection("cash"));
$("refresh-cash").addEventListener("click", () => refreshCash(true));
$("cash-form").addEventListener("submit", changeCash);
$("new-dish").addEventListener("click", openDishForm);
$("cancel-dish").addEventListener("click", closeDishForm);
$("refresh-recipes").addEventListener("click", loadRecipes);
$("recipes-search").addEventListener("input", renderRecipes);
$("dish-ingredient").addEventListener("change", updateIngredientHint);
$("dish-ingredient-search").addEventListener("input", fillIngredientOptions);
$("clear-inventory-search").addEventListener("click", () => {
  $("inventory-search").value = "";
  renderInventory();
  $("inventory-search").focus();
});
$("add-ingredient").addEventListener("click", addDishIngredient);
$("dish-quantity").addEventListener("keydown", event => {
  if (event.key === "Enter") {
    event.preventDefault();
    addDishIngredient();
  }
});
$("dish-form").addEventListener("submit", saveDish);
$("dish-image").addEventListener("change", () => chooseImage($("dish-image"), $("dish-image-preview"), data => {
  dishImage = data;
  $("dish-image-clear").hidden = !data;
}));
$("dish-image-clear").addEventListener("click", resetDishImage);
$("image-file").addEventListener("change", () => chooseImage($("image-file"), $("image-new-preview"), data => { newDishImage = data; }));
$("image-form").addEventListener("submit", saveDishImage);
$("remove-image").addEventListener("click", removeDishImage);
$("cancel-image").addEventListener("click", closeImageForm);
$("refresh-history").addEventListener("click", () => loadHistory(false));
$("history-more").addEventListener("click", () => loadHistory(true));
$("inventory-search").addEventListener("input", renderInventory);
$("cancel-inventory").addEventListener("click", closeInventoryEdit);
$("refresh-inventory").addEventListener("click", loadInventory);
$("inventory-form").addEventListener("submit", saveInventory);
window.addEventListener("online", sync);
setInterval(sync, 30000);
start().catch(error => {
  $("status").textContent = "No se pudo iniciar: " + error.message;
  message("No se pudo iniciar: " + error.message);
});
