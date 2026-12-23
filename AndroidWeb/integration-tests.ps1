$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$database = 'TabletTest_' + [Guid]::NewGuid().ToString('N')
$createdDatabase = $false
$server = $null
$builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$builder['Data Source'] = '.\SQLEXPRESS'
$builder['Integrated Security'] = $true
$builder['TrustServerCertificate'] = $true
$builder['Initial Catalog'] = 'master'
$master = New-Object System.Data.SqlClient.SqlConnection $builder.ConnectionString

function Execute-Sql($connection, $sql) {
    $command = $connection.CreateCommand()
    $command.CommandText = $sql
    try { return $command.ExecuteScalar() } finally { $command.Dispose() }
}

function Assert-Equal($actual, $expected, $description) {
    if ($actual -ne $expected) { throw "$description : expected '$expected', got '$actual'." }
}

try {
    & dotnet msbuild (Join-Path $root 'TabletServer.csproj') /t:Build /p:Configuration=Debug /nologo /v:minimal /m:1 /nodeReuse:false
    if ($LASTEXITCODE -ne 0) { throw 'TabletServer build failed.' }
    $master.Open()
    Execute-Sql $master "CREATE DATABASE [$database]" | Out-Null
    $createdDatabase = $true
    $builder['Initial Catalog'] = $database
    $connection = New-Object System.Data.SqlClient.SqlConnection $builder.ConnectionString
    $connection.Open()
    $schema = @'
CREATE TABLE dbo.products (id int IDENTITY PRIMARY KEY, name varchar(100) NOT NULL, category varchar(50), price decimal(18,2) NOT NULL, active bit NOT NULL);
CREATE TABLE dbo.items (id int PRIMARY KEY, name varchar(100) NOT NULL, category varchar(50), quantity decimal(18,4) NOT NULL, consumption_unit varchar(30), cost decimal(18,2) NOT NULL, minimum_stock decimal(18,4) NOT NULL, purchase_unit varchar(30), conversion_factor decimal(18,4) NOT NULL);
CREATE TABLE dbo.recipes (product_id int NOT NULL, inventory_id int NOT NULL, quantity_used decimal(18,4) NOT NULL);
CREATE TABLE dbo.product_combo_items (combo_product_id int NOT NULL, product_id int NOT NULL, quantity decimal(18,4) NOT NULL);
CREATE TABLE dbo.orders (id int IDENTITY PRIMARY KEY, user_id int NULL, order_date datetime NOT NULL, status varchar(30) NOT NULL, subtotal decimal(18,2) NOT NULL, itbis decimal(18,2) NOT NULL, total decimal(18,2) NOT NULL, stock_deducted bit NOT NULL);
CREATE TABLE dbo.order_details (id int IDENTITY PRIMARY KEY, order_id int NOT NULL, product_id int NOT NULL, quantity int NOT NULL, unit_price decimal(18,2) NOT NULL, subtotal decimal(18,2) NOT NULL);
CREATE TABLE dbo.sales (id int IDENTITY PRIMARY KEY, order_id int NOT NULL, year int NOT NULL, subtotal decimal(18,2) NOT NULL, itbis decimal(18,2) NOT NULL, total decimal(18,2) NOT NULL, created_at datetime NOT NULL);
CREATE TABLE dbo.cash_sessions (id int IDENTITY PRIMARY KEY, user_id int NULL, opened_at datetime NOT NULL DEFAULT GETDATE(), opening_amount decimal(18,2) NOT NULL, closed_at datetime NULL, counted_amount decimal(18,2) NULL, expected_amount decimal(18,2) NULL);
CREATE TABLE dbo.payments (id int IDENTITY PRIMARY KEY, order_id int NOT NULL, method varchar(30) NOT NULL, payment_method varchar(30), total_amount decimal(18,2) NOT NULL, amount decimal(18,2), balance decimal(18,2) NOT NULL, time datetime NOT NULL);
CREATE TABLE dbo.inventory_movements (id int IDENTITY PRIMARY KEY, inventory_id int NOT NULL, order_id int, user_id int, quantity decimal(18,4) NOT NULL, unit varchar(30) NOT NULL, movement_type varchar(30) NOT NULL, reason varchar(250));
SET IDENTITY_INSERT dbo.products ON;
INSERT dbo.products (id, name, category, price, active) VALUES (1,'Plato','Comida',20,1), (2,'Sin receta','Comida',12,1), (3,'Combo','Combos',40,1);
SET IDENTITY_INSERT dbo.products OFF;
INSERT dbo.items VALUES (1,'Ingrediente','Otros',1,'unidad',2,0,'unidad',1);
INSERT dbo.recipes VALUES (1,1,1.5);
INSERT dbo.product_combo_items VALUES (3,1,2);
'@
    Execute-Sql $connection $schema | Out-Null
    Execute-Sql $connection (Get-Content (Join-Path $root 'sync_migration.sql') -Raw) | Out-Null
    Execute-Sql $connection (Get-Content (Join-Path $root 'sync_migration.sql') -Raw) | Out-Null
    $env:RESTAURANT_DB_CONNECTION = $builder.ConnectionString
    $env:RESTAURANT_TABLET_TOKEN = 'admin123'
    $env:RESTAURANT_TABLET_ADMIN_PASSWORD = 'admin123'
    $env:RESTAURANT_TABLET_FILES = $root
    $imageRoot = Join-Path ([IO.Path]::GetTempPath()) ('tablet-images-' + [Guid]::NewGuid().ToString('N'))
    $env:RESTAURANT_TABLET_IMAGES = $imageRoot
    $server = Start-Process -FilePath (Join-Path $root 'bin\TabletServer.exe') -NoNewWindow -PassThru
    $headers = @{ Authorization = 'Bearer ' + $env:RESTAURANT_TABLET_TOKEN }
    $ready = $false
    for ($i = 0; $i -lt 50; $i++) {
        if ($server.HasExited) { throw 'Tablet server exited before starting.' }
        try {
            $catalog = Invoke-RestMethod -Uri 'http://localhost:8765/api/catalog' -Headers $headers -TimeoutSec 2
            $ready = $true
            break
        } catch { Start-Sleep -Milliseconds 200 }
    }
    if (-not $ready) { throw 'Tablet server did not start.' }
    Assert-Equal $catalog.products.Count 3 'catalog count'
    Assert-Equal (Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v2' -Headers $headers).version 2 'payment API version'
    $id = [Guid]::NewGuid().ToString()
    $date = [DateTime]::UtcNow.ToString('o')
    $body = '{"id":"' + $id + '","createdAt":"' + $date + '","items":[{"productId":1,"quantity":2,"priceCents":1234}]}'
    $first = Invoke-RestMethod -Uri 'http://localhost:8765/api/sales' -Headers $headers -Method Post -ContentType 'application/json' -Body $body
    $second = Invoke-RestMethod -Uri 'http://localhost:8765/api/sales' -Headers $headers -Method Post -ContentType 'application/json' -Body $body
    Assert-Equal $second.orderId $first.orderId 'idempotent response'
    Assert-Equal (Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.sales') 1 'duplicate sale'
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1') -2 'negative inventory'
    Assert-Equal (Execute-Sql $connection 'SELECT unit_price FROM dbo.order_details') 12.34 'original price'
    Assert-Equal (Execute-Sql $connection 'SELECT total FROM dbo.sales') 29.12 'tax and total'
    Assert-Equal (Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.inventory_movements') 1 'inventory movement'
    $bad = '{"id":"' + [Guid]::NewGuid().ToString() + '","createdAt":"' + $date + '","items":[{"productId":2,"quantity":1,"priceCents":1200}]}'
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/sales' -Headers $headers -Method Post -ContentType 'application/json' -Body $bad | Out-Null
        throw 'Missing recipe should have been rejected.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 409 'missing recipe response'
    }
    Assert-Equal (Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.orders') 1 'rollback on missing recipe'
    $altered = $body.Replace('"quantity":2', '"quantity":1')
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/sales' -Headers $headers -Method Post -ContentType 'application/json' -Body $altered | Out-Null
        throw 'Conflicting duplicate should have been rejected.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 409 'conflicting duplicate response'
    }
    $combo = '{"id":"' + [Guid]::NewGuid().ToString() + '","createdAt":"' + $date + '","items":[{"productId":3,"quantity":1,"priceCents":4000}]}'
    Invoke-RestMethod -Uri 'http://localhost:8765/api/sales' -Headers $headers -Method Post -ContentType 'application/json' -Body $combo | Out-Null
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1') -5 'combo recipe'
    Execute-Sql $connection 'INSERT dbo.recipes VALUES (2,1,1);' | Out-Null
    Invoke-RestMethod -Uri 'http://localhost:8765/api/sales' -Headers $headers -Method Post -ContentType 'application/json' -Body $bad | Out-Null
    Assert-Equal (Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.sales') 3 'retry after recipe correction'
    Execute-Sql $connection 'ALTER TABLE dbo.order_details DROP COLUMN subtotal; ALTER TABLE dbo.order_details ADD subtotal AS (quantity * unit_price) PERSISTED;' | Out-Null
    $computed = '{"id":"' + [Guid]::NewGuid().ToString() + '","createdAt":"' + $date + '","items":[{"productId":1,"quantity":1,"priceCents":1234}]}'
    $computedResult = Invoke-RestMethod -Uri 'http://localhost:8765/api/sales' -Headers $headers -Method Post -ContentType 'application/json' -Body $computed
    Assert-Equal (Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.sales') 4 'computed subtotal schema'
    $history = Invoke-RestMethod -Uri 'http://localhost:8765/api/history' -Headers $headers
    Assert-Equal $history.sales.Count 4 'shared history count'
    Assert-Equal $history.sales[0].orderId $computedResult.orderId 'most recent order'
    Assert-Equal $history.sales[0].totalCents 1456 'history total in cents'
    Assert-Equal $history.hasMore $false 'last history page'
    Execute-Sql $connection @'
DECLARE @i int = 0;
WHILE @i < 50
BEGIN
    INSERT dbo.sales (order_id, year, subtotal, itbis, total, created_at)
    VALUES (1, 2026, 1, 0, 1, GETDATE());
    SET @i = @i + 1;
END
'@ | Out-Null
    $page = Invoke-RestMethod -Uri 'http://localhost:8765/api/history' -Headers $headers
    Assert-Equal $page.sales.Count 50 'history page size'
    Assert-Equal $page.hasMore $true 'history next page'
    $cursor = $page.sales[-1].id
    $next = Invoke-RestMethod -Uri "http://localhost:8765/api/history?before=$cursor" -Headers $headers
    Assert-Equal $next.sales.Count 4 'older history page'
    Assert-Equal $next.hasMore $false 'older history page end'
    $inventory = Invoke-RestMethod -Uri 'http://localhost:8765/api/inventory' -Headers $headers
    Assert-Equal $inventory.items.Count 1 'inventory item count'
    $item = $inventory.items[0]
    Assert-Equal $item.quantityScale 4 'decimal inventory precision'
    $edit = @{
        id = $item.id; name = 'Ingrediente editado'; category = 'Otros'; quantity = 10
        cost = 2.5; minimumStock = 1; expectedName = $item.name
        expectedCategory = $item.category; expectedQuantity = $item.quantity
        expectedCost = $item.cost; expectedMinimumStock = $item.minimumStock
        expectedUnit = $item.unit; expectedPurchaseUnit = $item.purchaseUnit
        expectedConversionFactor = $item.conversionFactor
        password = 'incorrecta'
    }
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/inventory' -Headers $headers -Method Post -ContentType 'application/json' -Body ($edit | ConvertTo-Json -Compress) | Out-Null
        throw 'Incorrect admin password should have been rejected.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 403 'inventory authorization'
    }
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1') $item.quantity 'unauthorized inventory change'
    $edit.password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD
    Invoke-RestMethod -Uri 'http://localhost:8765/api/inventory' -Headers $headers -Method Post -ContentType 'application/json' -Body ($edit | ConvertTo-Json -Compress) | Out-Null
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1') 10 'inventory adjustment'
    Assert-Equal (Execute-Sql $connection "SELECT COUNT(*) FROM dbo.inventory_movements WHERE movement_type='ADJUSTMENT' AND quantity = 10 - ($($item.quantity))") 1 'inventory audit movement'
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/inventory' -Headers $headers -Method Post -ContentType 'application/json' -Body ($edit | ConvertTo-Json -Compress) | Out-Null
        throw 'Stale inventory change should have been rejected.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 409 'stale inventory edit'
    }
    Assert-Equal (Execute-Sql $connection "SELECT COUNT(*) FROM dbo.inventory_movements WHERE movement_type='ADJUSTMENT'") 1 'no duplicate adjustment'
    Execute-Sql $connection "INSERT dbo.items VALUES (2,'Segundo','Otros',3,'unidad',2,1,'unidad',1)" | Out-Null
    $orderedInventory = Invoke-RestMethod -Uri 'http://localhost:8765/api/inventory' -Headers $headers
    Assert-Equal $orderedInventory.items.Count 2 'all inventory items'
    Assert-Equal $orderedInventory.items[0].id 2 'inventory order matches PC'
    $dish = @{ password = 'incorrecta'; name = 'Plato nuevo'; category = 'Especiales'; priceCents = 25000
        ingredients = @(@{ id = 1; quantity = 2.5 }, @{ id = 2; quantity = 1 }) }
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes' -Headers $headers -Method Post -ContentType 'application/json' -Body ($dish | ConvertTo-Json -Depth 4 -Compress) | Out-Null
        throw 'Incorrect admin password should have been rejected for a new dish.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 403 'new dish authorization'
    }
    Assert-Equal (Execute-Sql $connection "SELECT COUNT(*) FROM dbo.products WHERE name='Plato nuevo'") 0 'unauthorized dish not created'
    $dish.password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD
    $created = Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes' -Headers $headers -Method Post -ContentType 'application/json' -Body ($dish | ConvertTo-Json -Depth 4 -Compress)
    Assert-Equal (Execute-Sql $connection "SELECT COUNT(*) FROM dbo.recipes WHERE product_id=$($created.productId)") 2 'new dish recipe rows'
    $menu = Invoke-RestMethod -Uri 'http://localhost:8765/api/catalog' -Headers $headers
    $listed = $menu.products | Where-Object { $_.id -eq $created.productId }
    Assert-Equal $listed.category 'Especiales' 'new dish section'
    Assert-Equal $listed.priceCents 25000 'new dish price'
    $recipeList = Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes' -Headers $headers
    $listedRecipe = $recipeList.dishes | Where-Object { $_.id -eq $created.productId }
    Assert-Equal @($listedRecipe.ingredients).Count 2 'new dish recipe listing'
    foreach ($bad in @(
        @{ expected = 409; name = 'Plato nuevo'; ingredients = @(@{ id = 1; quantity = 1 }) },
        @{ expected = 409; name = 'Con ingrediente borrado'; ingredients = @(@{ id = 99; quantity = 1 }) },
        @{ expected = 400; name = 'Cantidad cero'; ingredients = @(@{ id = 1; quantity = 0 }) },
        @{ expected = 400; name = 'Ingrediente repetido'; ingredients = @(@{ id = 1; quantity = 1 }, @{ id = 1; quantity = 2 }) },
        @{ expected = 400; name = 'Sin ingredientes'; ingredients = @() })) {
        $invalid = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; name = $bad.name; category = 'Especiales'; priceCents = 1000; ingredients = $bad.ingredients }
        try {
            Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes' -Headers $headers -Method Post -ContentType 'application/json' -Body ($invalid | ConvertTo-Json -Depth 4 -Compress) | Out-Null
            throw "Invalid dish '$($bad.name)' should have been rejected."
        } catch [System.Net.WebException] {
            Assert-Equal ([int]$_.Exception.Response.StatusCode) $bad.expected "invalid dish '$($bad.name)'"
        }
    }
    Assert-Equal (Execute-Sql $connection "SELECT COUNT(*) FROM dbo.products WHERE name IN ('Con ingrediente borrado','Cantidad cero','Ingrediente repetido','Sin ingredientes')") 0 'rejected dishes not created'
    Assert-Equal (Execute-Sql $connection "SELECT COUNT(*) FROM dbo.products WHERE LOWER(name)='plato nuevo'") 1 'duplicate dish not created'
    $dishSale = '{"id":"' + [Guid]::NewGuid().ToString() + '","createdAt":"' + $date + '","items":[{"productId":' + $created.productId + ',"quantity":2,"priceCents":25000}]}'
    Invoke-RestMethod -Uri 'http://localhost:8765/api/sales' -Headers $headers -Method Post -ContentType 'application/json' -Body $dishSale | Out-Null
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1') 5 'new dish discounts its first ingredient'
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=2') 1 'new dish discounts its second ingredient'
    Execute-Sql $connection 'UPDATE dbo.items SET quantity=10 WHERE id=1; UPDATE dbo.items SET quantity=3 WHERE id=2;' | Out-Null
    Assert-Equal $listed.image $null 'dish without image has no image'
    $jpeg = [byte[]](0xFF,0xD8,0xFF,0xE0,0,16,74,70,73,70,0,1,1,0,0,1,0,1,0,0,0xFF,0xD9)
    $jpegBase64 = [Convert]::ToBase64String($jpeg)
    $withImage = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; name = 'Plato con imagen'; category = 'Especiales'; priceCents = 1500
        image = $jpegBase64; ingredients = @(@{ id = 1; quantity = 1 }) }
    $imageDish = Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes' -Headers $headers -Method Post -ContentType 'application/json' -Body ($withImage | ConvertTo-Json -Depth 4 -Compress)
    Assert-Equal $imageDish.imageSaved $true 'new dish image saved'
    $menuWithImage = Invoke-RestMethod -Uri 'http://localhost:8765/api/catalog' -Headers $headers
    $imageProduct = $menuWithImage.products | Where-Object { $_.id -eq $imageDish.productId }
    if (-not $imageProduct.image) { throw 'Catalog should list the new dish image.' }
    $download = Invoke-WebRequest -Uri ('http://localhost:8765/' + $imageProduct.image) -UseBasicParsing
    Assert-Equal $download.Headers['Content-Type'] 'image/jpeg' 'image content type'
    Assert-Equal $download.Content.Length $jpeg.Length 'downloaded image size'
    $recipeWithImage = (Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes' -Headers $headers).dishes | Where-Object { $_.id -eq $imageDish.productId }
    if (-not $recipeWithImage.image) { throw 'Recipes should list the dish image.' }
    foreach ($case in @(
        @{ expected = 403; body = @{ password = 'incorrecta'; id = $created.productId; image = $jpegBase64 } },
        @{ expected = 409; body = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; id = 9999; image = $jpegBase64 } },
        @{ expected = 400; body = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; id = $created.productId; image = [Convert]::ToBase64String([byte[]](0x89,0x50,0x4E,0x47,13,10,26,10)) } },
        @{ expected = 400; body = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; id = $created.productId; image = '***no-es-base64***' } },
        @{ expected = 400; body = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; id = $created.productId } })) {
        try {
            Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes/image' -Headers $headers -Method Post -ContentType 'application/json' -Body ($case.body | ConvertTo-Json -Compress) | Out-Null
            throw "Image update should have been rejected with $($case.expected)."
        } catch [System.Net.WebException] {
            Assert-Equal ([int]$_.Exception.Response.StatusCode) $case.expected "rejected image update $($case.expected)"
        }
    }
    $update = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; id = $created.productId; image = $jpegBase64 }
    Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes/image' -Headers $headers -Method Post -ContentType 'application/json' -Body ($update | ConvertTo-Json -Compress) | Out-Null
    $updated = (Invoke-RestMethod -Uri 'http://localhost:8765/api/catalog' -Headers $headers).products | Where-Object { $_.id -eq $created.productId }
    if (-not $updated.image) { throw 'Existing dish should have received an image.' }
    $removal = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; id = $created.productId; remove = $true }
    Invoke-RestMethod -Uri 'http://localhost:8765/api/recipes/image' -Headers $headers -Method Post -ContentType 'application/json' -Body ($removal | ConvertTo-Json -Compress) | Out-Null
    $removed = (Invoke-RestMethod -Uri 'http://localhost:8765/api/catalog' -Headers $headers).products | Where-Object { $_.id -eq $created.productId }
    Assert-Equal $removed.image $null 'removed image no longer listed'
    try {
        Invoke-WebRequest -Uri ('http://localhost:8765/' + ($updated.image -replace '\?.*$', '')) -UseBasicParsing | Out-Null
        throw 'Removed image should return 404.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 404 'removed image file'
    }
    Execute-Sql $connection 'ALTER TABLE dbo.items ALTER COLUMN quantity int NOT NULL' | Out-Null
    $integerInventory = Invoke-RestMethod -Uri 'http://localhost:8765/api/inventory' -Headers $headers
    $integerItem = $integerInventory.items | Where-Object { $_.id -eq 1 }
    Assert-Equal $integerItem.quantityScale 0 'integer inventory precision'
    $integerEdit = @{
        id = $integerItem.id; name = $integerItem.name; category = $integerItem.category
        quantity = 10.5; cost = $integerItem.cost; minimumStock = $integerItem.minimumStock
        expectedName = $integerItem.name; expectedCategory = $integerItem.category
        expectedQuantity = $integerItem.quantity; expectedCost = $integerItem.cost
        expectedMinimumStock = $integerItem.minimumStock; expectedUnit = $integerItem.unit
        expectedPurchaseUnit = $integerItem.purchaseUnit; expectedConversionFactor = $integerItem.conversionFactor
        password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD
    }
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/inventory' -Headers $headers -Method Post -ContentType 'application/json' -Body ($integerEdit | ConvertTo-Json -Compress) | Out-Null
        throw 'Fractional quantity in integer schema should have been rejected.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 409 'integer inventory rejects fractions'
    }
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1') 10 'integer inventory unchanged'
    $integerEdit.quantity = 11
    Invoke-RestMethod -Uri 'http://localhost:8765/api/inventory' -Headers $headers -Method Post -ContentType 'application/json' -Body ($integerEdit | ConvertTo-Json -Compress) | Out-Null
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1') 11 'integer inventory adjustment'
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/history?before=0' -Headers $headers | Out-Null
        throw 'Invalid history cursor should have been rejected.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 400 'invalid history cursor'
    }
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/catalog' -Headers @{ Authorization = 'Bearer wrong' } | Out-Null
        throw 'Invalid authorization should have been rejected.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 401 'authorization response'
    }
    $saleCount = Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.sales'
    foreach ($case in @(
        @{ method = 'Efectivo'; received = 2000; change = 7.66 },
        @{ method = 'Tarjeta'; received = 1234; change = 0 },
        @{ method = 'Transferencia'; received = 1234; change = 0 })) {
        $paymentSale = @{
            id = [Guid]::NewGuid().ToString(); createdAt = $date
            paymentMethod = $case.method; amountReceivedCents = $case.received
            items = @(@{ productId = 1; quantity = 1; priceCents = 1234 })
        } | ConvertTo-Json -Depth 4 -Compress
        $paid = Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v2' -Headers $headers -Method Post -ContentType 'application/json' -Body $paymentSale
        $retried = Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v2' -Headers $headers -Method Post -ContentType 'application/json' -Body $paymentSale
        Assert-Equal $retried.orderId $paid.orderId 'payment retry order'
        Assert-Equal (Execute-Sql $connection "SELECT COUNT(*) FROM dbo.payments WHERE order_id=$($paid.orderId)") 1 'payment not duplicated'
        Assert-Equal (Execute-Sql $connection "SELECT payment_method FROM dbo.payments WHERE order_id=$($paid.orderId)") $case.method 'payment method'
        Assert-Equal (Execute-Sql $connection "SELECT amount FROM dbo.payments WHERE order_id=$($paid.orderId)") ($case.received / 100) 'received amount'
        Assert-Equal (Execute-Sql $connection "SELECT balance FROM dbo.payments WHERE order_id=$($paid.orderId)") $case.change 'change'
        Assert-Equal (Execute-Sql $connection "SELECT total FROM dbo.sales WHERE order_id=$($paid.orderId)") 12.34 'total without tax'
        Assert-Equal (Execute-Sql $connection "SELECT itbis FROM dbo.sales WHERE order_id=$($paid.orderId)") 0 'no tax'
    }
    Assert-Equal (Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.sales') ($saleCount + 3) 'payment sales once'
    foreach ($case in @(
        @{ method = 'Efectivo'; received = 1233 },
        @{ method = 'Tarjeta'; received = 2000 },
        @{ method = 'Otro'; received = 1234 })) {
        $invalidSale = @{
            id = [Guid]::NewGuid().ToString(); createdAt = $date
            paymentMethod = $case.method; amountReceivedCents = $case.received
            items = @(@{ productId = 1; quantity = 1; priceCents = 1234 })
        } | ConvertTo-Json -Depth 4 -Compress
        try {
            Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v2' -Headers $headers -Method Post -ContentType 'application/json' -Body $invalidSale | Out-Null
            throw 'Invalid payment should have been rejected.'
        } catch [System.Net.WebException] {
            Assert-Equal ([int]$_.Exception.Response.StatusCode) 400 'invalid payment response'
        }
    }
    Assert-Equal (Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.sales') ($saleCount + 3) 'invalid payments not saved'
    $cashOpen = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; amountCents = 1000 } | ConvertTo-Json -Compress
    $cash = Invoke-RestMethod -Uri 'http://localhost:8765/api/cash/open' -Headers $headers -Method Post -ContentType 'application/json' -Body $cashOpen
    if (-not $cash.session.id -or $cash.session.closedAt) { throw 'Cash session did not open.' }
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/cash/open' -Headers $headers -Method Post -ContentType 'application/json' -Body $cashOpen | Out-Null
        throw 'Second cash session should have been rejected.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 409 'duplicate cash opening'
    }
    $cashSale = @{
        id = [Guid]::NewGuid().ToString(); createdAt = $date; cashSessionId = $cash.session.id
        paymentMethod = 'Efectivo'; amountReceivedCents = 2000
        items = @(@{ productId = 1; quantity = 1; priceCents = 1234 })
    } | ConvertTo-Json -Depth 4 -Compress
    Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v3' -Headers $headers -Method Post -ContentType 'application/json' -Body $cashSale | Out-Null
    $cash = Invoke-RestMethod -Uri 'http://localhost:8765/api/cash' -Headers $headers
    Assert-Equal $cash.session.expectedCents 2234 'cash expected excludes change'
    $close = @{ password = $env:RESTAURANT_TABLET_ADMIN_PASSWORD; amountCents = 2234; sessionId = $cash.session.id } | ConvertTo-Json -Compress
    $closed = Invoke-RestMethod -Uri 'http://localhost:8765/api/cash/close' -Headers $headers -Method Post -ContentType 'application/json' -Body $close
    Assert-Equal $closed.session.expectedCents 2234 'cash close expected'
    $lateSale = $cashSale.Replace((ConvertFrom-Json $cashSale).id, [Guid]::NewGuid().ToString())
    $lateResult = Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v3' -Headers $headers -Method Post -ContentType 'application/json' -Body $lateSale
    $lateRetry = Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v3' -Headers $headers -Method Post -ContentType 'application/json' -Body $lateSale
    Assert-Equal $lateRetry.orderId $lateResult.orderId 'late cash sale retry'
    $updatedCash = Invoke-RestMethod -Uri 'http://localhost:8765/api/cash' -Headers $headers
    Assert-Equal $updatedCash.session.expectedCents 3468 'late sale updates closed cash'
    Assert-Equal $updatedCash.session.countedCents 2234 'late sale preserves counted cash'
    Assert-Equal (Execute-Sql $connection "SELECT expected_amount FROM dbo.cash_sessions WHERE id=$($cash.session.id)") 34.68 'late sale updates persisted cash'
    $cashHistory = Invoke-RestMethod -Uri 'http://localhost:8765/api/cash/history' -Headers $headers
    Assert-Equal $cashHistory.sessions[0].expectedCents 3468 'cash history includes late sale'
    Execute-Sql $connection "UPDATE dbo.cash_sessions SET opened_at=DATEADD(second,-10,closed_at) WHERE id=$($cash.session.id); UPDATE dbo.payments SET time=DATEADD(day,-1,GETDATE()) WHERE order_id NOT IN (SELECT order_id FROM dbo.tablet_sales WHERE cash_session_id=$($cash.session.id))" | Out-Null
    $legacyTime = (Execute-Sql $connection "SELECT DATEADD(second,-1,closed_at) FROM dbo.cash_sessions WHERE id=$($cash.session.id)").ToUniversalTime().ToString('o')
    $legacyPayment = @{
        id = [Guid]::NewGuid().ToString(); createdAt = $legacyTime
        paymentMethod = 'Efectivo'; amountReceivedCents = 2000
        items = @(@{ productId = 1; quantity = 1; priceCents = 1234 })
    } | ConvertTo-Json -Depth 4 -Compress
    Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v2' -Headers $headers -Method Post -ContentType 'application/json' -Body $legacyPayment | Out-Null
    Assert-Equal (Execute-Sql $connection "SELECT expected_amount FROM dbo.cash_sessions WHERE id=$($cash.session.id)") 47.02 'late legacy sale updates cash'
    $ordersBeforeFailure = Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.orders'
    $stockBeforeFailure = Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1'
    Execute-Sql $connection 'DROP TABLE dbo.payments' | Out-Null
    $missingPayments = @{
        id = [Guid]::NewGuid().ToString(); createdAt = $date
        paymentMethod = 'Tarjeta'; amountReceivedCents = 1234
        items = @(@{ productId = 1; quantity = 1; priceCents = 1234 })
    } | ConvertTo-Json -Depth 4 -Compress
    try {
        Invoke-RestMethod -Uri 'http://localhost:8765/api/sales/v2' -Headers $headers -Method Post -ContentType 'application/json' -Body $missingPayments | Out-Null
        throw 'A missing payments table should have caused a rollback.'
    } catch [System.Net.WebException] {
        Assert-Equal ([int]$_.Exception.Response.StatusCode) 500 'payment database failure'
    }
    Assert-Equal (Execute-Sql $connection 'SELECT COUNT(*) FROM dbo.orders') $ordersBeforeFailure 'payment failure rolls back order'
    Assert-Equal (Execute-Sql $connection 'SELECT quantity FROM dbo.items WHERE id=1') $stockBeforeFailure 'payment failure rolls back inventory'
    Write-Output 'Tablet integration tests passed.'
} finally {
    if ($server -and -not $server.HasExited) {
        Stop-Process -Id $server.Id
        $server.WaitForExit()
    }
    if ($connection) { $connection.Close(); $connection.Dispose() }
    [System.Data.SqlClient.SqlConnection]::ClearAllPools()
    if ($createdDatabase -and $master.State -eq [System.Data.ConnectionState]::Open) {
        Execute-Sql $master "IF DB_ID(N'$database') IS NOT NULL DROP DATABASE [$database]" | Out-Null
    }
    if ($master.State -eq [System.Data.ConnectionState]::Open) { $master.Close() }
    $master.Dispose()
    Remove-Item Env:\RESTAURANT_DB_CONNECTION -ErrorAction SilentlyContinue
    Remove-Item Env:\RESTAURANT_TABLET_TOKEN -ErrorAction SilentlyContinue
    Remove-Item Env:\RESTAURANT_TABLET_ADMIN_PASSWORD -ErrorAction SilentlyContinue
    Remove-Item Env:\RESTAURANT_TABLET_FILES -ErrorAction SilentlyContinue
    Remove-Item Env:\RESTAURANT_TABLET_IMAGES -ErrorAction SilentlyContinue
    if ($imageRoot -and (Test-Path -LiteralPath $imageRoot)) { Remove-Item -LiteralPath $imageRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

