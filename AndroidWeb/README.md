# Ventas en tablet

Al pulsar «Cobrar venta» se abre una ventana para elegir efectivo, tarjeta o transferencia y confirmar el cobro. En efectivo solicita el monto recibido y calcula el cambio. Los precios se cobran sin añadir ITBIS; las nuevas ventas guardan ITBIS cero en la base. Al sincronizar se registra el método en `payments` junto al pedido. No procesa pagos electrónicos: confirma el pago por separado.

Tras cobrar se muestra un comprobante imprimible de la última venta, también disponible sin conexión en esa tablet. No es una factura fiscal ni sustituye un comprobante fiscal autorizado. Caja permite abrir y cerrar un turno compartido con contraseña de administración. La tablet requiere un turno abierto descargado para cobrar sin conexión; cada venta conserva su turno. Antes de cerrar, sincroniza las ventas pendientes de todas las tablets. Si una venta en efectivo llega después del cierre, se suma al efectivo esperado del turno guardado y se conserva el monto contado: la diferencia cambia y se puede consultar en los últimos cierres. Las ventas hechas en una tablet desconectada se asignan al turno que tenía descargado, aunque otra tablet lo haya cerrado.

Las ventas pendientes de versiones anteriores conservan su importe con ITBIS y se sincronizan con el formato anterior, sin método de pago inventado. Las ventas nuevas usan una ruta distinta: si el servidor aún no se ha actualizado, permanecen pendientes en la tablet hasta actualizarlo. Compila y reinicia el servidor antes de utilizar esta versión. La tabla `payments` debe tener las columnas usadas por el sistema principal (`order_id`, `method`, `payment_method`, `total_amount`, `amount`, `balance` y `time`); si faltan, la venta permanece pendiente y debe corregirse el esquema tras respaldar la base.

La sección Recetas muestra los platos del menú de la PC con sus ingredientes. «Nuevo plato» pide nombre, sección del menú (una existente o nueva), precio y los ingredientes del inventario con la cantidad de cada uno, expresada en su unidad de consumo. Al pulsar «Listo» el plato y su receta se guardan en una sola operación en la base de la PC, con la contraseña de administración, y el plato aparece en Ventas dentro de la sección elegida; al vender se descuenta el inventario según esa receta. Requiere conexión. No permite modificar ni eliminar platos existentes, salvo su imagen: cada plato muestra «Añadir imagen» o «Cambiar imagen», y se puede quitar con la contraseña de administración. Al crear un plato también se puede elegir una imagen (opcional); la tablet la reduce a un JPEG de hasta 800 píxeles antes de enviarla. Las imágenes se guardan en la carpeta `product-images` junto al servidor (o en `RESTAURANT_TABLET_IMAGES`), con el nombre `product-<id>.jpg`, y no en SQL Server: inclúyela en tus copias de seguridad junto con la base. Se muestran en Ventas y en Recetas, y quedan guardadas para verlas sin conexión tras haberlas visto una vez. Si la existencia de un ingrediente solo admite enteros en la base, la aplicación lo advierte, porque el descuento de cantidades con decimales se redondea al vender.

El historial de la tablet consulta las ventas de la misma base de datos que usa la PC, ordenadas por identificador de registro. Al abrir o actualizar el historial se guardan las 50 ventas más recientes para consultarlas sin conexión; para cargar páginas anteriores se necesita conexión. La fecha mostrada corresponde a la hora de la PC. Las ventas todavía no sincronizadas aparecen por separado en «Ventas pendientes».

La sección Inventario muestra los ingredientes existentes de esa misma base, permite buscarlos y conserva la última consulta para verla sin conexión. Se actualiza al sincronizar y al abrir la sección. Al elegir «Editar» se pueden modificar nombre, categoría, existencia, stock mínimo y costo únicamente con conexión y la contraseña de administración; no permite crear ni eliminar ingredientes ni modificar unidades. Si el ingrediente cambió desde la consulta, hay que actualizar antes de guardar. Los ajustes de existencia generan un movimiento de inventario. La consulta no incluye descuentos de ventas aún pendientes en la tablet.

La precisión de las existencias depende del tipo de columna en la base de la PC. Si la columna es entera, la tablet rechaza cantidades fraccionarias en vez de redondearlas. Para usar ingredientes fraccionarios también en ventas, la base debe migrarse a una columna decimal tras realizar una copia de seguridad; no se modifica automáticamente.

## Antes de usar con ventas reales

- La tablet debe conectarse una primera vez para autorizar el dispositivo, descargar el catálogo y guardar la aplicación. Usa Chrome y una dirección HTTPS; `localhost` solo sirve para pruebas en la misma PC.
- La API escucha únicamente en `localhost:8765`. Para acceder desde otra red hace falta configurar una entrada HTTPS autenticada y segura hacia la API, por ejemplo mediante una VPN privada o un proxy inverso. Esa infraestructura aún no está configurada. El proxy debe mantener la URL en la raíz y enviar el encabezado `Host: localhost:8765` al servidor local. No publiques SQL Server ni el puerto local directamente.
- La PC debe estar encendida y el servidor ejecutándose para sincronizar. La tablet reintenta cada 30 segundos mientras la aplicación esté abierta y al recuperar conexión.
- No borres los datos de Chrome, desinstales la aplicación ni cambies de dispositivo mientras haya ventas pendientes. Si Chrome no concede almacenamiento persistente, podría eliminar datos locales; la aplicación lo advierte. Las ventas offline no están respaldadas en la PC hasta sincronizar.
- Protege físicamente la tablet: su clave autoriza el dispositivo, no identifica a cada vendedor. Una venta offline no validada todavía puede quedar pendiente si el producto o su receta ya no existen. Corrige el problema en la PC y vuelve a sincronizar; no elimines los datos de la tablet.
- Se conserva el precio de la tablet y se aplica la receta vigente en la PC al sincronizar. El inventario puede quedar negativo. La fecha usada en los reportes es la fecha registrada por la tablet, convertida a la zona horaria de la PC; mantén correctos el reloj y la zona horaria de ambos dispositivos.

## Preparar el servidor

Requiere Windows, .NET Framework 4.7.2, SQL Server y herramientas de compilación de .NET. Haz una copia de seguridad verificable antes de modificar la base. Ejecuta `sync_migration.sql` en la base `restaurant` con `sqlcmd` o SQL Server Management Studio. La migración prepara la tabla de sincronización y asocia las ventas de tablet con la tabla `cash_sessions` del sistema principal; no borra información.

En la PC configurada con `ANGELPC\SQLEXPRESS`, después de compilar el servidor puedes iniciarlo con `.\IniciarTablet.ps1` desde esta carpeta. Comprueba la conexión y mantiene el servidor en la terminal. Por defecto la clave de la tablet y la contraseña de administración (necesaria para crear recetas y editar inventario) son ambas `admin123`; es una contraseña corta, adecuada solo mientras el servidor sea accesible únicamente desde la propia PC. Para usar otras, define `RESTAURANT_TABLET_TOKEN` y `RESTAURANT_TABLET_ADMIN_PASSWORD` (mínimo 8 caracteres) antes de iniciar; antes de publicar el servidor fuera de la PC, cámbialas por claves largas. También respeta `RESTAURANT_DB_CONNECTION`, y `RESTAURANT_TABLET_PORT` cambia el puerto (8765 por defecto). No cierres la terminal mientras uses la aplicación.

Desde PowerShell, situado en esta carpeta:

```powershell
dotnet msbuild .\TabletServer.csproj /t:Build /p:Configuration=Debug /nologo
$env:RESTAURANT_DB_CONNECTION = 'Data Source=.\SQLEXPRESS;Initial Catalog=restaurant;Integrated Security=True;TrustServerCertificate=True'
$env:RESTAURANT_TABLET_FILES = (Get-Location).Path
$bytes = New-Object byte[] 32
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$rng.GetBytes($bytes)
$rng.Dispose()
$env:RESTAURANT_TABLET_TOKEN = [Convert]::ToBase64String($bytes)
Write-Host 'Clave de la tablet:' $env:RESTAURANT_TABLET_TOKEN
$securePassword = Read-Host 'Contraseña de administración (mínimo 8 caracteres)' -AsSecureString
$passwordPtr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
try { $env:RESTAURANT_TABLET_ADMIN_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPtr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPtr) }
.\bin\TabletServer.exe
```

La cuenta de Windows que inicia el servidor debe tener acceso a la base. Copia la clave de forma privada a la tablet, no la compartas ni la guardes en el repositorio. La clave vive en esa sesión de PowerShell: conservarla de forma segura es necesario para volver a iniciar el servidor con la misma autorización. Si se cambia, introduce la nueva clave en la tablet cuando la aplicación indique que no está autorizada; las ventas pendientes permanecen allí.

La contraseña de administración se introduce de nuevo al guardar cada cambio. Si no está configurada o tiene menos de 8 caracteres, la edición y la creación de recetas quedan bloqueadas. La contraseña de administración puede coincidir con la clave del dispositivo y se introduce de nuevo al guardar cada cambio. Tras cinco intentos fallidos se bloquea temporalmente durante un minuto. No permitas que el proxy registre cuerpos de solicitudes: contienen la contraseña. Usa HTTPS de extremo a extremo desde la tablet hasta el proxy de confianza.

Con conexión, la aplicación carga siempre los archivos más recientes de la PC y conserva una copia para usarla sin conexión. Al actualizar los archivos, recarga la página una vez conectada; no borres sus datos: contienen las ventas pendientes.

Abrir `http://localhost:8765/MainSystem.html` en la PC permite probar el servidor localmente, pero no es la dirección remota para la tablet. No abras `MainSystem.html` directamente como archivo: así no se conecta a la base de datos. El servidor se detiene al cerrar la consola; su instalación como servicio queda pendiente.

## Pruebas

`.\integration-tests.ps1` compila el servidor y crea una base temporal con datos ficticios en `.\SQLEXPRESS`; requiere permisos para crear y eliminar esa base y que el puerto 8765 esté libre. Al terminar elimina únicamente la base temporal que creó. Verifica ventas, reintentos, inventario negativo, recetas de combos y autorización.
