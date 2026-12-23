USE restaurant;
GO

IF COL_LENGTH('dbo.items', 'purchase_unit') IS NULL
    ALTER TABLE dbo.items ADD purchase_unit VARCHAR(30) NULL;
GO
IF COL_LENGTH('dbo.items', 'consumption_unit') IS NULL
    ALTER TABLE dbo.items ADD consumption_unit VARCHAR(30) NULL;
GO
IF COL_LENGTH('dbo.items', 'conversion_factor') IS NULL
    ALTER TABLE dbo.items ADD conversion_factor DECIMAL(18,4) NOT NULL CONSTRAINT DF_items_conversion_factor DEFAULT 1;
GO
IF COL_LENGTH('dbo.items', 'cost') IS NULL
    ALTER TABLE dbo.items ADD cost DECIMAL(18,2) NOT NULL CONSTRAINT DF_items_cost DEFAULT 0;
GO
IF COL_LENGTH('dbo.items', 'minimum_stock') IS NULL
    ALTER TABLE dbo.items ADD minimum_stock DECIMAL(18,4) NOT NULL CONSTRAINT DF_items_minimum_stock DEFAULT 0;
GO

IF OBJECT_ID('dbo.products', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.products
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        name VARCHAR(100) NOT NULL,
        category VARCHAR(50) NULL,
        price DECIMAL(18,2) NOT NULL,
        active BIT NOT NULL CONSTRAINT DF_products_active DEFAULT 1,
        created_at DATETIME NOT NULL CONSTRAINT DF_products_created_at DEFAULT GETDATE()
    );
END
GO

IF OBJECT_ID('dbo.recipes', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.recipes
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        product_id INT NOT NULL,
        inventory_id INT NOT NULL,
        quantity_used DECIMAL(18,4) NOT NULL,
        CONSTRAINT FK_recipes_products FOREIGN KEY (product_id) REFERENCES dbo.products(id),
        CONSTRAINT FK_recipes_inventory FOREIGN KEY (inventory_id) REFERENCES dbo.items(id),
        CONSTRAINT UQ_recipes_product_inventory UNIQUE (product_id, inventory_id)
    );
END
GO

IF OBJECT_ID('dbo.product_combo_items', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.product_combo_items
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        combo_product_id INT NOT NULL,
        product_id INT NOT NULL,
        quantity DECIMAL(18,4) NOT NULL CONSTRAINT CK_product_combo_items_quantity CHECK (quantity > 0),
        CONSTRAINT FK_product_combo_items_combo FOREIGN KEY (combo_product_id) REFERENCES dbo.products(id),
        CONSTRAINT FK_product_combo_items_product FOREIGN KEY (product_id) REFERENCES dbo.products(id),
        CONSTRAINT UQ_product_combo_items UNIQUE (combo_product_id, product_id)
    );
END
GO

IF OBJECT_ID('dbo.orders', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.orders
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        user_id INT NULL,
        order_date DATETIME NOT NULL CONSTRAINT DF_orders_date DEFAULT GETDATE(),
        status VARCHAR(20) NOT NULL CONSTRAINT DF_orders_status DEFAULT 'PAID',
        subtotal DECIMAL(18,2) NOT NULL CONSTRAINT DF_orders_subtotal DEFAULT 0,
        itbis DECIMAL(18,2) NOT NULL CONSTRAINT DF_orders_itbis DEFAULT 0,
        total DECIMAL(18,2) NOT NULL,
        stock_deducted BIT NOT NULL CONSTRAINT DF_orders_stock_deducted DEFAULT 0,
        CONSTRAINT FK_orders_users FOREIGN KEY (user_id) REFERENCES dbo.users(id)
    );
END
GO

IF COL_LENGTH('dbo.orders', 'stock_deducted') IS NULL
    ALTER TABLE dbo.orders ADD stock_deducted BIT NOT NULL CONSTRAINT DF_orders_stock_deducted DEFAULT 0;
IF COL_LENGTH('dbo.orders', 'subtotal') IS NULL
    ALTER TABLE dbo.orders ADD subtotal DECIMAL(18,2) NOT NULL CONSTRAINT DF_orders_subtotal DEFAULT 0;
IF COL_LENGTH('dbo.orders', 'itbis') IS NULL
    ALTER TABLE dbo.orders ADD itbis DECIMAL(18,2) NOT NULL CONSTRAINT DF_orders_itbis DEFAULT 0;
GO

IF OBJECT_ID('dbo.order_details', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.order_details
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        order_id INT NOT NULL,
        product_id INT NOT NULL,
        quantity INT NOT NULL,
        unit_price DECIMAL(18,2) NOT NULL,
        subtotal DECIMAL(18,2) NOT NULL,
        CONSTRAINT FK_order_details_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id),
        CONSTRAINT FK_order_details_products FOREIGN KEY (product_id) REFERENCES dbo.products(id)
    );
END
GO

IF OBJECT_ID('dbo.payments', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.payments
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        method VARCHAR(30) NOT NULL,
        total_amount DECIMAL(18,2) NOT NULL CONSTRAINT DF_payments_total DEFAULT 0,
        balance DECIMAL(18,2) NOT NULL CONSTRAINT DF_payments_balance DEFAULT 0,
        time DATETIME NOT NULL CONSTRAINT DF_payments_time DEFAULT GETDATE()
    );
END
GO

IF OBJECT_ID('dbo.payments', 'U') IS NOT NULL
BEGIN
    IF COL_LENGTH('dbo.payments', 'order_id') IS NULL
        ALTER TABLE dbo.payments ADD order_id INT NULL;
    IF COL_LENGTH('dbo.payments', 'payment_method') IS NULL
        ALTER TABLE dbo.payments ADD payment_method VARCHAR(30) NULL;
    IF COL_LENGTH('dbo.payments', 'amount') IS NULL
        ALTER TABLE dbo.payments ADD amount DECIMAL(18,2) NULL;
    IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_payments_orders')
        ALTER TABLE dbo.payments ADD CONSTRAINT FK_payments_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id);
END
GO

IF OBJECT_ID('dbo.inventory_movements', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.inventory_movements
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        inventory_id INT NOT NULL,
        order_id INT NULL,
        user_id INT NULL,
        quantity DECIMAL(18,4) NOT NULL,
        unit VARCHAR(30) NOT NULL,
        movement_type VARCHAR(30) NOT NULL,
        reason VARCHAR(250) NULL,
        created_at DATETIME NOT NULL CONSTRAINT DF_inventory_movements_created DEFAULT GETDATE(),
        CONSTRAINT FK_inventory_movements_items FOREIGN KEY (inventory_id) REFERENCES dbo.items(id),
        CONSTRAINT FK_inventory_movements_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id),
        CONSTRAINT FK_inventory_movements_users FOREIGN KEY (user_id) REFERENCES dbo.users(id)
    );
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_inventory_movements_inventory_id')
    CREATE INDEX IX_inventory_movements_inventory_id
        ON dbo.inventory_movements(inventory_id, created_at);
GO

IF OBJECT_ID('dbo.sales', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.sales
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        order_id INT NULL,
        year INT NOT NULL,
        subtotal DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_subtotal DEFAULT 0,
        itbis DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_itbis DEFAULT 0,
        total DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_total DEFAULT 0,
        created_at DATETIME NOT NULL CONSTRAINT DF_sales_created DEFAULT GETDATE(),
        CONSTRAINT FK_sales_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id)
    );
END
GO

IF COL_LENGTH('dbo.sales', 'order_id') IS NULL
    ALTER TABLE dbo.sales ADD order_id INT NULL;
IF COL_LENGTH('dbo.sales', 'subtotal') IS NULL
    ALTER TABLE dbo.sales ADD subtotal DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_subtotal DEFAULT 0;
IF COL_LENGTH('dbo.sales', 'itbis') IS NULL
    ALTER TABLE dbo.sales ADD itbis DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_itbis DEFAULT 0;
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_sales_orders')
    ALTER TABLE dbo.sales ADD CONSTRAINT FK_sales_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id);
GO

-- Conserva los platos existentes que ya se habían creado desde el menú.
IF COL_LENGTH('dbo.items', 'price_per_quantity') IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM dbo.products)
BEGIN
    INSERT INTO dbo.products (name, category, price)
    SELECT name, category, price_per_quantity
    FROM dbo.items
    WHERE name IS NOT NULL;
END
GO

UPDATE dbo.items
SET purchase_unit = ISNULL(purchase_unit, 'unidad'),
    consumption_unit = ISNULL(consumption_unit, 'unidad'),
    conversion_factor = CASE WHEN conversion_factor <= 0 THEN 1 ELSE conversion_factor END;
GO

IF NOT EXISTS (SELECT 1 FROM dbo.users WHERE username = 'vendedor')
BEGIN
    INSERT INTO dbo.users (firstname, lastname, emailaddress, username, password, role)
    VALUES ('Vendedor', 'Food Truck', '', 'vendedor', '123456', 'Empleado');
END
GO

UPDATE dbo.users
SET role = 'Empleado'
WHERE username = 'vendedor' AND role IN ('Cashier', 'Vendedor');
GO
