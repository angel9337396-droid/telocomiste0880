IF DB_ID(N'restaurant') IS NULL
    CREATE DATABASE restaurant;
GO

USE restaurant;
GO

IF OBJECT_ID(N'dbo.users', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.users
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        firstname VARCHAR(100) NOT NULL,
        lastname VARCHAR(100) NOT NULL,
        emailaddress VARCHAR(150) NULL,
        username VARCHAR(50) NOT NULL UNIQUE,
        password VARCHAR(255) NOT NULL,
        role VARCHAR(30) NOT NULL CONSTRAINT DF_users_role DEFAULT 'Admin',
        active BIT NOT NULL CONSTRAINT DF_users_active DEFAULT 1,
        created_at DATETIME NOT NULL CONSTRAINT DF_users_created_at DEFAULT GETDATE()
    );
END
GO

IF OBJECT_ID(N'dbo.items', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.items
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        name VARCHAR(100) NOT NULL,
        category VARCHAR(50) NULL,
        purchase_unit VARCHAR(30) NULL,
        consumption_unit VARCHAR(30) NULL,
        conversion_factor DECIMAL(18,4) NOT NULL CONSTRAINT DF_items_conversion DEFAULT 1,
        quantity DECIMAL(18,4) NOT NULL CONSTRAINT DF_items_quantity DEFAULT 0,
        cost DECIMAL(18,2) NOT NULL CONSTRAINT DF_items_cost DEFAULT 0,
        minimum_stock DECIMAL(18,4) NOT NULL CONSTRAINT DF_items_minimum DEFAULT 0
    );
END
GO

IF COL_LENGTH('dbo.items', 'purchase_unit') IS NULL
    ALTER TABLE dbo.items ADD purchase_unit VARCHAR(30) NULL;
IF COL_LENGTH('dbo.items', 'consumption_unit') IS NULL
    ALTER TABLE dbo.items ADD consumption_unit VARCHAR(30) NULL;
IF COL_LENGTH('dbo.items', 'conversion_factor') IS NULL
    ALTER TABLE dbo.items ADD conversion_factor DECIMAL(18,4) NOT NULL CONSTRAINT DF_items_conversion DEFAULT 1;
IF COL_LENGTH('dbo.items', 'cost') IS NULL
    ALTER TABLE dbo.items ADD cost DECIMAL(18,2) NOT NULL CONSTRAINT DF_items_cost DEFAULT 0;
IF COL_LENGTH('dbo.items', 'minimum_stock') IS NULL
    ALTER TABLE dbo.items ADD minimum_stock DECIMAL(18,4) NOT NULL CONSTRAINT DF_items_minimum DEFAULT 0;
GO

IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.items') AND name = 'quantity' AND system_type_id = 56)
    ALTER TABLE dbo.items ALTER COLUMN quantity DECIMAL(18,4) NOT NULL;
GO

UPDATE dbo.items
SET purchase_unit = ISNULL(purchase_unit, 'unidad'),
    consumption_unit = ISNULL(consumption_unit, 'unidad'),
    conversion_factor = CASE WHEN conversion_factor <= 0 THEN 1 ELSE conversion_factor END;
GO

IF OBJECT_ID(N'dbo.products', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.products
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        name VARCHAR(150) NOT NULL,
        category VARCHAR(80) NULL,
        price DECIMAL(18,2) NOT NULL CONSTRAINT CK_products_price CHECK (price >= 0),
        active BIT NOT NULL CONSTRAINT DF_products_active DEFAULT 1
    );
END
GO

IF OBJECT_ID(N'dbo.recipes', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.recipes
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        product_id INT NOT NULL,
        inventory_id INT NOT NULL,
        quantity_used DECIMAL(18,4) NOT NULL CONSTRAINT CK_recipes_quantity CHECK (quantity_used > 0),
        CONSTRAINT FK_recipes_products FOREIGN KEY (product_id) REFERENCES dbo.products(id),
        CONSTRAINT FK_recipes_inventory FOREIGN KEY (inventory_id) REFERENCES dbo.items(id),
        CONSTRAINT UQ_recipes_product_inventory UNIQUE (product_id, inventory_id)
    );
END
GO

IF OBJECT_ID(N'dbo.product_combo_items', N'U') IS NULL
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

IF OBJECT_ID(N'dbo.orders', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.orders
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        user_id INT NULL,
        date DATETIME NOT NULL CONSTRAINT DF_orders_date DEFAULT GETDATE(),
        status VARCHAR(30) NOT NULL CONSTRAINT DF_orders_status DEFAULT 'PAID',
        subtotal DECIMAL(18,2) NOT NULL CONSTRAINT DF_orders_subtotal DEFAULT 0,
        itbis DECIMAL(18,2) NOT NULL CONSTRAINT DF_orders_itbis DEFAULT 0,
        total DECIMAL(18,2) NOT NULL CONSTRAINT CK_orders_total CHECK (total >= 0),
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

IF OBJECT_ID(N'dbo.order_details', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.order_details
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        order_id INT NOT NULL,
        product_id INT NOT NULL,
        quantity INT NOT NULL CONSTRAINT CK_order_details_quantity CHECK (quantity > 0),
        unit_price DECIMAL(18,2) NOT NULL,
        subtotal AS (quantity * unit_price) PERSISTED,
        CONSTRAINT FK_order_details_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id),
        CONSTRAINT FK_order_details_products FOREIGN KEY (product_id) REFERENCES dbo.products(id)
    );
END
GO

IF OBJECT_ID(N'dbo.inventory_movements', N'U') IS NULL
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

IF OBJECT_ID(N'dbo.payments', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.payments
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        method VARCHAR(30) NOT NULL,
        total_amount DECIMAL(10,2) NOT NULL CONSTRAINT DF_payments_total DEFAULT 0,
        balance DECIMAL(10,2) NOT NULL CONSTRAINT DF_payments_balance DEFAULT 0,
        time DATETIME NOT NULL CONSTRAINT DF_payments_time DEFAULT GETDATE()
    );
END
GO

IF COL_LENGTH('dbo.payments', 'order_id') IS NULL
    ALTER TABLE dbo.payments ADD order_id INT NULL;
IF COL_LENGTH('dbo.payments', 'payment_method') IS NULL
    ALTER TABLE dbo.payments ADD payment_method VARCHAR(30) NULL;
IF COL_LENGTH('dbo.payments', 'amount') IS NULL
    ALTER TABLE dbo.payments ADD amount DECIMAL(18,2) NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_payments_orders')
    ALTER TABLE dbo.payments ADD CONSTRAINT FK_payments_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id);
GO

IF OBJECT_ID(N'dbo.sales', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.sales
    (
        id INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        year INT NOT NULL,
        subtotal DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_subtotal DEFAULT 0,
        itbis DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_itbis DEFAULT 0,
        total DECIMAL(10,2) NOT NULL CONSTRAINT DF_sales_total DEFAULT 0,
        created_at DATETIME NOT NULL CONSTRAINT DF_sales_created_at DEFAULT GETDATE()
    );
END
GO

IF COL_LENGTH('dbo.sales', 'order_id') IS NULL
    ALTER TABLE dbo.sales ADD order_id INT NULL;
IF COL_LENGTH('dbo.sales', 'subtotal') IS NULL
    ALTER TABLE dbo.sales ADD subtotal DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_subtotal DEFAULT 0;
IF COL_LENGTH('dbo.sales', 'itbis') IS NULL
    ALTER TABLE dbo.sales ADD itbis DECIMAL(18,2) NOT NULL CONSTRAINT DF_sales_itbis DEFAULT 0;
GO

IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_sales_orders')
    ALTER TABLE dbo.sales ADD CONSTRAINT FK_sales_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id);
GO

IF NOT EXISTS (SELECT 1 FROM dbo.users WHERE username = 'admin')
BEGIN
    INSERT INTO dbo.users (firstname, lastname, emailaddress, username, password, role)
    VALUES ('Administrador', 'Sistema', '', 'admin', '123456', 'Admin');
END
GO

IF NOT EXISTS (SELECT 1 FROM dbo.users WHERE username = 'vendedor')
BEGIN
    INSERT INTO dbo.users (firstname, lastname, emailaddress, username, password, role)
    VALUES ('Vendedor', 'Food Truck', '', 'vendedor', '123456', 'Empleado');
END
GO

IF NOT EXISTS (SELECT 1 FROM dbo.sales)
BEGIN
    INSERT INTO dbo.sales (year, total) VALUES (YEAR(GETDATE()), 0);
END
GO

SELECT id, firstname, lastname, username, role, active
FROM dbo.users;
GO
