SET XACT_ABORT ON;
BEGIN TRANSACTION;

IF OBJECT_ID(N'dbo.tablet_sales', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.tablet_sales
    (
        sale_id UNIQUEIDENTIFIER NOT NULL CONSTRAINT PK_tablet_sales PRIMARY KEY,
        payload_hash BINARY(32) NOT NULL,
        order_id INT NOT NULL CONSTRAINT UQ_tablet_sales_order UNIQUE,
        synced_at DATETIME2 NOT NULL CONSTRAINT DF_tablet_sales_synced DEFAULT SYSUTCDATETIME(),
        CONSTRAINT FK_tablet_sales_orders FOREIGN KEY (order_id) REFERENCES dbo.orders(id)
    );
END;

IF OBJECT_ID(N'dbo.cash_sessions', N'U') IS NULL
    THROW 50000, 'La tabla cash_sessions del sistema principal es necesaria para la caja compartida.', 1;

IF COL_LENGTH('dbo.tablet_sales', 'cash_session_id') IS NULL
    ALTER TABLE dbo.tablet_sales ADD cash_session_id INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE parent_object_id = OBJECT_ID(N'dbo.tablet_sales') AND name = N'FK_tablet_sales_cash_session')
    ALTER TABLE dbo.tablet_sales ADD CONSTRAINT FK_tablet_sales_cash_session FOREIGN KEY (cash_session_id) REFERENCES dbo.cash_sessions(id);

COMMIT TRANSACTION;
