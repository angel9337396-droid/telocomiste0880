using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

namespace TabletServer
{
    public sealed class SaleLine
    {
        public int productId { get; set; }
        public int quantity { get; set; }
        public long priceCents { get; set; }
    }

    public sealed class Sale
    {
        public string id { get; set; }
        public string createdAt { get; set; }
        public List<SaleLine> items { get; set; }
        public string paymentMethod { get; set; }
        public long? amountReceivedCents { get; set; }
        public int? cashSessionId { get; set; }
    }

    public sealed class CashAction
    {
        public string password { get; set; }
        public long? amountCents { get; set; }
        public int? sessionId { get; set; }
    }

    public sealed class InventoryEdit
    {
        public int id { get; set; }
        public string password { get; set; }
        public string name { get; set; }
        public string category { get; set; }
        public string expectedName { get; set; }
        public string expectedCategory { get; set; }
        public string expectedUnit { get; set; }
        public string expectedPurchaseUnit { get; set; }
        public decimal expectedConversionFactor { get; set; }
        public decimal quantity { get; set; }
        public decimal expectedQuantity { get; set; }
        public decimal cost { get; set; }
        public decimal expectedCost { get; set; }
        public decimal minimumStock { get; set; }
        public decimal expectedMinimumStock { get; set; }
    }

    public sealed class RecipeIngredient
    {
        public int id { get; set; }
        public decimal quantity { get; set; }
    }

    public sealed class NewDish
    {
        public string password { get; set; }
        public string name { get; set; }
        public string category { get; set; }
        public long priceCents { get; set; }
        public List<RecipeIngredient> ingredients { get; set; }
        public string image { get; set; }
    }

    public sealed class DishImage
    {
        public string password { get; set; }
        public int id { get; set; }
        public string image { get; set; }
        public bool remove { get; set; }
    }

    internal static class Program
    {
        private static readonly string ConnectionString = Environment.GetEnvironmentVariable("RESTAURANT_DB_CONNECTION");
        private static readonly string Token = Environment.GetEnvironmentVariable("RESTAURANT_TABLET_TOKEN");
        private static readonly string AdminPassword = Environment.GetEnvironmentVariable("RESTAURANT_TABLET_ADMIN_PASSWORD");
        private static readonly object AdminLock = new object();
        private static int failedAdminAttempts;
        private static DateTime adminLockedUntil;
        private static readonly string Root = Path.GetFullPath(Environment.GetEnvironmentVariable("RESTAURANT_TABLET_FILES") ?? AppDomain.CurrentDomain.BaseDirectory);
        private static readonly int Port = ReadPort();
        private static readonly string ImageRoot = Path.GetFullPath(Environment.GetEnvironmentVariable("RESTAURANT_TABLET_IMAGES") ?? Path.Combine(Root, "product-images"));
        private const int MaxImageBytes = 1048576;
        private const int MaxImageRequestBytes = 1572864;
        private const int MinimumSecretLength = 8;

        private static int ReadPort()
        {
            int port;
            return int.TryParse(Environment.GetEnvironmentVariable("RESTAURANT_TABLET_PORT"), out port) && port > 1023 && port < 65536 ? port : 8765;
        }

        private static void Main()
        {
            if (string.IsNullOrWhiteSpace(ConnectionString) || string.IsNullOrWhiteSpace(Token) || Token.Length < MinimumSecretLength)
            {
                Console.Error.WriteLine("Configure RESTAURANT_DB_CONNECTION y RESTAURANT_TABLET_TOKEN (al menos " + MinimumSecretLength + " caracteres).");
                Environment.ExitCode = 1;
                return;
            }

            using (HttpListener listener = new HttpListener())
            {
                listener.Prefixes.Add("http://localhost:" + Port + "/");
                listener.Start();
                Console.WriteLine("Servidor local iniciado en http://localhost:" + Port + "/");
                while (true)
                {
                    HttpListenerContext context = listener.GetContext();
                    ThreadPool.QueueUserWorkItem(_ => Handle(context));
                }
            }
        }

        private static void Handle(HttpListenerContext context)
        {
            try
            {
                HttpListenerRequest request = context.Request;
                string path = request.Url.AbsolutePath;
                if (path.StartsWith("/api/", StringComparison.Ordinal))
                {
                    context.Response.Headers["Cache-Control"] = "no-store";
                    if (!Authorized(request.Headers["Authorization"]))
                    {
                        Reply(context, 401, new { error = "Dispositivo no autorizado." });
                        return;
                    }
                    if (path == "/api/catalog" && request.HttpMethod == "GET")
                    {
                        Reply(context, 200, new { products = GetProducts() });
                        return;
                    }
                    if (path == "/api/history" && request.HttpMethod == "GET")
                    {
                        int before;
                        string value = request.QueryString["before"];
                        if (value != null && (!int.TryParse(value, out before) || before <= 0))
                            throw new ArgumentException("Página de historial inválida.");
                        Reply(context, 200, GetHistory(value == null ? (int?)null : int.Parse(value)));
                        return;
                    }
                    if (path == "/api/inventory" && request.HttpMethod == "GET")
                    {
                        Reply(context, 200, new { items = GetInventory() });
                        return;
                    }
                    if (path == "/api/cash" && request.HttpMethod == "GET")
                    {
                        Reply(context, 200, GetCash());
                        return;
                    }
                    if (path == "/api/cash/history" && request.HttpMethod == "GET")
                    {
                        Reply(context, 200, GetCashHistory());
                        return;
                    }
                    if ((path == "/api/cash/open" || path == "/api/cash/close") && request.HttpMethod == "POST")
                    {
                        if (string.IsNullOrEmpty(AdminPassword) || AdminPassword.Length < MinimumSecretLength)
                        {
                            Reply(context, 503, new { error = "La contraseña de administración no está configurada." });
                            return;
                        }
                        CashAction action = Serializer().Deserialize<CashAction>(Encoding.UTF8.GetString(ReadBody(request)));
                        if (!AuthorizeAdmin(action == null ? null : action.password))
                        {
                            Reply(context, 403, new { error = "Contraseña incorrecta o temporalmente bloqueada." });
                            return;
                        }
                        ChangeCash(action, path == "/api/cash/open");
                        Reply(context, 200, GetCash());
                        return;
                    }
                    if (path == "/api/inventory" && request.HttpMethod == "POST")
                    {
                        if (string.IsNullOrEmpty(AdminPassword) || AdminPassword.Length < MinimumSecretLength)
                        {
                            Reply(context, 503, new { error = "La contraseña de administración de la tablet no está configurada." });
                            return;
                        }
                        InventoryEdit edit = Serializer().Deserialize<InventoryEdit>(Encoding.UTF8.GetString(ReadBody(request)));
                        if (!AuthorizeAdmin(edit == null ? null : edit.password))
                        {
                            Reply(context, 403, new { error = "Contraseña incorrecta o temporalmente bloqueada." });
                            return;
                        }
                        UpdateInventory(edit);
                        Reply(context, 200, new { updated = true });
                        return;
                    }
                    if (path == "/api/recipes" && request.HttpMethod == "GET")
                    {
                        Reply(context, 200, new { dishes = GetRecipes() });
                        return;
                    }
                    if (path == "/api/recipes" && request.HttpMethod == "POST")
                    {
                        if (string.IsNullOrEmpty(AdminPassword) || AdminPassword.Length < MinimumSecretLength)
                        {
                            Reply(context, 503, new { error = "La contraseña de administración de la tablet no está configurada." });
                            return;
                        }
                        NewDish dish = Serializer().Deserialize<NewDish>(Encoding.UTF8.GetString(ReadBody(request, MaxImageRequestBytes)));
                        if (!AuthorizeAdmin(dish == null ? null : dish.password))
                        {
                            Reply(context, 403, new { error = "Contraseña incorrecta o temporalmente bloqueada." });
                            return;
                        }
                        bool imageSaved;
                        int productId = SaveDish(dish, out imageSaved);
                        Reply(context, 200, new { productId = productId, imageSaved = imageSaved });
                        return;
                    }
                    if (path == "/api/recipes/image" && request.HttpMethod == "POST")
                    {
                        if (string.IsNullOrEmpty(AdminPassword) || AdminPassword.Length < MinimumSecretLength)
                        {
                            Reply(context, 503, new { error = "La contraseña de administración de la tablet no está configurada." });
                            return;
                        }
                        DishImage update = Serializer().Deserialize<DishImage>(Encoding.UTF8.GetString(ReadBody(request, MaxImageRequestBytes)));
                        if (!AuthorizeAdmin(update == null ? null : update.password))
                        {
                            Reply(context, 403, new { error = "Contraseña incorrecta o temporalmente bloqueada." });
                            return;
                        }
                        SetDishImage(update);
                        Reply(context, 200, new { updated = true });
                        return;
                    }
                    if (path == "/api/sales" && request.HttpMethod == "POST")
                    {
                        byte[] body = ReadBody(request);
                        Sale sale = Serializer().Deserialize<Sale>(Encoding.UTF8.GetString(body));
                        int orderId = SaveSale(sale, Hash(body), false);
                        Reply(context, 200, new { orderId = orderId });
                        return;
                    }
                    if (path == "/api/sales/v2" && request.HttpMethod == "GET")
                    {
                        Reply(context, 200, new { version = 2 });
                        return;
                    }
                    if (path == "/api/sales/v2" && request.HttpMethod == "POST")
                    {
                        byte[] body = ReadBody(request);
                        Sale sale = Serializer().Deserialize<Sale>(Encoding.UTF8.GetString(body));
                        int orderId = SaveSale(sale, Hash(body), true);
                        Reply(context, 200, new { orderId = orderId });
                        return;
                    }
                    if (path == "/api/sales/v3" && request.HttpMethod == "POST")
                    {
                        byte[] body = ReadBody(request);
                        Sale sale = Serializer().Deserialize<Sale>(Encoding.UTF8.GetString(body));
                        if (sale == null || !sale.cashSessionId.HasValue || sale.cashSessionId.Value <= 0)
                            throw new ArgumentException("La venta necesita un turno de caja.");
                        int orderId = SaveSale(sale, Hash(body), true);
                        Reply(context, 200, new { orderId = orderId });
                        return;
                    }
                    Reply(context, 404, new { error = "Ruta no encontrada." });
                    return;
                }

                if (request.HttpMethod != "GET")
                {
                    Reply(context, 405, new { error = "Método no permitido." });
                    return;
                }
                Match productImage = Regex.Match(path, @"^/product-images/(\d{1,9})\.jpg$");
                if (productImage.Success)
                {
                    string imageFile = ImagePath(int.Parse(productImage.Groups[1].Value, CultureInfo.InvariantCulture));
                    if (!File.Exists(imageFile))
                    {
                        Reply(context, 404, new { error = "Imagen no encontrada." });
                        return;
                    }
                    byte[] imageContent = File.ReadAllBytes(imageFile);
                    context.Response.ContentType = "image/jpeg";
                    context.Response.Headers["Cache-Control"] = "no-cache";
                    context.Response.Headers["X-Content-Type-Options"] = "nosniff";
                    context.Response.ContentLength64 = imageContent.Length;
                    context.Response.OutputStream.Write(imageContent, 0, imageContent.Length);
                    return;
                }
                string file;
                string type;
                switch (path)
                {
                    case "/":
                    case "/MainSystem.html": file = "MainSystem.html"; type = "text/html"; break;
                    case "/tablet.js": file = "tablet.js"; type = "application/javascript"; break;
                    case "/tablet.css": file = "tablet.css"; type = "text/css"; break;
                    case "/service-worker.js": file = "service-worker.js"; type = "application/javascript"; break;
                    case "/manifest.json": file = "manifest.json"; type = "application/manifest+json"; break;
                    case "/logo.jpg": file = "logo.jpg"; type = "image/jpeg"; break;
                    case "/icon-192.png": file = "icon-192.png"; type = "image/png"; break;
                    case "/icon-512.png": file = "icon-512.png"; type = "image/png"; break;
                    default: Reply(context, 404, new { error = "Ruta no encontrada." }); return;
                }
                byte[] content = File.ReadAllBytes(Path.Combine(Root, file));
                context.Response.ContentType = type.StartsWith("image/", StringComparison.Ordinal) ? type : type + "; charset=utf-8";
                context.Response.Headers["Cache-Control"] = "no-cache";
                context.Response.ContentLength64 = content.Length;
                context.Response.OutputStream.Write(content, 0, content.Length);
            }
            catch (ArgumentException ex)
            {
                ReplyError(context, 400, ex.Message);
            }
            catch (InvalidOperationException ex)
            {
                ReplyError(context, 409, ex.Message);
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine(DateTime.Now.ToString("s") + " " + ex);
                ReplyError(context, 500, "Error del servidor. Consulta el registro de la PC.");
            }
            finally
            {
                context.Response.Close();
            }
        }

        private static bool Authorized(string authorization)
        {
            if (authorization == null || !authorization.StartsWith("Bearer ", StringComparison.Ordinal))
                return false;
            byte[] expected = Hash(Encoding.UTF8.GetBytes(Token));
            byte[] supplied = Hash(Encoding.UTF8.GetBytes(authorization.Substring(7)));
            int difference = 0;
            for (int i = 0; i < expected.Length; i++) difference |= expected[i] ^ supplied[i];
            return difference == 0;
        }

        private static bool AuthorizeAdmin(string password)
        {
            lock (AdminLock)
            {
                if (DateTime.UtcNow < adminLockedUntil) return false;
                byte[] expected = Hash(Encoding.UTF8.GetBytes(AdminPassword));
                byte[] supplied = Hash(Encoding.UTF8.GetBytes(password ?? ""));
                int difference = 0;
                for (int i = 0; i < expected.Length; i++) difference |= expected[i] ^ supplied[i];
                if (difference == 0)
                {
                    failedAdminAttempts = 0;
                    return true;
                }
                if (++failedAdminAttempts >= 5)
                {
                    adminLockedUntil = DateTime.UtcNow.AddMinutes(1);
                    failedAdminAttempts = 0;
                }
                return false;
            }
        }

        private static byte[] Hash(byte[] value)
        {
            using (SHA256 sha = SHA256.Create()) return sha.ComputeHash(value);
        }

        private static byte[] ReadBody(HttpListenerRequest request, int limit = 65536)
        {
            if (request.ContentLength64 > limit) throw new ArgumentException("Solicitud demasiado grande.");
            using (MemoryStream buffer = new MemoryStream())
            {
                byte[] chunk = new byte[4096];
                int count;
                while ((count = request.InputStream.Read(chunk, 0, chunk.Length)) > 0)
                {
                    if (buffer.Length + count > limit) throw new ArgumentException("Solicitud demasiado grande.");
                    buffer.Write(chunk, 0, count);
                }
                return buffer.ToArray();
            }
        }

        private static void Reply(HttpListenerContext context, int status, object payload)
        {
            byte[] bytes = Encoding.UTF8.GetBytes(Serializer().Serialize(payload));
            context.Response.StatusCode = status;
            context.Response.ContentType = "application/json; charset=utf-8";
            context.Response.ContentLength64 = bytes.Length;
            context.Response.OutputStream.Write(bytes, 0, bytes.Length);
        }

        private static void ReplyError(HttpListenerContext context, int status, string message)
        {
            try { Reply(context, status, new { error = message }); }
            catch (IOException ex) { Console.Error.WriteLine("No se pudo responder: " + ex.Message); }
            catch (HttpListenerException ex) { Console.Error.WriteLine("No se pudo responder: " + ex.Message); }
            catch (ObjectDisposedException ex) { Console.Error.WriteLine("No se pudo responder: " + ex.Message); }
            catch (InvalidOperationException ex) { Console.Error.WriteLine("No se pudo responder: " + ex.Message); }
        }

        private static JavaScriptSerializer Serializer()
        {
            return new JavaScriptSerializer { MaxJsonLength = 4194304 };
        }

        private static object GetRecipes()
        {
            List<object> dishes = new List<object>();
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            using (SqlCommand command = new SqlCommand(@"SELECT p.id, p.name, ISNULL(p.category, ''), p.price,
                    CONVERT(bit, CASE WHEN EXISTS (SELECT 1 FROM dbo.product_combo_items c WHERE c.combo_product_id = p.id) THEN 1 ELSE 0 END),
                    i.name, r.quantity_used, ISNULL(i.consumption_unit, 'unidad')
                FROM dbo.products p
                LEFT JOIN dbo.recipes r ON r.product_id = p.id
                LEFT JOIN dbo.items i ON i.id = r.inventory_id
                WHERE p.active = 1
                ORDER BY ISNULL(p.category, ''), p.name, p.id, i.name", connection))
            {
                connection.Open();
                using (SqlDataReader reader = command.ExecuteReader())
                {
                    int currentId = 0;
                    List<object> ingredients = null;
                    while (reader.Read())
                    {
                        int id = reader.GetInt32(0);
                        if (id != currentId)
                        {
                            currentId = id;
                            ingredients = new List<object>();
                            dishes.Add(new
                            {
                                id = id,
                                name = reader.GetString(1),
                                category = reader.GetString(2),
                                priceCents = decimal.ToInt64(reader.GetDecimal(3) * 100),
                                isCombo = reader.GetBoolean(4),
                                image = ImageUrl(id),
                                ingredients = ingredients
                            });
                        }
                        if (!reader.IsDBNull(5))
                            ingredients.Add(new { name = reader.GetString(5), quantity = reader.GetDecimal(6), unit = reader.GetString(7) });
                    }
                }
            }
            return dishes;
        }

        private static int SaveDish(NewDish dish, out bool imageSaved)
        {
            imageSaved = false;
            if (dish == null || string.IsNullOrWhiteSpace(dish.name) || dish.name.Trim().Length > 150 ||
                string.IsNullOrWhiteSpace(dish.category) || dish.category.Trim().Length > 80 ||
                dish.priceCents < 1 || dish.priceCents > 100000000 ||
                dish.ingredients == null || dish.ingredients.Count == 0 || dish.ingredients.Count > 50)
                throw new ArgumentException("El nombre, la sección, el precio o los ingredientes del plato no son válidos.");
            byte[] image = string.IsNullOrEmpty(dish.image) ? null : DecodeImage(dish.image);
            HashSet<int> ingredientIds = new HashSet<int>();
            foreach (RecipeIngredient ingredient in dish.ingredients)
            {
                if (ingredient == null || ingredient.id <= 0 || !ingredientIds.Add(ingredient.id) ||
                    ingredient.quantity <= 0 || ingredient.quantity > 1000000m || decimal.Round(ingredient.quantity, 4) != ingredient.quantity)
                    throw new ArgumentException("Cada ingrediente debe ser distinto y tener una cantidad positiva de hasta 4 decimales.");
            }

            using (SqlConnection connection = new SqlConnection(ConnectionString))
            {
                connection.Open();
                using (SqlTransaction transaction = connection.BeginTransaction(IsolationLevel.Serializable))
                {
                    using (SqlCommand command = new SqlCommand("SELECT COUNT(*) FROM dbo.products WITH (UPDLOCK, HOLDLOCK) WHERE active = 1 AND LOWER(name) = LOWER(@name)", connection, transaction))
                    {
                        command.Parameters.Add("@name", SqlDbType.VarChar, 150).Value = dish.name.Trim();
                        if (Convert.ToInt32(command.ExecuteScalar()) > 0)
                            throw new InvalidOperationException("Ya existe un plato con ese nombre en el menú.");
                    }
                    foreach (RecipeIngredient ingredient in dish.ingredients)
                    {
                        using (SqlCommand command = new SqlCommand("SELECT COUNT(*) FROM dbo.items WITH (HOLDLOCK) WHERE id = @id", connection, transaction))
                        {
                            command.Parameters.Add("@id", SqlDbType.Int).Value = ingredient.id;
                            if (Convert.ToInt32(command.ExecuteScalar()) != 1)
                                throw new InvalidOperationException("Un ingrediente ya no existe en el inventario. Actualiza el inventario y vuelve a intentarlo.");
                        }
                    }
                    int productId;
                    using (SqlCommand command = new SqlCommand("INSERT INTO dbo.products (name, category, price, active) OUTPUT INSERTED.id VALUES (@name, @category, @price, 1)", connection, transaction))
                    {
                        command.Parameters.Add("@name", SqlDbType.VarChar, 150).Value = dish.name.Trim();
                        command.Parameters.Add("@category", SqlDbType.VarChar, 80).Value = dish.category.Trim();
                        command.Parameters.Add("@price", SqlDbType.Decimal).Value = dish.priceCents / 100m;
                        productId = Convert.ToInt32(command.ExecuteScalar());
                    }
                    foreach (RecipeIngredient ingredient in dish.ingredients)
                    {
                        using (SqlCommand command = new SqlCommand("INSERT INTO dbo.recipes (product_id, inventory_id, quantity_used) VALUES (@product, @inventory, @quantity)", connection, transaction))
                        {
                            command.Parameters.Add("@product", SqlDbType.Int).Value = productId;
                            command.Parameters.Add("@inventory", SqlDbType.Int).Value = ingredient.id;
                            command.Parameters.Add("@quantity", SqlDbType.Decimal).Value = ingredient.quantity;
                            command.ExecuteNonQuery();
                        }
                    }
                    transaction.Commit();
                    try
                    {
                        if (image == null) DeleteImage(productId);
                        else SaveImage(productId, image);
                        imageSaved = image != null;
                    }
                    catch (IOException ex) { Console.Error.WriteLine("No se pudo guardar la imagen del plato " + productId + ": " + ex.Message); }
                    catch (UnauthorizedAccessException ex) { Console.Error.WriteLine("No se pudo guardar la imagen del plato " + productId + ": " + ex.Message); }
                    return productId;
                }
            }
        }

        private static string ImagePath(int productId)
        {
            return Path.Combine(ImageRoot, "product-" + productId.ToString(CultureInfo.InvariantCulture) + ".jpg");
        }

        private static string ImageUrl(int productId)
        {
            string path = ImagePath(productId);
            return File.Exists(path)
                ? "product-images/" + productId.ToString(CultureInfo.InvariantCulture) + ".jpg?v=" + File.GetLastWriteTimeUtc(path).Ticks.ToString(CultureInfo.InvariantCulture)
                : null;
        }

        private static byte[] DecodeImage(string base64)
        {
            byte[] bytes;
            try { bytes = Convert.FromBase64String(base64 ?? ""); }
            catch (FormatException) { throw new ArgumentException("La imagen no es válida."); }
            if (bytes.Length < 4 || bytes.Length > MaxImageBytes || bytes[0] != 0xFF || bytes[1] != 0xD8 || bytes[2] != 0xFF)
                throw new ArgumentException("La imagen debe ser un JPEG de hasta 1 MB.");
            return bytes;
        }

        private static void SaveImage(int productId, byte[] bytes)
        {
            Directory.CreateDirectory(ImageRoot);
            string path = ImagePath(productId);
            string temp = path + ".tmp";
            File.WriteAllBytes(temp, bytes);
            if (File.Exists(path)) File.Replace(temp, path, null);
            else File.Move(temp, path);
        }

        private static void DeleteImage(int productId)
        {
            string path = ImagePath(productId);
            if (File.Exists(path)) File.Delete(path);
        }

        private static void SetDishImage(DishImage update)
        {
            if (update == null || update.id <= 0 || (!update.remove && string.IsNullOrEmpty(update.image)))
                throw new ArgumentException("Indica el plato y la imagen que quieres guardar o quitar.");
            byte[] bytes = update.remove ? null : DecodeImage(update.image);
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            using (SqlCommand command = new SqlCommand("SELECT COUNT(*) FROM dbo.products WHERE id = @id AND active = 1", connection))
            {
                command.Parameters.Add("@id", SqlDbType.Int).Value = update.id;
                connection.Open();
                if (Convert.ToInt32(command.ExecuteScalar()) != 1)
                    throw new InvalidOperationException("El plato ya no está en el menú. Actualiza las recetas.");
            }
            if (bytes == null) DeleteImage(update.id);
            else SaveImage(update.id, bytes);
        }

        private static object GetProducts()
        {
            List<object> products = new List<object>();
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            using (SqlCommand command = new SqlCommand("SELECT id, name, category, price FROM dbo.products WHERE active = 1 ORDER BY name, id", connection))
            {
                connection.Open();
                using (SqlDataReader reader = command.ExecuteReader())
                {
                    while (reader.Read())
                    {
                        decimal price = reader.GetDecimal(3);
                        int id = reader.GetInt32(0);
                        products.Add(new
                        {
                            id = id,
                            name = reader.GetString(1),
                            category = reader.IsDBNull(2) ? "" : reader.GetString(2),
                            priceCents = decimal.ToInt64(price * 100),
                            image = ImageUrl(id)
                        });
                    }
                }
            }
            return products;
        }

        private static object GetHistory(int? before)
        {
            const int pageSize = 50;
            List<object> sales = new List<object>();
            bool hasMore = false;
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            using (SqlCommand command = new SqlCommand(@"SELECT TOP (51) id, order_id, created_at, total
                FROM dbo.sales WHERE (@before IS NULL OR id < @before) ORDER BY id DESC", connection))
            {
                command.Parameters.Add("@before", SqlDbType.Int).Value = (object)before ?? DBNull.Value;
                connection.Open();
                using (SqlDataReader reader = command.ExecuteReader())
                {
                    while (reader.Read())
                    {
                        if (sales.Count == pageSize)
                        {
                            hasMore = true;
                            break;
                        }
                        sales.Add(new
                        {
                            id = reader.GetInt32(0),
                            orderId = reader.IsDBNull(1) ? (int?)null : reader.GetInt32(1),
                            createdAt = reader.IsDBNull(2) ? null : reader.GetDateTime(2).ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture),
                            totalCents = decimal.ToInt64(reader.GetDecimal(3) * 100)
                        });
                    }
                }
            }
            return new { sales = sales, hasMore = hasMore };
        }

        private static object GetInventory()
        {
            List<object> items = new List<object>();
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            using (SqlCommand command = new SqlCommand(@"SELECT i.id, i.name, i.category, CONVERT(decimal(18,4), i.quantity),
                i.consumption_unit, i.cost, i.minimum_stock, i.purchase_unit, i.conversion_factor,
                CONVERT(int, CASE WHEN c.system_type_id IN (48, 52, 56, 127) THEN 0
                    WHEN c.system_type_id IN (106, 108) THEN CASE WHEN c.scale < 4 THEN c.scale ELSE 4 END
                    ELSE -1 END)
                FROM dbo.items i CROSS JOIN sys.columns c
                WHERE c.object_id = OBJECT_ID('dbo.items') AND c.name = 'quantity' ORDER BY i.id DESC", connection))
            {
                connection.Open();
                using (SqlDataReader reader = command.ExecuteReader())
                {
                    while (reader.Read())
                    {
                        items.Add(new
                        {
                            id = reader.GetInt32(0),
                            name = reader.GetString(1),
                            category = reader.IsDBNull(2) ? "" : reader.GetString(2),
                            quantity = reader.GetDecimal(3),
                            unit = reader.IsDBNull(4) ? "unidad" : reader.GetString(4),
                            cost = reader.GetDecimal(5),
                            minimumStock = reader.GetDecimal(6),
                            purchaseUnit = reader.IsDBNull(7) ? "unidad" : reader.GetString(7),
                            conversionFactor = reader.GetDecimal(8),
                            quantityScale = reader.GetInt32(9)
                        });
                    }
                }
            }
            return items;
        }

        private static void UpdateInventory(InventoryEdit edit)
        {
            if (edit == null || edit.id <= 0 || string.IsNullOrWhiteSpace(edit.name) ||
                edit.name.Trim().Length > 100 || edit.category == null || edit.category.Trim().Length > 50 ||
                edit.quantity < 0 || edit.quantity > 1000000000m ||
                edit.minimumStock < 0 || edit.minimumStock > 1000000000m ||
                edit.cost < 0 || edit.cost > 1000000000m ||
                decimal.Round(edit.quantity, 4) != edit.quantity ||
                decimal.Round(edit.minimumStock, 4) != edit.minimumStock ||
                decimal.Round(edit.cost, 2) != edit.cost)
                throw new ArgumentException("Los datos del inventario no son válidos.");

            using (SqlConnection connection = new SqlConnection(ConnectionString))
            {
                connection.Open();
                using (SqlTransaction transaction = connection.BeginTransaction(IsolationLevel.Serializable))
                {
                    decimal previous;
                    string unit;
                    using (SqlCommand command = new SqlCommand(@"SELECT CONVERT(decimal(18,4), i.quantity), ISNULL(i.consumption_unit, 'unidad'),
                        i.name, ISNULL(i.category, ''), i.cost, i.minimum_stock, ISNULL(i.purchase_unit, 'unidad'), i.conversion_factor,
                        CONVERT(int, CASE WHEN c.system_type_id IN (48, 52, 56, 127) THEN 0
                            WHEN c.system_type_id IN (106, 108) THEN CASE WHEN c.scale < 4 THEN c.scale ELSE 4 END
                            ELSE -1 END)
                        FROM dbo.items i WITH (UPDLOCK) CROSS JOIN sys.columns c
                        WHERE i.id = @id AND c.object_id = OBJECT_ID('dbo.items') AND c.name = 'quantity'", connection, transaction))
                    {
                        command.Parameters.Add("@id", SqlDbType.Int).Value = edit.id;
                        using (SqlDataReader reader = command.ExecuteReader())
                        {
                            if (!reader.Read()) throw new InvalidOperationException("El ingrediente ya no existe.");
                            previous = reader.GetDecimal(0);
                            unit = reader.GetString(1);
                            int quantityScale = reader.GetInt32(8);
                            if (quantityScale < 0 || decimal.Round(edit.quantity, quantityScale) != edit.quantity)
                                throw new InvalidOperationException(quantityScale < 0
                                    ? "El tipo de cantidad de esta base no admite edición desde la tablet."
                                    : "La cantidad tiene más decimales de los que permite la base de datos de la PC.");
                            if (previous != edit.expectedQuantity ||
                                reader.GetString(2) != edit.expectedName ||
                                reader.GetString(3) != edit.expectedCategory ||
                                reader.GetDecimal(4) != edit.expectedCost ||
                                reader.GetDecimal(5) != edit.expectedMinimumStock ||
                                unit != edit.expectedUnit ||
                                reader.GetString(6) != edit.expectedPurchaseUnit ||
                                reader.GetDecimal(7) != edit.expectedConversionFactor)
                                throw new InvalidOperationException("El ingrediente cambió desde que abriste el formulario. Actualiza el inventario antes de guardar.");
                        }
                    }
                    using (SqlCommand command = new SqlCommand(@"UPDATE dbo.items SET name=@name, category=@category,
                        quantity=@quantity, cost=@cost, minimum_stock=@minimum WHERE id=@id;
                        IF @quantity <> @previous
                            INSERT dbo.inventory_movements (inventory_id, order_id, user_id, quantity, unit, movement_type, reason)
                            VALUES (@id, NULL, NULL, @quantity - @previous, @unit, 'ADJUSTMENT', 'Ajuste desde tablet');", connection, transaction))
                    {
                        command.Parameters.Add("@id", SqlDbType.Int).Value = edit.id;
                        command.Parameters.Add("@name", SqlDbType.VarChar, 100).Value = edit.name.Trim();
                        command.Parameters.Add("@category", SqlDbType.VarChar, 50).Value = edit.category.Trim();
                        command.Parameters.Add("@unit", SqlDbType.VarChar, 30).Value = unit;
                        command.Parameters.Add("@quantity", SqlDbType.Decimal).Value = edit.quantity;
                        command.Parameters.Add("@previous", SqlDbType.Decimal).Value = previous;
                        command.Parameters.Add("@cost", SqlDbType.Decimal).Value = edit.cost;
                        command.Parameters.Add("@minimum", SqlDbType.Decimal).Value = edit.minimumStock;
                        command.ExecuteNonQuery();
                    }
                    transaction.Commit();
                }
            }
        }

        private static void LockCash(SqlConnection connection, SqlTransaction transaction)
        {
            using (SqlCommand command = new SqlCommand("DECLARE @r int; EXEC @r = sp_getapplock @Resource='tablet-cash-session', @LockMode='Exclusive', @LockOwner='Transaction', @LockTimeout=10000; SELECT @r;", connection, transaction))
                if (Convert.ToInt32(command.ExecuteScalar()) < 0)
                    throw new InvalidOperationException("No se pudo bloquear la caja; vuelve a intentar.");
        }

        private static decimal CashTotal(SqlConnection connection, SqlTransaction transaction, int sessionId, DateTime opened, DateTime? closed)
        {
            using (SqlCommand command = new SqlCommand(@"SELECT ISNULL(SUM(p.total_amount), 0)
                FROM dbo.payments p LEFT JOIN dbo.tablet_sales ts ON ts.order_id=p.order_id
                WHERE ISNULL(p.payment_method, p.method)='Efectivo'
                  AND (ts.cash_session_id=@id OR (ts.cash_session_id IS NULL
                       AND p.time >= @opened AND (@closed IS NULL OR p.time < @closed)))", connection, transaction))
            {
                command.Parameters.AddWithValue("@id", sessionId);
                command.Parameters.AddWithValue("@opened", opened);
                command.Parameters.Add("@closed", SqlDbType.DateTime).Value = closed.HasValue ? (object)closed.Value : DBNull.Value;
                return Convert.ToDecimal(command.ExecuteScalar());
            }
        }

        private static object GetCash()
        {
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            {
                connection.Open();
                using (SqlTransaction transaction = connection.BeginTransaction(IsolationLevel.Serializable))
                {
                    int id;
                    DateTime opened;
                    decimal opening;
                    DateTime? closed;
                    decimal? counted;
                    decimal? recordedExpected;
                    using (SqlCommand command = new SqlCommand(@"SELECT TOP (1) id, opened_at, opening_amount, closed_at, counted_amount, expected_amount
                        FROM dbo.cash_sessions ORDER BY CASE WHEN closed_at IS NULL THEN 0 ELSE 1 END, id DESC", connection, transaction))
                    using (SqlDataReader reader = command.ExecuteReader())
                    {
                        if (!reader.Read()) return new { session = (object)null };
                        id = reader.GetInt32(0);
                        opened = reader.GetDateTime(1);
                        opening = reader.GetDecimal(2);
                        closed = reader.IsDBNull(3) ? (DateTime?)null : reader.GetDateTime(3);
                        counted = reader.IsDBNull(4) ? (decimal?)null : reader.GetDecimal(4);
                        recordedExpected = reader.IsDBNull(5) ? (decimal?)null : reader.GetDecimal(5);
                    }
                    decimal cash = CashTotal(connection, transaction, id, opened, closed);
                    decimal expected = closed.HasValue && recordedExpected.HasValue ? recordedExpected.Value : opening + cash;
                    if (closed.HasValue && recordedExpected.HasValue) cash = expected - opening;
                    return new { session = new {
                        id = id, openedAt = opened.ToString("s"), closedAt = closed.HasValue ? closed.Value.ToString("s") : null,
                        openingCents = decimal.ToInt64(opening * 100), cashCents = decimal.ToInt64(cash * 100),
                        expectedCents = decimal.ToInt64(expected * 100),
                        countedCents = counted.HasValue ? (long?)decimal.ToInt64(counted.Value * 100) : null
                    } };
                }
            }
        }

        private static void ChangeCash(CashAction action, bool opening)
        {
            if (action == null || !action.amountCents.HasValue || action.amountCents.Value < 0 ||
                action.amountCents.Value > 9999999999L || (!opening && (!action.sessionId.HasValue || action.sessionId.Value <= 0)))
                throw new ArgumentException("Indica un monto válido y el turno de caja.");
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            {
                connection.Open();
                using (SqlTransaction transaction = connection.BeginTransaction(IsolationLevel.Serializable))
                {
                    LockCash(connection, transaction);
                    if (opening)
                    {
                        using (SqlCommand command = new SqlCommand("SELECT COUNT(*) FROM dbo.cash_sessions WITH (UPDLOCK, HOLDLOCK) WHERE closed_at IS NULL", connection, transaction))
                            if (Convert.ToInt32(command.ExecuteScalar()) != 0)
                                throw new InvalidOperationException("Ya hay una caja abierta.");
                        using (SqlCommand command = new SqlCommand("INSERT INTO dbo.cash_sessions (user_id, opening_amount, opened_at) VALUES (NULL, @amount, GETDATE())", connection, transaction))
                        {
                            command.Parameters.AddWithValue("@amount", action.amountCents.Value / 100m);
                            command.ExecuteNonQuery();
                        }
                    }
                    else
                    {
                        DateTime opened;
                        decimal initial;
                        using (SqlCommand command = new SqlCommand("SELECT opened_at, opening_amount FROM dbo.cash_sessions WITH (UPDLOCK, HOLDLOCK) WHERE id=@id AND closed_at IS NULL", connection, transaction))
                        {
                            command.Parameters.AddWithValue("@id", action.sessionId.Value);
                            using (SqlDataReader reader = command.ExecuteReader())
                            {
                                if (!reader.Read()) throw new InvalidOperationException("El turno ya está cerrado o no existe.");
                                opened = reader.GetDateTime(0);
                                initial = reader.GetDecimal(1);
                            }
                        }
                        DateTime closed;
                        using (SqlCommand command = new SqlCommand("SELECT GETDATE()", connection, transaction))
                            closed = Convert.ToDateTime(command.ExecuteScalar());
                        decimal expected = initial + CashTotal(connection, transaction, action.sessionId.Value, opened, closed);
                        using (SqlCommand command = new SqlCommand("UPDATE dbo.cash_sessions SET closed_at=@closed, counted_amount=@counted, expected_amount=@expected WHERE id=@id AND closed_at IS NULL", connection, transaction))
                        {
                            command.Parameters.AddWithValue("@closed", closed);
                            command.Parameters.AddWithValue("@counted", action.amountCents.Value / 100m);
                            command.Parameters.AddWithValue("@expected", expected);
                            command.Parameters.AddWithValue("@id", action.sessionId.Value);
                            if (command.ExecuteNonQuery() != 1) throw new InvalidOperationException("No se pudo cerrar el turno.");
                        }
                    }
                    transaction.Commit();
                }
            }
        }

        private static object GetCashHistory()
        {
            List<object> sessions = new List<object>();
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            using (SqlCommand command = new SqlCommand(@"SELECT TOP (20) id, opened_at, closed_at, opening_amount, expected_amount, counted_amount
                FROM dbo.cash_sessions WHERE closed_at IS NOT NULL ORDER BY id DESC", connection))
            {
                connection.Open();
                using (SqlDataReader reader = command.ExecuteReader())
                {
                    while (reader.Read())
                        sessions.Add(new {
                            id = reader.GetInt32(0), openedAt = reader.GetDateTime(1).ToString("s"),
                            closedAt = reader.GetDateTime(2).ToString("s"), openingCents = decimal.ToInt64(reader.GetDecimal(3) * 100),
                            expectedCents = reader.IsDBNull(4) ? (long?)null : decimal.ToInt64(reader.GetDecimal(4) * 100),
                            countedCents = reader.IsDBNull(5) ? (long?)null : decimal.ToInt64(reader.GetDecimal(5) * 100)
                        });
                }
            }
            return new { sessions = sessions };
        }

        private static int SaveSale(Sale sale, byte[] hash, bool withPayment)
        {
            Guid id;
            DateTimeOffset timestamp;
            if (sale == null || !Guid.TryParse(sale.id, out id) || id == Guid.Empty ||
                !DateTimeOffset.TryParse(sale.createdAt, CultureInfo.InvariantCulture, DateTimeStyles.None, out timestamp) ||
                timestamp.Year < 2000 || timestamp > DateTimeOffset.UtcNow.AddMinutes(10) ||
                sale.items == null || sale.items.Count == 0 || sale.items.Count > 100)
                throw new ArgumentException("La venta no tiene un identificador, fecha o productos válidos.");

            long subtotalCents = 0;
            HashSet<int> productIds = new HashSet<int>();
            foreach (SaleLine line in sale.items)
            {
                if (line == null || line.productId <= 0 || !productIds.Add(line.productId) ||
                    line.quantity < 1 || line.quantity > 100 || line.priceCents < 0 || line.priceCents > 100000000)
                    throw new ArgumentException("Producto, cantidad o precio inválido.");
                subtotalCents = checked(subtotalCents + line.priceCents * line.quantity);
            }
            long taxCents = withPayment ? 0 : (subtotalCents * 18 + 50) / 100;
            if (subtotalCents + taxCents > 9999999999L)
                throw new ArgumentException("El total supera el límite permitido.");

            long totalCents = subtotalCents + taxCents;
            if (withPayment && ((sale.paymentMethod != "Efectivo" && sale.paymentMethod != "Tarjeta" && sale.paymentMethod != "Transferencia") ||
                !sale.amountReceivedCents.HasValue || sale.amountReceivedCents.Value < totalCents ||
                sale.amountReceivedCents.Value > 9999999999L ||
                (sale.paymentMethod != "Efectivo" && sale.amountReceivedCents.Value != totalCents)))
                throw new ArgumentException("Método de pago o monto recibido inválido.");
            if (!withPayment && (sale.paymentMethod != null || sale.amountReceivedCents.HasValue))
                throw new ArgumentException("Esta venta requiere una versión actualizada del servidor.");
            if (sale.cashSessionId.HasValue && (!withPayment || sale.cashSessionId.Value <= 0))
                throw new ArgumentException("El turno de caja no es válido.");

            decimal subtotal = subtotalCents / 100m;
            decimal tax = taxCents / 100m;
            decimal total = subtotal + tax;
            DateTime localDate = timestamp.LocalDateTime;
            using (SqlConnection connection = new SqlConnection(ConnectionString))
            {
                connection.Open();
                using (SqlTransaction transaction = connection.BeginTransaction(IsolationLevel.Serializable))
                {
                    if (withPayment)
                    {
                        LockCash(connection, transaction);
                    }
                    if (sale.cashSessionId.HasValue)
                    {
                        using (SqlCommand command = new SqlCommand("SELECT COUNT(*) FROM dbo.cash_sessions WITH (UPDLOCK, HOLDLOCK) WHERE id=@id", connection, transaction))
                        {
                            command.Parameters.AddWithValue("@id", sale.cashSessionId.Value);
                            if (Convert.ToInt32(command.ExecuteScalar()) != 1)
                                throw new InvalidOperationException("El turno de caja de esta venta no existe.");
                        }
                    }
                    int lockResult;
                    using (SqlCommand command = new SqlCommand("DECLARE @r int; EXEC @r = sp_getapplock @Resource=@resource, @LockMode='Exclusive', @LockOwner='Transaction', @LockTimeout=10000; SELECT @r;", connection, transaction))
                    {
                        command.Parameters.AddWithValue("@resource", "tablet-sale:" + id.ToString("D"));
                        lockResult = Convert.ToInt32(command.ExecuteScalar());
                    }
                    if (lockResult < 0) throw new InvalidOperationException("No se pudo bloquear la venta; vuelve a intentar.");
                    using (SqlCommand command = new SqlCommand("SELECT payload_hash, order_id FROM dbo.tablet_sales WHERE sale_id=@id", connection, transaction))
                    {
                        command.Parameters.AddWithValue("@id", id);
                        using (SqlDataReader reader = command.ExecuteReader())
                        {
                            if (reader.Read())
                            {
                                byte[] existing = (byte[])reader[0];
                                if (!existing.SequenceEqual(hash))
                                    throw new InvalidOperationException("El identificador ya pertenece a otra venta.");
                                return reader.GetInt32(1);
                            }
                        }
                    }
                    bool computed;
                    string dateColumn;
                    using (SqlCommand command = new SqlCommand(@"SELECT
                        COLUMNPROPERTY(OBJECT_ID('dbo.order_details'), 'subtotal', 'IsComputed'),
                        CASE WHEN COL_LENGTH('dbo.orders','order_date') IS NOT NULL THEN 'order_date'
                             WHEN COL_LENGTH('dbo.orders','date') IS NOT NULL THEN 'date' ELSE NULL END", connection, transaction))
                    using (SqlDataReader reader = command.ExecuteReader())
                    {
                        reader.Read();
                        computed = Convert.ToInt32(reader[0]) == 1;
                        if (reader.IsDBNull(1)) throw new InvalidOperationException("No se encontró la fecha de pedidos.");
                        dateColumn = reader.GetString(1);
                    }
                    int orderId;
                    using (SqlCommand command = new SqlCommand("INSERT INTO dbo.orders (user_id, [" + dateColumn + "], status, subtotal, itbis, total, stock_deducted) OUTPUT INSERTED.id VALUES (NULL, @date, 'PAID', @subtotal, @tax, @total, 0)", connection, transaction))
                    {
                        command.Parameters.AddWithValue("@date", localDate);
                        command.Parameters.AddWithValue("@subtotal", subtotal);
                        command.Parameters.AddWithValue("@tax", tax);
                        command.Parameters.AddWithValue("@total", total);
                        orderId = (int)command.ExecuteScalar();
                    }
                    foreach (SaleLine line in sale.items.OrderBy(x => x.productId))
                    {
                        DiscountRecipe(connection, transaction, line, orderId);
                        string sql = computed
                            ? "INSERT INTO dbo.order_details (order_id, product_id, quantity, unit_price) VALUES (@order, @product, @quantity, @price)"
                            : "INSERT INTO dbo.order_details (order_id, product_id, quantity, unit_price, subtotal) VALUES (@order, @product, @quantity, @price, @subtotal)";
                        using (SqlCommand command = new SqlCommand(sql, connection, transaction))
                        {
                            command.Parameters.AddWithValue("@order", orderId);
                            command.Parameters.AddWithValue("@product", line.productId);
                            command.Parameters.AddWithValue("@quantity", line.quantity);
                            command.Parameters.AddWithValue("@price", line.priceCents / 100m);
                            if (!computed) command.Parameters.AddWithValue("@subtotal", line.priceCents * line.quantity / 100m);
                            command.ExecuteNonQuery();
                        }
                    }
                    if (withPayment)
                    {
                        using (SqlCommand command = new SqlCommand(@"INSERT INTO dbo.payments
                            (order_id, method, payment_method, total_amount, amount, balance, time)
                            VALUES (@order, @method, @method, @total, @received, @change, @date)", connection, transaction))
                        {
                            command.Parameters.AddWithValue("@order", orderId);
                            command.Parameters.AddWithValue("@method", sale.paymentMethod);
                            command.Parameters.AddWithValue("@total", total);
                            command.Parameters.AddWithValue("@received", sale.amountReceivedCents.Value / 100m);
                            command.Parameters.AddWithValue("@change", (sale.amountReceivedCents.Value - totalCents) / 100m);
                            command.Parameters.AddWithValue("@date", localDate);
                            command.ExecuteNonQuery();
                        }
                    }
                    using (SqlCommand command = new SqlCommand(@"UPDATE dbo.orders SET stock_deducted=1 WHERE id=@order;
                        INSERT INTO dbo.sales (order_id, year, subtotal, itbis, total, created_at)
                        VALUES (@order, @year, @subtotal, @tax, @total, @date);
                        INSERT INTO dbo.tablet_sales (sale_id, payload_hash, order_id, cash_session_id) VALUES (@id, @hash, @order, @cash);", connection, transaction))
                    {
                        command.Parameters.AddWithValue("@order", orderId);
                        command.Parameters.AddWithValue("@year", localDate.Year);
                        command.Parameters.AddWithValue("@subtotal", subtotal);
                        command.Parameters.AddWithValue("@tax", tax);
                        command.Parameters.AddWithValue("@total", total);
                        command.Parameters.AddWithValue("@date", localDate);
                        command.Parameters.AddWithValue("@id", id);
                        command.Parameters.Add("@hash", SqlDbType.Binary, 32).Value = hash;
                        command.Parameters.Add("@cash", SqlDbType.Int).Value = sale.cashSessionId.HasValue ? (object)sale.cashSessionId.Value : DBNull.Value;
                        command.ExecuteNonQuery();
                    }
                    int? affectedSession = sale.cashSessionId;
                    if (withPayment && !affectedSession.HasValue)
                    {
                        using (SqlCommand command = new SqlCommand(@"SELECT TOP (1) id FROM dbo.cash_sessions
                            WHERE closed_at IS NOT NULL AND opened_at <= @date AND @date < closed_at ORDER BY id DESC", connection, transaction))
                        {
                            command.Parameters.AddWithValue("@date", localDate);
                            object found = command.ExecuteScalar();
                            if (found != null) affectedSession = Convert.ToInt32(found);
                        }
                    }
                    if (affectedSession.HasValue)
                    {
                        DateTime opened;
                        DateTime? closed;
                        decimal opening;
                        using (SqlCommand command = new SqlCommand("SELECT opened_at, opening_amount, closed_at FROM dbo.cash_sessions WHERE id=@id", connection, transaction))
                        {
                            command.Parameters.AddWithValue("@id", affectedSession.Value);
                            using (SqlDataReader reader = command.ExecuteReader())
                            {
                                reader.Read();
                                opened = reader.GetDateTime(0);
                                opening = reader.GetDecimal(1);
                                closed = reader.IsDBNull(2) ? (DateTime?)null : reader.GetDateTime(2);
                            }
                        }
                        if (closed.HasValue)
                        {
                            decimal expected = opening + CashTotal(connection, transaction, affectedSession.Value, opened, closed);
                            using (SqlCommand command = new SqlCommand("UPDATE dbo.cash_sessions SET expected_amount=@expected WHERE id=@id", connection, transaction))
                            {
                                command.Parameters.AddWithValue("@expected", expected);
                                command.Parameters.AddWithValue("@id", affectedSession.Value);
                                command.ExecuteNonQuery();
                            }
                        }
                    }
                    transaction.Commit();
                    return orderId;
                }
            }
        }

        private static void DiscountRecipe(SqlConnection connection, SqlTransaction transaction, SaleLine line, int orderId)
        {
            using (SqlCommand command = new SqlCommand(@"SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.products WHERE id=@product) THEN 0
                WHEN EXISTS (SELECT 1 FROM dbo.product_combo_items WHERE combo_product_id=@product)
                    THEN CASE WHEN EXISTS (SELECT 1 FROM dbo.product_combo_items c WHERE c.combo_product_id=@product
                        AND NOT EXISTS (SELECT 1 FROM dbo.recipes r WHERE r.product_id=c.product_id)) THEN 0 ELSE 1 END
                WHEN EXISTS (SELECT 1 FROM dbo.recipes WHERE product_id=@product) THEN 1 ELSE 0 END", connection, transaction))
            {
                command.Parameters.AddWithValue("@product", line.productId);
                if (Convert.ToInt32(command.ExecuteScalar()) != 1)
                    throw new InvalidOperationException("Producto " + line.productId + " inexistente o sin receta completa. La venta sigue pendiente.");
            }
            const string requirements = @";WITH components AS (
                SELECT product_id, quantity FROM dbo.product_combo_items WHERE combo_product_id=@product
            ), ingredients AS (
                SELECT r.inventory_id, r.quantity_used * @quantity AS amount
                FROM dbo.recipes r WHERE r.product_id=@product AND NOT EXISTS (SELECT 1 FROM components)
                UNION ALL
                SELECT r.inventory_id, r.quantity_used * c.quantity * @quantity
                FROM components c JOIN dbo.recipes r ON r.product_id=c.product_id
            ), required AS (
                SELECT inventory_id, SUM(amount) AS amount FROM ingredients GROUP BY inventory_id
            ) ";
            using (SqlCommand command = new SqlCommand(requirements + @"UPDATE i SET quantity=i.quantity-r.amount
                FROM dbo.items i JOIN required r ON r.inventory_id=i.id;
                " + requirements + @"INSERT INTO dbo.inventory_movements
                (inventory_id, order_id, user_id, quantity, unit, movement_type, reason)
                SELECT i.id, @order, NULL, -r.amount, ISNULL(i.consumption_unit, 'unidad'), 'SALE', 'Venta desde tablet'
                FROM required r JOIN dbo.items i ON i.id=r.inventory_id;", connection, transaction))
            {
                command.Parameters.AddWithValue("@product", line.productId);
                command.Parameters.AddWithValue("@quantity", line.quantity);
                command.Parameters.AddWithValue("@order", orderId);
                command.ExecuteNonQuery();
            }
        }
    }
}
