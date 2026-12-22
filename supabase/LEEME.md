# MotoContable en la nube: guía de configuración de Supabase

Esta guía te lleva paso a paso para configurar tu proyecto de Supabase.
**No da por hecho que ya hiciste nada.** Síguela en orden y no te saltes pasos.

- Tu proyecto de Supabase es el que ya usa la app: `https://llyovzgwdqoeunvyczcy.supabase.co`.
- Entra en <https://supabase.com/dashboard> y abre ese proyecto.
- Los nombres de los menús de Supabase cambian a veces. Si un botón no aparece con el nombre exacto de esta guía, busca el más parecido en la misma sección.

---

## Qué hace cada archivo

| Archivo | ¿Cambia algo? | Para qué sirve |
|---|---|---|
| `00_diagnostico.sql` | No, solo lee | Muestra cómo está hoy tu base de datos |
| `01_esquema.sql` | Crea tablas nuevas | `mc_registros` (tus datos) y `mc_historial` (todas las versiones anteriores) |
| `02_rls.sql` | Crea reglas de seguridad | Solo tu cuenta puede leer y escribir tus datos |
| `03_funciones.sql` | Crea funciones | Sincronización con control de versiones y tiempo real |
| `04_migracion.sql` | Copia datos | Pasa tus datos de `mc_datos` a `mc_registros`, y antes guarda un respaldo |
| `05_cerrar_tabla_antigua.sql` | Quita el acceso público a `mc_datos` | **Solo al final.** No borra datos |
| `06_traspasos.sql` | Amplía la lista de colecciones permitidas | Permite guardar Traspasos de Vehículos en la nube (FASE 8). No borra datos |
| `07_fotos.sql` | Crea el bucket privado `fotos` y sus reglas | Guarda las fotos de motos y carros como archivos en Supabase Storage (FASE 9). No toca ninguna tabla ni dato |
| `08_respaldos.sql` | Crea el bucket privado `respaldos` y sus reglas | Respaldo semanal automático de tus datos en la nube, aparte de la sincronización (FASE 10). No toca ninguna tabla ni dato |
| `09_aprobaciones.sql` | Crea la tabla `mc_aprobaciones` y 4 funciones | Quien paga en la financiera aprueba las cuentas cobradas desde un enlace, con su cédula (FASE 11). No toca ninguna tabla ni dato existente |
| `10_cotizaciones.sql` | Amplía la lista de colecciones permitidas | Guarda en la nube las Cotizaciones de crédito, el catálogo de motos y los requisitos (FASE 12). No borra datos |
| `functions/placalimpia-runt/index.ts` | No toca la base de datos | Función que consulta el RUNT para PlacaLimpia PM (FASE 13) |

Ningún archivo borra la tabla `mc_datos` ni tus datos. Los archivos 01 a 05 se pueden volver a ejecutar sin problema: no duplican ni pisan nada.

---

## FASE 0: Respaldos (antes de todo)

1. **En cada dispositivo donde usas MotoContable** (computador, iPhone, otros), abre la app actual.
   - Ve a **Personalizar paneles → Backup y restauración → Descargar backup completo**.
   - Guarda los archivos `MotoContable_backup_<fecha>.json` en un lugar seguro, por ejemplo tu correo o Google Drive.
   - Ponles un nombre que indique de qué dispositivo son (`backup_iphone.json`, `backup_pc.json`).
2. **Diagnóstico en Supabase:**
   1. En el menú izquierdo, abre **SQL Editor**.
   2. Pulsa **New query** (o el botón **+**).
   3. Abre el archivo `supabase/00_diagnostico.sql` de este repositorio, copia todo su contenido y pégalo en el editor.
   4. Pulsa **Run** (o Ctrl+Enter / Cmd+Enter).
   5. Guarda los resultados que aparecen abajo, con capturas de pantalla o copiando el texto. **Es muy importante el resultado de la consulta 4** (las políticas actuales de `mc_datos`).
   6. Si el editor solo muestra el resultado de la última consulta, ejecuta cada consulta por separado: selecciona su texto y pulsa **Run**.

---

## FASE 1: Crear tu usuario

1. En el menú izquierdo, abre **Authentication**.
2. Entra en **Users**.
3. Pulsa **Add user → Create new user**.
4. Escribe:
   - **Email:** tu correo, el que usarás para entrar a MotoContable.
   - **Password:** una contraseña segura. Guárdala en un gestor de contraseñas; la usarás en cada dispositivo.
   - Marca **Auto Confirm User**, para no tener que confirmar el correo.
5. Pulsa **Create user**.
6. Comprueba que tu usuario aparece en la lista. Si hay una columna "Confirmed" o similar, debe mostrar una fecha.

---

## FASE 2: Configurar Auth

### 2.1 Proveedor de correo y registro de cuentas

1. En **Authentication**, abre **Sign In / Providers**. En versiones anteriores del panel está en **Providers** o en **Settings**.
2. Comprueba que **Email** está **activado** (Enabled).
3. Busca **Allow new users to sign up** y **desactívalo**.
   - Así nadie más puede crearse una cuenta en tu proyecto.
   - Aunque alguien lo lograra, las reglas de seguridad (RLS) le impedirían ver tus datos. Esto es una segunda barrera.
4. **Confirm email:** puede quedar como esté. Tu usuario ya está confirmado.
5. Pulsa **Save** si aparece el botón.

### 2.2 Site URL y Redirect URLs

Sirven para el enlace de **"¿Olvidaste tu contraseña?"**: el correo de recuperación te devuelve a esta dirección.

1. Averigua la dirección exacta de tu GitHub Pages:
   - En GitHub, abre el repositorio **Motocontable**, ve a **Settings → Pages** y copia la dirección que dice *"Your site is live at …"*.
   - Normalmente es `https://samuelmonsalve256-ai.github.io/Motocontable/`. Usa **exactamente** la que te muestre GitHub, respetando mayúsculas y la barra final.
2. En Supabase: **Authentication → URL Configuration**.
3. **Site URL:** pega la dirección de tu GitHub Pages, por ejemplo `https://samuelmonsalve256-ai.github.io/Motocontable/`.
4. En **Redirect URLs**, pulsa **Add URL** y agrega, una por una:
   - `https://samuelmonsalve256-ai.github.io/Motocontable/`
   - `https://samuelmonsalve256-ai.github.io/Motocontable/index.html`
   - `https://samuelmonsalve256-ai.github.io/Motocontable/**`
   - Si vas a usar el enlace de prueba de la FASE 5: `https://raw.githack.com/**`
5. Pulsa **Save**.

### 2.3 Correo de recuperación de contraseña

- El correo de recuperación lo envía Supabase con su servidor de correo incluido.
- Ese servidor tiene un **límite muy bajo de correos por hora**, pensado solo para pruebas. Para ti, que eres el único usuario, alcanza.
- Si algún día no te llega el correo, espera una hora y vuelve a intentarlo, y revisa la carpeta de spam.
- La plantilla está en **Authentication → Emails → Reset Password**. No hace falta cambiarla.

### 2.4 Claves de la API

- La app usa la clave pública **anon**, que ya está en `index.html`. **No hay que cambiarla.** Con las reglas RLS de este proyecto, esa clave sola no da acceso a ningún dato.
- **Nunca** pongas la clave `service_role` (ni ninguna clave "secret") en la app ni en GitHub: esa clave salta todas las reglas de seguridad.

---

## FASE 3: Ejecutar los SQL (en este orden)

Haz lo mismo con cada archivo: **SQL Editor → New query → pegar el contenido → Run**.
Si un archivo muestra un error en rojo, **detente** y guarda el mensaje. No sigas con el siguiente.

1. **`01_esquema.sql`:** crea `mc_registros`, `mc_historial` y los disparadores. Resultado esperado: *Success. No rows returned*.
2. **`02_rls.sql`:** activa la seguridad. Resultado esperado: *Success*.
3. **`03_funciones.sql`:** crea `mc_push`, `mc_pull` y `mc_indice`, y activa el tiempo real. Resultado esperado: *Success*.
4. **`04_migracion.sql`:** copia tus datos.
   1. **Antes de pulsar Run**, busca la línea `v_email  text := 'PON_AQUI_TU_CORREO';` y cambia `PON_AQUI_TU_CORREO` por tu correo, el mismo de la FASE 1. Deja las comillas.
   2. Pulsa **Run**.
   3. Al final verás una tabla con cuántos registros quedaron en cada colección (`motos`, `ventas`, etc.). **Compárala** con la consulta 5 del diagnóstico: los números deben coincidir.
   4. Si ves el error *"No existe un usuario con el correo…"*, revisa que el correo esté bien escrito y que el usuario exista (FASE 1).
   5. Ese cambio de correo **no** lo guardes en GitHub: es solo para ejecutarlo en Supabase.

**Comprobaciones después de la FASE 3:**

1. En **Table Editor** deben aparecer `mc_registros`, `mc_historial` y `mc_datos_respaldo_pre_migracion`. `mc_datos` sigue ahí intacta.
2. Abre `mc_registros`: debe mostrar un candado o el aviso "RLS enabled".
3. En **Database → Publications**, abre `supabase_realtime`: `mc_registros` debe estar marcada.
   - Si no lo está, actívala ahí mismo. Sirve para que los cambios aparezcan al instante en tus otros dispositivos.
   - Aunque no la actives, la app igual sincroniza al abrirse, al volver a la pestaña y cada 60 segundos.

> **Importante, desde que ejecutas `04_migracion.sql` hasta que empiezas a usar la versión nueva:**
> - No hagas cambios en la versión antigua de la app.
> - Lo que **crees** en la versión antigua se subirá igual la primera vez que ese dispositivo abra la versión nueva.
> - Pero si **editas** algo que ya existía, la nube conservará la versión de la migración y tu edición quedará guardada en `mc_historial` (no se pierde, pero no queda como principal).

---

## FASE 4: Primer uso de la versión nueva

1. Abre la versión nueva de la app. Mientras no se haga merge a `main`, usa el enlace de prueba de la FASE 5.
2. Aparece la pantalla **"Inicia sesión"**. Escribe tu correo y tu contraseña.
3. La primera vez en **cada dispositivo**, la app compara lo que ese navegador tenía guardado con la nube:

   | Lo que tiene el navegador | Qué hace la app |
   |---|---|
   | Un registro que no está en la nube | Lo sube |
   | Uno igual al de la nube | Nada |
   | Uno distinto al de la nube | Deja la versión de la nube como principal y guarda la del dispositivo en `mc_historial` (motivo `migracion`) |

4. Al terminar muestra un resumen, por ejemplo *"3 subidos, 1 guardado en historial"*.
5. Repite en cada dispositivo: computador, iPhone, etc.

**Guardado automático:** no hace falta pulsar nada.
- Cada vez que creas, editas o eliminas una moto, movimiento, venta, carro, contacto, meta o la personalización, la app lo envía sola a la nube.
- Los cambios seguidos se agrupan: se envían 1,2 segundos después del último, y nunca más de 5 segundos después del primero.
- El botón de la nube sigue funcionando como respaldo: envía y trae los cambios de inmediato.

**Indicador de la barra lateral:**

| Indicador | Significado |
|---|---|
| ☁️ Guardando… | Hay cambios que se están enviando o están por enviarse |
| ☁️ Guardado en la nube | Todo está confirmado en la nube |
| ☁️ Error al guardar — toca para reintentar | La nube no respondió. Tus cambios están a salvo en este dispositivo y la app reintenta sola (a los 5 s, 10 s, 20 s… hasta 1 minuto) |
| ☁️ Sin conexión — n cambios en este dispositivo | Sin internet. Se envían solos cuando vuelva la conexión. No borres la caché de ese dispositivo mientras tanto |
| ☁️ Sin conexión con la nube — toca para reintentar | Tus datos ya están guardados, pero no se pudieron traer los cambios de otros dispositivos |
| ☁️ Sin sesión | Estás usando la app sin iniciar sesión: los cambios quedan solo en este dispositivo. Toca para iniciar sesión |

---

## FASE 5: Probar antes del merge

GitHub Pages publica solo la rama `main`, y los cambios están en la rama `claude/busy-einstein-kv8c0p`. Para probar sin tocar la app que usas a diario:

- **Opción A: enlace de prueba** (servicio externo gratuito que muestra archivos de GitHub):
  `https://raw.githack.com/Samuelmonsalve256-ai/Motocontable/claude/busy-einstein-kv8c0p/index.html`
  - Funciona si el repositorio es público.
  - Es un sitio distinto a tu GitHub Pages, así que empieza "vacío", como un dispositivo nuevo. Es ideal para comprobar que al iniciar sesión se descargan todos tus datos.
  - Usa los **mismos datos reales** de Supabase.
- **Opción B:** abrir `index.html` en el computador con un servidor local, por ejemplo con la extensión *Live Server* de VS Code.

**Qué probar:**

1. **Iniciar sesión** en el computador → deben aparecer todas tus motos, ventas, etc.
2. **Crear una moto de prueba** → el indicador pasa a "Guardado ✓".
3. **Abrir en el iPhone**, iniciar sesión → la moto de prueba aparece.
4. **Editarla en el iPhone** → en el computador el cambio aparece solo, o al volver a la pestaña.
5. **Eliminarla** → desaparece en ambos. Recargar las dos páginas → no vuelve a aparecer.
6. **Borrar la caché** del navegador de prueba y volver a entrar → tras iniciar sesión, todo está de nuevo.
7. **Guardar algo y cerrar la pestaña de inmediato** → al abrir en otro dispositivo, el cambio está.
8. **Restaurar un backup JSON** → primero pide confirmación.

---

## FASE 6: Publicar (merge a `main`)

- Solo cuando estés conforme con las pruebas: se hace merge de la rama a `main` y GitHub Pages publica la versión nueva en tu dirección de siempre.
- Abre la app en cada dispositivo e inicia sesión. Así se ejecuta la migración de ese dispositivo (FASE 4).

## FASE 7: Cerrar la tabla antigua (unos días después)

- Cuando todos tus dispositivos ya usen la versión nueva y verifiques que todo está bien:
  **SQL Editor → pegar `05_cerrar_tabla_antigua.sql` → Run**.
- Esto quita el acceso público a `mc_datos`. **No borra** la tabla ni sus datos.

---

## FASE 8: Traspasos de Vehículos en la nube

Traspasos de Vehículos queda publicado junto a MotoContable, en
`https://samuelmonsalve256-ai.github.io/Motocontable/traspasos.html`. Usa la misma cuenta y guarda sus trámites en la nube.

**Por qué se había perdido la conexión:**
- Antes abrías MotoContable y Traspasos como archivos en Safari del Mac, y los dos compartían el almacenamiento del navegador.
- Al pasar MotoContable a GitHub Pages quedaron en sitios distintos, y Safari no deja que un sitio lea lo que guardó otro.
- Ahora los dos están en el mismo sitio y, además, se comunican por la nube.

**Paso 1: ejecutar el SQL (una sola vez)**
1. En Supabase abre **SQL Editor → New query**.
2. Pega `06_traspasos.sql` y pulsa **Run**.
3. Al final debe mostrar la regla con 9 colecciones.

**Paso 2: rescatar los trámites que tenías en el Mac**
- Tus trámites antiguos siguen guardados en Safari del Mac, en el mismo archivo que abrías antes.
- **No borres el historial ni los datos de Safari** hasta terminar este paso.
1. Reemplaza el archivo `traspasos_vehiculos.html` que abrías en el Mac por la versión nueva (`traspasos.html` de este repositorio). Usa el **mismo nombre y la misma carpeta** de antes.
2. Ábrelo en Safari como siempre. Deberían aparecer tus trámites antiguos.
3. **Antes que nada**, ve a **Respaldo y nube → Descargar respaldo** y guarda el archivo.
4. Inicia sesión con tu cuenta de MotoContable. La app sube tus trámites a la nube y te muestra un resumen.
5. Desde ese momento usa la dirección publicada en todos tus dispositivos. Los trámites estarán ahí.
6. Si el archivo nuevo no muestra tus trámites, abre la versión publicada, inicia sesión y usa **Respaldo y nube → Importar respaldo** con el archivo del punto 3. Importar **suma**: nunca borra ni reemplaza.

**Cómo funciona desde ahora:**
- El botón 📋 de una venta en MotoContable envía el vehículo a la nube. Aparece en **Desde MotoContable** de Traspasos en cualquier dispositivo.
- Al confirmar o descartar un vehículo, se actualiza en todos tus dispositivos.
- Los trámites se guardan solos en la nube. El indicador de la cabecera muestra «Guardando…», «Guardado en la nube», «Error al guardar» o «Sin conexión».
- Si ya iniciaste sesión en MotoContable en ese navegador, Traspasos entra solo.


---

## FASE 9: Fotos de los vehículos en la nube (Supabase Storage)

Antes, cada foto se guardaba **dentro** de los datos de la moto. Eso llenaba el almacenamiento del navegador (unos 5 MB) y hacía pesada la sincronización. Ahora cada foto es un archivo en Supabase Storage, y en la moto solo queda una referencia corta.

**Paso 1: ejecutar el SQL (una sola vez)**
1. En Supabase abre **SQL Editor → New query**.
2. Pega `07_fotos.sql` y pulsa **Run**.
3. Al final debe mostrar el bucket `fotos` con `public = false` y 4 políticas (`mc_fotos_ver`, `mc_fotos_subir`, `mc_fotos_cambiar`, `mc_fotos_borrar`).
4. Si quieres verlo, entra a **Storage**: aparece el bucket `fotos` marcado como privado.

**Paso 2: abrir MotoContable**
1. Recarga MotoContable (en el Mac **Cmd + Opción + R**).
2. Al entrar, la app sube sola las fotos que ya tenías. Cada foto se reemplaza por su referencia **solo después** de que la subida termina bien: si algo falla, la foto sigue donde estaba y se reintenta.
3. Para comprobarlo, ve a **Ajustes → Fotos de los vehículos → Ver estado**. Debe decir "N fotos en la nube · 0 solo en este dispositivo · Todo al día ✓".

**Cómo funciona desde ahora:**
- Al agregar una foto, se comprime (máx. 1280 px, buena calidad) y se sube directo a la nube. Se ve en el Mac y en el iPhone.
- Las fotos son **privadas**: solo se ven con tu sesión iniciada, y cada usuario solo puede ver su carpeta.
- Sin internet, la foto se guarda en el dispositivo un momento y se sube sola cuando vuelve la conexión.
- La misma foto nunca se sube dos veces. Por ejemplo, la foto de la moto y la de su venta usan el mismo archivo.
- Quitar o cambiar una foto **no borra el archivo** de Storage, por seguridad: se puede recuperar desde el historial.
- Las versiones antiguas guardadas en `mc_historial` conservan la foto como estaba. No se borran.
- El plan gratis de Supabase incluye 1 GB de Storage, suficiente para miles de fotos de ~150 KB.


---

## FASE 10: Respaldo semanal automático en la nube

La sincronización copia al instante lo que haces: si borras algo por error, el borrado también se sincroniza. Por eso, además, la app guarda **una vez por semana** una copia completa de tus datos (motos, carros, ventas, cuentas por cobrar, contactos, metas, ajustes y papelera) como un archivo aparte en Supabase Storage. Las fotos no van dentro: ya están guardadas en el bucket `fotos`.

**Paso 1: ejecutar el SQL (una sola vez)**
1. En Supabase abre **SQL Editor → New query**.
2. Abre el archivo `08_respaldos.sql`, copia **todo su contenido** (no el nombre del archivo) y pégalo en el editor. Pulsa **Run**.
3. Al final debe mostrar el bucket `respaldos` con `public = false` y 4 políticas (`mc_respaldos_ver`, `mc_respaldos_subir`, `mc_respaldos_cambiar`, `mc_respaldos_borrar`).

**Paso 2: abrir MotoContable**
1. Recarga MotoContable (en el Mac **Cmd + Opción + R**).
2. Al entrar con tu sesión, si no hay un respaldo de los últimos 7 días, la app lo hace sola.
3. Para verlo, ve a **Ajustes → Respaldo semanal en la nube**.

**Cómo funciona:**
- Se guardan los **últimos 12 respaldos** (unos 3 meses). Los más viejos se borran solos.
- **Recuperar lo borrado** compara un respaldo con lo que tienes hoy y te muestra lo que falta (por ejemplo, una moto que se borró). Solo **agrega** lo que falta: nunca cambia ni borra lo que ya tienes.
- **Descargar** baja el archivo del respaldo a tu dispositivo.
- Lo que está en la Papelera se restaura desde la Papelera, no desde el respaldo.

---

## Consultas útiles (SQL Editor)

**Ver los cambios que perdieron un conflicto o se apartaron en la migración:**

```sql
select guardado_en, motivo, coleccion, id, device_id, data
from public.mc_historial
where motivo in ('conflicto', 'migracion') and device_id <> 'migracion-sql'
order by guardado_en desc;
```

**Ver el historial completo de un registro** (cambia `ID_DEL_REGISTRO`):

```sql
select guardado_en, motivo, version, device_id, data
from public.mc_historial
where id = 'ID_DEL_REGISTRO'
order by guardado_en desc;
```

**Ver lo eliminado:**

```sql
select coleccion, id, deleted_at, data
from public.mc_registros
where deleted_at is not null
order by deleted_at desc;
```

**Restaurar un registro eliminado** (cambia `motos` e `ID_DEL_REGISTRO`):

```sql
update public.mc_registros set deleted_at = null
where coleccion = 'motos' and id = 'ID_DEL_REGISTRO';
```

Tus dispositivos lo recibirán en la próxima sincronización.

**Espacio usado:**
- El historial guarda una copia por cada edición, fotos incluidas.
- El plan gratuito de Supabase tiene 500 MB de base de datos. Revisa el uso en **Project Settings → Usage**.
- Si algún día se acerca al límite, se puede limpiar el historial más antiguo (por ejemplo, de más de un año). Pídelo antes de hacerlo.

---

## Si algo sale mal

- **La versión anterior de la app sigue en `main`** hasta que se haga el merge.
- **`mc_datos` y `mc_datos_respaldo_pre_migracion` conservan tus datos originales.**
- **Los backups JSON de la FASE 0** se pueden restaurar desde la app.

---

## FASE 11: Aprobación de las cuentas cobradas

Cuando envías en PDF una cuenta ya cobrada, el mensaje y el PDF llevan un **enlace único**. La persona que paga en la financiera lo abre en su celular, sin cuenta ni contraseña, ve el resumen de esa cuenta y la **aprueba escribiendo su cédula**, o deja una **observación** si algo no cuadra. La respuesta se guarda en Supabase y MotoContable la trae sola.

**Paso 1: ejecutar el SQL (una sola vez)**
1. En Supabase abre **SQL Editor → New query**.
2. Abre el archivo `09_aprobaciones.sql`, copia **todo su contenido** (no el nombre del archivo) y pégalo en el editor. Pulsa **Run**.
3. Al final debe mostrar la tabla `mc_aprobaciones` con `relrowsecurity = true` y 4 funciones: `mc_aprobacion_crear`, `mc_aprobacion_responder`, `mc_aprobacion_ver` y `mc_aprobaciones_estado`.

**Paso 2: datos de quien paga**
1. Recarga MotoContable (en el Mac **Cmd + Opción + R**).
2. Ve a **Por cobrar** y pulsa **Configurar** (o **Cambiar datos**) en el aviso de arriba.
3. Escribe el nombre completo, la **cédula** (con ella se verifica la aprobación) y el WhatsApp.

**Cómo funciona:**
- En una cuenta cobrada pulsa **Enviar a … (PDF)**. El enlace se crea solo y va en el mensaje y dentro del PDF.
- La cuenta muestra **Esperando aprobación**; si pasan 3 días sin respuesta se pone en amarillo. Con **Copiar enlace** lo puedes volver a mandar.
- Cuando ella aprueba, te llega el aviso y la cuenta queda **Aprobada por … el día a la hora**, con su cédula. Una vez respondida, el enlace ya no se puede cambiar.
- Si deja una observación, la ves en la cuenta. Corrige lo necesario y pulsa **Reenviar PDF**: se crea un enlace nuevo y el anterior queda sin efecto.
- **Marcar aprobada** registra la aprobación a mano (por ejemplo, si te respondió por WhatsApp), con fecha, cómo la aprobó, una nota y, si quieres, un pantallazo como prueba.

**Seguridad:**
- Cada enlace es para una sola cuenta y lleva un código aleatorio imposible de adivinar.
- La página solo muestra el resumen de esa cuenta: nada más de tu negocio, y nunca la cédula guardada.
- Si escriben mal la cédula 5 veces, el enlace se bloquea.
- Solo tú, con tu sesión, puedes ver la lista de aprobaciones.

---

## FASE 12: Cotizaciones de crédito en la nube

La página **Cotizaciones** (`cotizaciones.html`) reemplaza el Excel "COTIZACION Y REQUISITOS". Es un sistema aparte de MotoContable: no aparece en su menú y tiene su propia sesión (se entra con el mismo correo y contraseña de Supabase). Guarda en la nube las cotizaciones, el catálogo de motos, los ajustes y los requisitos, para que se vean igual en el iPhone y en el Mac.

**Paso único: ejecutar el SQL**
1. En Supabase abre **SQL Editor → New query**.
2. Abre el archivo `10_cotizaciones.sql`, copia **todo su contenido** y pégalo en el editor. Pulsa **Run**.
3. Al final debe mostrar la regla nueva (incluye `cotizaciones`, `cot_motos` y `cot_config`) y cuántos registros hay por colección. Si tu tabla ya tenía otras colecciones, el SQL las conserva en la regla.

**Cómo entrar:**
- Directo: `https://samuelmonsalve256-ai.github.io/Motocontable/cotizaciones.html`. En el iPhone agrégala a la pantalla de inicio (Compartir → Agregar a inicio) para tenerla como una app aparte. En el Mac, guárdala en favoritos o en el Dock (Safari → Archivo → Agregar al Dock).

**Si no ejecutas el SQL**, la página funciona igual pero todo queda solo en ese dispositivo, y al iniciar sesión verás el aviso "Falta ejecutar supabase/10_cotizaciones.sql".

**Fórmulas (las mismas del Excel):**
- Total = valor del vehículo, que se escribe con todo incluido (la mayoría son de segunda mano: no se suma SOAT ni matrícula aparte).
- Saldo a financiar = total − cuota inicial.
- Cuota = (saldo ÷ número de cuotas + saldo × tasa mensual), redondeada hacia arriba a $1.000.
- Valor pagaré = cuota × número de cuotas. Inicial mínima sugerida = total ÷ 3.
- Una sola tasa para todas las cotizaciones: 2,5 % mensual (se cambia en **Ajustes**).


---

## FASE 13: PlacaLimpia PM (revisión de vehículos RUNT + SIMIT)

**PlacaLimpia PM** (`placalimpia.html`) es un sistema aparte de MotoContable, solo para ti. Pones **placa + tipo y número de documento del propietario + el captcha del RUNT**, y te muestra en una sola tarjeta:
- SOAT y tecnomecánica (vigente / vencido, con fecha).
- Embargos y limitaciones a la propiedad, prendas y garantías mobiliarias.
- Comparendos del SIMIT por placa y por cédula.
- El veredicto: **se puede o no se puede hacer el traspaso**, y por qué.

Debajo queda el **detalle completo** tal como lo entrega el RUNT, y el texto leído del SIMIT. Se entra con el mismo correo y contraseña de MotoContable.

**Reglas que aplica:**
- Comparendo **a la placa** → *se puede hacer el trámite* (aviso amarillo).
- Comparendo **a la cédula** → *no se puede hacer el trámite*.
- Embargo / limitación o prenda vigente → *no se puede*.
- SOAT o tecnomecánica vencidos → *se puede, pero hay que renovarlos antes*.
- Moto con menos de 2 años de matriculada y sin tecnomecánica → no la necesita todavía.

### Paso 1: instalar la función del RUNT (una sola vez)
El RUNT no deja que una página de otro sitio lo consulte desde el navegador, así que la consulta pasa por una función de tu Supabase.

1. En Supabase abre **Edge Functions** (menú izquierdo).
2. Pulsa **Deploy a new function → Via Editor** (o "Create a new function").
3. Nombre de la función: **`placalimpia-runt`** (exactamente así).
4. Borra el código de ejemplo, abre el archivo `supabase/functions/placalimpia-runt/index.ts` de este repositorio, copia **todo** y pégalo.
5. Pulsa **Deploy**.
6. Deja activada la opción **Verify JWT** (viene así por defecto). La función además comprueba que tengas sesión iniciada, así que nadie más puede usarla.

Si al abrir PlacaLimpia ves "Falta instalar la función placalimpia-runt", es que falta este paso o el nombre quedó distinto.

### Paso 2: instalar el lector del SIMIT (una sola vez por dispositivo)
El SIMIT bloquea las consultas que no vienen de un navegador, por eso se consulta desde tu celular y el **lector** (un favorito) trae lo que salió en pantalla. En PlacaLimpia, abajo, abre **Instalar el lector del SIMIT** y sigue los pasos (en el iPhone: copiar el código, crear un marcador y pegar el código como dirección).

### Cómo se usa
1. Abre `https://samuelmonsalve256-ai.github.io/Motocontable/placalimpia.html` (en el iPhone: Compartir → Agregar a inicio, para tenerla como app).
2. Escribe placa, tipo y número de documento, el captcha, y toca **Revisar vehículo**.
3. Toca **SIMIT por placa**: se abre el SIMIT con la placa (y queda copiada por si hay que pegarla). Cuando salgan los resultados, toca el favorito **Lector PlacaLimpia** y vuelves con todo junto.
4. Haz lo mismo con **SIMIT por cédula**.

**Privacidad:** el historial de revisiones queda solo en ese dispositivo. La función no guarda nada. Consulta datos de personas solo con su autorización (Ley 1581 de 2012, habeas data).

**Si algo deja de funcionar:** el RUNT y el SIMIT pueden cambiar sus páginas sin avisar. Si una sección sale como "no se pudo consultar", o el lector no encuentra resultados, revisa directamente en la página oficial y avisa para ajustar el sistema.

---

## FASE 14: Tu equipo de trabajo (`11_equipo.sql`)

Le da a cada persona de tu equipo su propia cuenta. Ven el inventario con fotos y papeles, **sin precios, gastos, ganancias ni sueldos**. Solo agrega tablas nuevas: no cambia ni borra nada de lo que ya tienes, y se puede ejecutar más de una vez.

### Paso 1: activar (una sola vez)
1. En Supabase abre **SQL Editor → New query**.
2. Pega todo el archivo `supabase/11_equipo.sql` y pulsa **Run**.
3. Al final debe salir una tabla con 5 filas (`mc_comisiones`, `mc_config_equipo`, `mc_equipo`, `mc_inventario_equipo`, `mc_solicitudes`), todas con `rowsecurity = true`.

### Paso 2: agregar a cada persona
1. En la app, abre **Mi equipo → + Agregar persona**. Escribe su nombre y su correo. El sueldo y quién lo paga son opcionales y **solo los ves tú**.
2. En Supabase abre **Authentication → Users → Add user → Create new user**. Pon el **mismo correo**, una contraseña, y deja marcado **Auto Confirm User**.
3. Pásale el link de la app, su correo y su contraseña. Al entrar, la app la reconoce sola como parte de tu equipo y le abre su propia vista.

### Cómo queda protegido
- Tus datos (`mc_registros`) siguen siendo solo tuyos: ninguna regla deja que alguien del equipo los lea.
- La base de datos arma sola el "inventario del equipo" copiando solo estos datos: nombre, modelo, color, placa, kilometraje, cilindraje, fotos, papeles (SOAT, tecno, impuesto) y si está separada.
- Los sueldos viven en tus datos privados, nunca en las tablas del equipo.
- Solo tú puedes aprobar las solicitudes de venta y de compra.
- Si quitas el acceso a alguien (Mi equipo → editar → "Tiene acceso a la app"), deja de ver todo al instante y su historial se conserva.

### Comprobación rápida
```sql
select nombre, email, activo, user_id is not null as ya_entro from public.mc_equipo;
select count(*) from public.mc_inventario_equipo;  -- debe ser igual a tus motos + carros en inventario
```

---

## FASE 15: Metas del equipo con premios (`12_metas.sql`)

Agrega un solo campo (`metas`) a la configuración del equipo, para que tu equipo vea las metas y su avance en vivo. No cambia ni borra nada y se puede ejecutar más de una vez. Requiere haber ejecutado antes `11_equipo.sql`.

1. En Supabase abre **SQL Editor → New query**.
2. Pega todo el archivo `supabase/12_metas.sql` y pulsa **Run**.
3. Debe salir una fila: `metas | jsonb`.

Luego, en la app: **Mi equipo → Metas → Nueva meta**. Cada meta rige desde el mes en que la creas y se repite cada mes hasta que la termines; si la cambias, los meses anteriores quedan como estaban. Los bonos en dinero se suman solos a la nómina del mes en que se cumplen.

---

## FASE 16: Metas por dinero vendido (`13_metas_valor.sql`)

Agrega el campo `valor` (precio de la venta o compra) a las comisiones del equipo, para metas como "el primero que venda $100 millones gana un bono". Llena el valor de las comisiones que ya existen con el precio de su solicitud aprobada. No borra nada y se puede ejecutar más de una vez. Requiere `11_equipo.sql`.

1. En Supabase abre **SQL Editor**, borra lo que haya (Cmd + A, Borrar) y pega todo el archivo `supabase/13_metas_valor.sql`.
2. Pulsa **Run**. Debe salir una fila: `valor | numeric`.

Tipos de meta en la app (Mi equipo → Metas): **cada uno que llegue**, **solo el primero que llegue** (carrera: gana quien llegue antes según la fecha y hora en que se aprobó su venta) o **todo el equipo junto**; y cuenta **ventas**, **compras**, **ventas y compras** o **dinero vendido**.

---

## FASE 17: Avisos al celular con la app cerrada (`14_avisos.sql` + función `mc-push`)

Te llega una notificación como cualquier app cuando: alguien de tu equipo **entra a la app**, alguien te **pide aprobar** una venta o compra; y a tu equipo, cuando les **respondes**. Solo agrega tablas nuevas; no toca tus datos.

### Paso 1: la base de datos
1. **SQL Editor** → borra lo que haya (Cmd + A, Borrar) → pega todo `supabase/14_avisos.sql` → **Run**.
2. Debe salir una tabla con 3 filas (`mc_push_config`, `mc_push_log`, `mc_push_suscripciones`), todas `true`.

### Paso 2: la función que envía los avisos (igual que hiciste con PlacaLimpia)
1. En Supabase abre **Edge Functions** → **Deploy a new function** → **Via Editor**.
2. Nombre: **`mc-push`** (exactamente así).
3. Borra el código de ejemplo, pega **todo** `supabase/functions/mc-push/index.ts` y pulsa **Deploy**.
4. Deja activada **Verify JWT**. No hay que poner llaves ni secretos: la función crea sola sus llaves la primera vez.

### Paso 3: activarlos en cada celular
- **iPhone (iOS 16.4 o más nuevo):** la app tiene que estar instalada en la pantalla de inicio (Safari → Compartir → Agregar a inicio) y abierta desde ese ícono.
- **Android:** en Chrome o Samsung Internet (mejor también agregada a la pantalla de inicio).
- Dueño: **Mi equipo → Personas → Avisos al celular → Activar avisos**. Llega un aviso de prueba.
- Equipo: **Perfil → Avisos al celular → Activar avisos**.

En esa misma pantalla el dueño puede activar **Face ID o huella para aprobar** (en cada dispositivo).

---

## FASE 18: Perfiles del equipo más seguros (`15_perfiles_equipo.sql`)

Activa: **eliminar** a alguien del equipo (pierde el acceso al instante, su historial se conserva y se puede restaurar), **aprobar las fotos** que tu equipo quiera cambiar, y que cada persona vea de sus compañeros solo nombre, cargo y foto (ya no sus correos ni celulares). Solo agrega columnas y reglas; no borra nada.

1. **SQL Editor** → **+** (pestaña nueva y vacía) → pega todo `supabase/15_perfiles_equipo.sql` → **Run**.
2. Debe salir una tabla con 3 filas: `eliminado`, `foto_pedida`, `foto_pendiente`.
3. Se puede ejecutar más de una vez sin problema.

---

## FASE 19: Aviso "Hicimos una actualización" al celular del equipo (opcional)

Cuando la app tiene algo nuevo o importante, cada persona ve al abrirla la ventana **"Hicimos una actualización"** (eso ya funciona sin hacer nada). Para que además a tu equipo le llegue la **notificación al celular**, aunque tenga la app cerrada, vuelve a instalar la función `mc-push` con el código nuevo:

1. Supabase → **Edge Functions** → abre **`mc-push`** → pestaña **Code**.
2. Borra todo (Cmd + A, Borrar), pega **todo** `supabase/functions/mc-push/index.ts` y pulsa **Deploy**.

El aviso se envía una sola vez por actualización, la primera vez que tú abres la app nueva. Los cambios pequeños no envían nada.

---

## FASE 20: Privacidad del equipo (`16_privacidad_equipo.sql`)

Cierra dos cosas que tu equipo podía alcanzar sin verlas en pantalla: **las fotos que no son de vehículos** (comprobantes de pago de cuentas cobradas, fotos de metas) y **el precio de venta de cada comisión de los demás**. También deja que cada persona vuelva a sus **iniciales** sin pedirte permiso. No borra nada.

1. Si no has corrido `15_perfiles_equipo.sql`, córrelo primero (SQL Editor → **+** → pegar → **Run**).
2. **SQL Editor** → **+** → pega todo `supabase/16_privacidad_equipo.sql` → **Run**.
3. Debe salir una tabla con 3 filas: `mc_equipo_comisiones`, `mc_equipo_valor_mes`, `mc_mi_foto_quitar`.

Opcional: vuelve a desplegar `mc-push` con el código nuevo para que, si un celular no recibe el aviso de prueba, la app diga el motivo exacto.

## FASE 21: Mensaje al equipo y clientes del equipo (`17_equipo_clientes.sql`)

Agrega el **mensaje fijo para tu equipo** y la lista de **clientes que atiende cada persona**. Cada quien ve solo sus clientes; tú ves los de todos; los compañeros solo saben que "Luis la está ofreciendo", nunca el nombre ni el teléfono del cliente de otro. No borra nada.

1. **SQL Editor** → **+** → pega todo `supabase/17_equipo_clientes.sql` → **Run**.
2. Debe salir una tabla con 3 filas: `aviso`, `mc_clientes_equipo`, `mc_cliente_guardar`.

## FASE 22: Avisos de mensajes al celular (volver a desplegar `mc-push`)

Para que el mensaje que escribes le llegue al celular a tu equipo, vuelve a desplegar la función con el código nuevo:

1. Supabase → **Edge Functions** → `mc-push` → **Code**.
2. Borra todo, pega el contenido de `supabase/functions/mc-push/index.ts` y toca **Deploy**.

Sin este paso el mensaje igual aparece fijo en la app de tu equipo; solo no les suena en el celular.

## FASE 23: Pagos en efectivo confirmados por tu secretaria (`18_pagos_secretaria.sql` + función `tv-secretaria`)

En **Traspasos → Pagos en efectivo** registras el dinero que le entregas a tu secretaria (o a quien te hace los trámites). Ella lo confirma desde su celular, en su propio enlace (`secretaria.html`), con **su clave de 6 números** (la crea ella; tú nunca la ves) o con **Face ID / huella**. Cada pago confirmado queda con **número de recibo, fecha, hora y cómo lo confirmó**, y nadie lo puede cambiar ni borrar. Si ella no lo recibió, lo marca y tú lo ves. La app te avisa si vas a pagar dos veces el mismo trámite. Ella **no** entra a MotoContable ni a Traspasos: solo ve sus pagos. Solo agrega tablas nuevas; no toca tus datos.

### Paso 1: la base de datos
1. **SQL Editor** → **+** (pestaña nueva y vacía) → pega todo `supabase/18_pagos_secretaria.sql` → **Run**.
2. Debe salir una tabla con 5 filas (`tv_pagos`, `tv_tram_eventos`, `tv_tram_llaves`, `tv_tram_retos`, `tv_tramitadores`), todas `true`, y la lista de funciones.
3. Se puede ejecutar más de una vez sin problema.

### Paso 2: la función que verifica Face ID / huella (igual que `mc-push`)
1. Supabase → **Edge Functions** → **Deploy a new function** → **Via Editor**.
2. Nombre: **`tv-secretaria`** (exactamente así).
3. Borra el código de ejemplo, pega **todo** `supabase/functions/tv-secretaria/index.ts` y pulsa **Deploy**.
4. Deja activada **Verify JWT**. No hay que poner llaves ni secretos.

Sin este paso todo funciona con la clave de 6 números; solo Face ID / huella no se puede activar.

### Paso 3: darle acceso a ella
1. Abre **Traspasos** (con tu sesión iniciada) → **Pagos en efectivo** → **Dar acceso a mi secretaria**.
2. Escribe su nombre, su cédula y su celular → **Crear acceso** → **Enviar por WhatsApp**.
3. Ella abre el enlace, escribe su cédula, crea su clave y (si quiere) activa Face ID / huella.

### Cómo queda protegido
- La clave y la cédula se guardan **cifradas** (bcrypt): nadie puede leerlas, ni siquiera tú.
- 5 claves equivocadas → bloqueo de 15 minutos; 10 seguidas → bloqueo hasta que tú le permitas crear una clave nueva.
- Face ID / huella se comprueba **en el servidor** con el estándar de las llaves de acceso (WebAuthn): cada firma sirve una sola vez, para ese pago y desde tu página.
- Un pago confirmado o anulado queda **sellado en la base de datos**: ni la app ni nadie lo puede cambiar o borrar.
- Todo (clave creada, clave nueva permitida, enlace cambiado, pagos) queda en una **actividad** que ven los dos.
- Si se pierde el celular o se comparte el enlace: **Pagos en efectivo → Acceso → Cambiar enlace** (el anterior deja de funcionar).

---

## FASE 24: Notificaciones de los pagos en efectivo (`19_avisos_secretaria.sql` + volver a desplegar `tv-secretaria`)

Las notificaciones llegan **por el sistema de Traspasos, aparte de MotoContable** (con su propio ícono):
- **A ella:** cuando le registras un pago (“💵 Pago por confirmar: $380.000 · KTR45F”), cuando tocas **Recordarle** y un recordatorio diario a las **6:00 p. m.** si tiene pagos de más de un día sin confirmar. Al tocarla, se abre su página justo en ese pago.
- **A ti:** cuando ella confirma (“✅ Laura confirmó $380.000 · Recibo N.º 0004”), cuando dice que **no lo recibió**, cuando **olvidó su clave** y si un pago lleva **2 días** sin confirmar. Al tocarla, se abre Traspasos en **Pagos en efectivo**.
- La notificación solo muestra valor y placa: confirmar sigue pidiendo su clave o Face ID / huella. Si ella no tiene activadas las notificaciones, la app te ofrece WhatsApp como siempre.

### Paso 1: la base de datos
1. **SQL Editor** → **+** (pestaña nueva y vacía) → pega todo `supabase/19_avisos_secretaria.sql` → **Run**.
2. Debe salir una tabla con 4 filas (`tv_dueno_push`, `tv_push_config`, `tv_push_log`, `tv_tram_push`), todas `true`, y una línea **“Recordatorio diario activo (6:00 p. m.)”**.
3. Si en cambio dice **“falta activar pg_cron”**: Supabase → **Database** → **Extensions** → busca y activa **pg_cron** y **pg_net** → vuelve a ejecutar el mismo archivo. (Sin esto todo funciona, menos el recordatorio de las 6:00 p. m.)
4. Se puede ejecutar más de una vez sin problema.

### Paso 2: actualizar la función `tv-secretaria`
1. Supabase → **Edge Functions** → **tv-secretaria** → **Code**.
2. Borra todo, pega **todo** el nuevo `supabase/functions/tv-secretaria/index.ts` → **Deploy**.
3. Deja activada **Verify JWT**. No hay que poner llaves: la primera vez crea sola sus llaves de notificaciones.

### Paso 3: activarlas en tu celular (Traspasos)
- **iPhone:** abre Traspasos en Safari → **Compartir** → **Agregar a inicio**. Abre Traspasos **desde ese ícono**, inicia sesión → **Pagos en efectivo** → **Activar notificaciones** → **Permitir**.
- **Android / computador:** Traspasos → **Pagos en efectivo** → **Activar notificaciones** → **Permitir**.
- Te llega una de prueba. En **Acceso de …** ves “Tus notificaciones: Activas en este dispositivo” y el botón **Probar mis notificaciones**.

### Paso 4: que ella las active en su celular
- Ella abre su enlace → **Activar notificaciones** → **Permitir** (le llega una de prueba).
- En **iPhone** primero: **Compartir** → **Agregar a inicio**, y abrir **“Mis pagos”** desde ese ícono (la página se lo explica).
- En tu **Acceso de …** ves “Notificaciones de Laura: Activas en 1 dispositivo”. Desde ese momento, en cada pago pendiente aparece el botón **Recordarle** (se puede usar cada 30 minutos).

### Cómo queda protegido
- Solo la función `tv-secretaria` (con la llave de servicio) puede leer los celulares registrados y enviar notificaciones; la app no puede.
- Solo tú (con tu sesión) puedes avisarle o recordarle tus propios pagos; ella solo puede avisarte de sus propias respuestas, y cada aviso se envía una sola vez.
- Si cambias el enlace de ella, su celular anterior deja de recibir notificaciones.

## FASE 25: Resumen de la mañana, aviso de vehículos que llegan y “Recordarme después” (`20_avisos_traspasos.sql` + volver a desplegar `tv-secretaria`)

Todo llega **por el sistema de Traspasos, aparte de MotoContable**, a los celulares donde activaste las notificaciones (FASE 24).
- **☀️ Resumen de la mañana** (por defecto a las **7:00 a. m.**, hora de Colombia): cuántos trámites tienes pendientes, cuáles tienen 30 días o más, cuáles vuelven hoy de “en espera”, los vehículos recibidos de MotoContable y los pagos por confirmar. Al tocarlo se abre Traspasos en **Hoy**. Si no tienes nada pendiente, no llega.
- **📥 Llegó un vehículo para traspaso:** apenas MotoContable te envía un vehículo. Al tocarla se abre **Recibidos de MotoContable**.
- **Recordarme después:** en cada trámite pendiente (y en el aviso al entrar) puedes ponerlo **en espera** con un motivo (“Falta la firma del vendedor”…) y una fecha. Mientras tanto no sale en los avisos de atrasados; ese día vuelve a aparecer en **Hoy → Vuelven hoy** y en el resumen de la mañana.
- El **aviso grande al entrar** a la app quedó renovado: resumen del día con los números, la lista de lo que hay que atender primero y lo que vuelve hoy.

### Paso 1: la base de datos
1. **SQL Editor** → **+** (pestaña nueva y vacía) → pega todo `supabase/20_avisos_traspasos.sql` → **Run**.
2. Debe salir **“Resumen de la mañana activo”**. Si dice **“falta activar pg_cron”**: **Database** → **Extensions** → activa **pg_cron** y **pg_net** → vuelve a ejecutar el archivo.
3. Se puede ejecutar más de una vez sin problema.

### Paso 2: actualizar la función `tv-secretaria`
1. Supabase → **Edge Functions** → **tv-secretaria** → **Code**.
2. Borra todo, pega **todo** el nuevo `supabase/functions/tv-secretaria/index.ts` → **Deploy** (deja activada **Verify JWT**).

### Paso 3: elegir la hora
- Traspasos → **Ajustes** → **Notificaciones en el celular**: prende o apaga el resumen, elige la hora y si quieres el aviso de vehículos que llegan.
- Toca **Enviarme el resumen ahora** para ver cómo te llega.

### Cómo queda protegido
- La base de datos solo le dice a la función cuál registro llegó; la función vuelve a leer el vehículo con su llave de servicio y comprueba la clave secreta del cron. Nadie de afuera puede mandarte notificaciones falsas.
- Si la notificación de llegada falla por cualquier motivo, **nunca** bloquea que MotoContable te envíe el vehículo.

## FASE 26: Ver quién de tu equipo tiene los avisos activados (`21_avisos_equipo.sql`)

Agrega una función de solo lectura para que en la ficha de cada persona veas si tiene los avisos al celular activados y en qué celular. No borra nada.

1. **SQL Editor** → **+** → pega todo `supabase/21_avisos_equipo.sql` → **Run**.
2. Debe salir una fila con `mc_equipo_avisos`.

Sin este paso todo sigue funcionando; solo no verás el estado de los avisos de cada persona.

## FASE 27: Avisos del inventario al equipo (volver a desplegar `mc-push`)

Cuando agregas, vendes o retiras un vehículo, a tu equipo le llega un aviso al celular. Los avisos ahora esperan hasta 2 días: si el celular está apagado o sin señal, llegan al prenderlo. **No hay SQL nuevo.**

1. Supabase → **Edge Functions** → **mc-push** → **Code**.
2. Borra todo, pega **todo** el nuevo `supabase/functions/mc-push/index.ts` → **Deploy** (deja activada **Verify JWT**).

### Cómo queda protegido
- La app solo le dice a la función qué vehículo cambió; la función lo comprueba en tus propios registros (que sea tuyo, que de verdad entró o salió y que haya sido en las últimas 24 horas).
- Cada vehículo se avisa una sola vez al entrar y una al salir, aunque lo detecten la Mac y el iPhone.
- Cada persona puede apagar estos avisos en su app: **Avisos → Movimientos del inventario**.
