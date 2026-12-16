# Entrenamiento con Apple Watch

Los entrenamientos nuevos se ejecutan y se guardan en el iPhone. El Apple Watch puede iniciarlos y controlar la misma sesión. El proyecto requiere Xcode 27 y watchOS 27. El target de iPhone conserva su mínimo de iOS 26.5.

## Entrenamiento en el iPhone

- En Home → Entrenamiento → Iniciar entrenamiento, la sesión comienza en el iPhone. El control de cada tarjeta de ejercicio asigna el bloque actual o cambia el ejercicio en cola. La progresión, las finalizaciones y el historial se guardan en Workoutes.
- Home y la Live Activity usan la misma tarjeta para mostrar la selección, la serie activa, el descanso, la pausa y el cierre. Durante un descanso entre ejercicios con la cola vacía, la tarjeta muestra el tipo de descanso y la cuenta regresiva. Con un ejercicio en cola, también muestra el nombre y los datos del siguiente ejercicio.
- El reloj de la Live Activity sigue contando con el iPhone bloqueado. Si iOS suspende Workoutes al vencer el descanso, la tarjeta señala «Descanso terminado» y el iPhone calcula la etapa vigente desde la fecha límite al volver a ejecutar la app.
- Si el entrenamiento se inicia desde el Watch mientras el iPhone está en segundo plano, Workoutes crea la sesión al recibir el comando y muestra la Live Activity al volver al primer plano. Una Live Activity existente se puede actualizar en segundo plano.
- Al iniciar desde el iPhone, HealthKit puede despertar la app del Watch emparejado. Si el reloj se conecta más tarde, la medición comienza cuando recibe la sesión activa.
- Con los permisos de Salud, el Watch mantiene activo el entrenamiento al bajar la muñeca, vibra al cambiar de etapa y recoge el pulso y las calorías. Al finalizar, guarda el entrenamiento y sus muestras en Salud con el identificador de la sesión del iPhone. Las series y los ejercicios siguen guardándose en Workoutes.

## Uso en el Apple Watch

1. Instalar la app de iPhone y su companion `WorkoutesWatch` en el reloj emparejado. Abrir ambas para conectar. Si el iPhone ya está en entrenamiento, el Watch muestra su sesión al sincronizar.
2. En Home o Ajustes, abrir Entrenamiento → Editar estructura. Por defecto son cuatro bloques de ejercicio con dos minutos entre series y tres descansos de cinco minutos entre ejercicios.
3. Al pulsar iniciar, el Watch le pide al iPhone que inicie el entrenamiento. Mientras aparece “Choose an Exercise”, activar un ejercicio del catálogo del iPhone con su control habitual. Durante una serie o un descanso, ese mismo control permite elegir el ejercicio en cola para el siguiente bloque.
4. El Watch muestra el nombre, peso, repeticiones y serie actual. La cantidad de series viene del ejercicio seleccionado. La configuración se copia al seleccionar: editar el catálogo después no cambia un ejercicio ya en curso ni uno en cola. Durante el descanso entre bloques muestra también el ejercicio pendiente; el resto del tiempo se puede consultar en Details. Al llegar a su bloque se inicia automáticamente la primera serie y su cronómetro. La cola se guarda con el bloque de destino para sobrevivir a relanzamientos y retrocesos sin sobrescribir ejercicios ya asignados. El resumen del iPhone permite consultar o quitar la selección pendiente. Seleccionar requiere conexión en vivo y una sesión sin pausar; una cola ya confirmada se ejecuta aunque después se pierda la conexión. Si no quedan bloques vacíos, se informa de ello.
5. La pantalla principal del Watch muestra el ejercicio, el tiempo de la etapa y la duración total. Deslizar hacia la derecha abre los controles para pausar, avanzar, volver al bloque anterior, deshacer y terminar. Dos toques en la página principal también terminan la serie. Los controles requieren conexión con el iPhone.

   Previous Block vuelve al bloque anterior de la estructura. Si es un ejercicio completado, reabre solamente su última serie, conserva las anteriores y actualiza su estado de hecho en el iPhone. Si es un descanso, reinicia su duración completa. Se conservan las series ya registradas de bloques posteriores y se retoman al volver a ellos. No altera la duración total ni reinicia HealthKit; requiere que la sesión esté sin pausar. Undo Last Transition permite deshacer también este retroceso.
6. La última serie marca el ejercicio como hecho y crea una entrada en su historial. Luego comienza el siguiente bloque de la estructura; no se añade otro descanso entre series después de la última. Cada nuevo bloque de ejercicio espera una selección.
7. Al terminar los bloques, la sesión sigue registrando hasta pulsar Finish Training. Se puede indicar esfuerzo de 1 a 10 o terminar sin calificarlo. Terminar antes conserva las series completadas; un ejercicio incompleto no se marca como hecho.

El Watch usa la hora de fin del descanso que recibió del iPhone para vibrar y mostrar la siguiente serie o bloque, incluso si pierde la conexión durante el descanso. El cronómetro cuenta desde esa hora. Al reconectar, el reloj recupera la etapa confirmada por el iPhone.

Permite las notificaciones de Workoutes en el Watch para activar el aviso de respaldo «Descanso terminado». Si watchOS suspende la app, este aviso está programado para dos segundos después del fin del descanso. La vibración normal del entrenamiento cancela el aviso de respaldo.

## Live Activity de ejercicios individuales y del Apple Watch

La Live Activity usa el ejercicio activo, tanto si se inició desde el iPhone como si llegó desde el Watch. Iniciar o terminar un tracker genérico no cancela un ejercicio local que siga activo. Una selección real del Watch ocupa ese lugar y actualiza la misma tarjeta sin duplicarla ni crear un segundo registro local de series. Se conserva durante los descansos entre series, las pausas y la pérdida de conexión; un ejercicio en cola todavía no se considera activo. Se sincroniza al recibir snapshots, editar el catálogo y volver a primer plano. La app y los intents usan el mismo estado restaurado, y los botones de etapas antiguas se ignoran.

La presentación sigue sujeta al permiso de Live Activities del sistema. [ActivityKit permite actualizar y terminar actividades existentes en segundo plano, pero restringe el inicio de una nueva a primer plano, intents del sistema o notificaciones push](https://developer.apple.com/documentation/activitykit/activity). Si una selección recibida en segundo plano no puede iniciar una actividad nueva, la app lo reintenta al volver a primer plano y conserva el ejercicio activo sin alertas repetidas. Esta implementación no incorpora un servidor APNs.

## Sincronización

- El iPhone publica la última etapa y el plan juntos mediante WatchConnectivity. Los comandos del Watch se validan con la identidad y la revisión de la sesión. El reloj conserva la última vista confirmada al relanzarse y la actualiza al reconectar.

## Datos de sesiones anteriores iniciadas en el Watch

- `HKWorkoutSession` y `HKLiveWorkoutBuilder` usan fuerza tradicional en interior y los algoritmos de Apple. Se muestran pulso reciente, promedio y máximo, calorías activas y totales cuando están disponibles, zonas de pulso del sistema y recuperación al minuto cuando HealthKit ofrece una muestra correspondiente. No se inventan ceros ni estimaciones propias para datos ausentes.
- El builder guarda el entrenamiento y sus muestras en Salud. Workoutes conserva los resultados de las series, la estructura usada y el resumen de métricas recibido del Watch. Las muestras detalladas de sensores permanecen en HealthKit; este cambio no añade gráficas de pulso.
- Las zonas usan las API de watchOS 27. No se estiman VO₂ máximo ni recuperación cardiovascular longitudinal a partir de fuerza.
- El esfuerzo manual se guarda y relaciona con el entrenamiento mediante HealthKit. Su presentación en Fitness y el cálculo de carga dependen de Apple y de los permisos.
- El Watch sigue siendo la autoridad de las sesiones activas anteriores a esta actualización. Los snapshots permiten recuperar sus resultados al reconectar.
- Durante un entrenamiento real se usa también la conexión bidireccional de `HKWorkoutSession` mediante mirroring. El iPhone registra el receptor al iniciar y el Watch inicia o recupera el enlace junto con su sesión. Los controles están disponibles si HealthKit o WatchConnectivity permiten envío inmediato; recibir un snapshot diferido no se interpreta como confirmación de una conexión interactiva.
- Si falla el envío por HealthKit, se intenta WatchConnectivity con el mismo mensaje y el mismo identificador de comando. La revisión y la caducidad no se renuevan. La app del Watch reintenta el mirroring al volver a primer plano y durante el entrenamiento, con un mínimo de diez segundos entre intentos. Refresh vuelve a consultar el estado del enlace, incluso si el iPhone lo tenía marcado como desconectado.
- El canal de HealthKit se reserva para el estado actual; el historial en bloque sigue usando WatchConnectivity para respetar el límite de 100 KB por diez segundos del mirroring. El modo de simulador continúa usando WatchConnectivity.
- El identificador de sesión se usa como `HKMetadataKeySyncIdentifier`. El guardado conserva la identidad antes de añadir el esfuerzo; los reintentos no crean otra sesión. Las finalizaciones del catálogo usan un identificador por sesión y bloque. Los recibos de reconciliación impiden recrear historial borrado deliberadamente.
- La estructura y los resúmenes se guardan atómicamente en Application Support/Training/training.json de cada dispositivo. El backup existente del catálogo sigue incluyendo sus finalizaciones, pero no incluye este archivo de sesiones completas.
- Si Salud falla, se conserva el registro local y se ofrece reintentar. “Keep Local Record and Continue” permite abandonar explícitamente ese guardado pendiente y empezar otra sesión; el historial muestra el error. Una sesión de sensores que no se puede recuperar se marca como interrumpida, sin simular que continúa grabando.

## Verificación en hardware

Las pruebas automatizadas cubren la estructura genérica, cantidades variables de series, duración indefinida, descansos, pausas, deshacer, restauración, snapshots repetidos o antiguos y reconciliación del historial. Las pantallas de iPhone se capturan desde el simulador. La compilación puede verificarse sin firma:

```sh
xcodebuild -project Workoutes/Workoutes.xcodeproj -scheme Workoutes -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Workoutes/Workoutes.xcodeproj -scheme Workoutes -destination 'generic/platform=iOS' -configuration Release CODE_SIGNING_ALLOWED=NO build
```

Antes de usarlo en el gimnasio, validar con el Apple Watch SE real:

1. Autorizar Salud y comprobar pulso y calorías durante una sesión corta.
2. Seleccionar ejercicios de tres y cuatro series; verificar peso, repeticiones, doble toque y vibración con la pantalla activa y con el brazo bajado.
3. Probar pausa, deshacer la última serie, pérdida de conexión y relanzamiento de la app de Watch.
4. Terminar y confirmar una sola entrada de fuerza tradicional en Salud/Fitness, calorías, pulso y el esfuerzo indicado.
5. Mantener puesto el Watch tras terminar para verificar la disponibilidad de recuperación al minuto. Esta muestra puede tardar o no estar disponible.
6. Denegar permisos de lectura para verificar los datos ausentes y probar el reintento de guardado sin duplicados.
7. Iniciar desde el Watch fuera de la red Wi-Fi de casa, abrir el iPhone y seleccionar un ejercicio. Repetir tras bloquear y reabrir ambas apps y después de interrumpir temporalmente la conexión. Comprobar que se recuperan selección y controles, que no se duplican avances y que la sesión de Salud sigue siendo una sola. Esta validación del enlace real de HealthKit requiere instalar la versión actualizada en ambos dispositivos.

Un simulador no valida sensores, vibración, recuperación, cierre de anillos ni la presentación final de Fitness. La firma y los perfiles de HealthKit del target nuevo también se validan al instalarlo en el reloj.

## Permisos de Salud

Ambos targets incluyen `com.apple.developer.healthkit` y las descripciones de lectura/escritura. El iPhone implementa `applicationShouldRequestHealthAuthorization` para atender solicitudes de autorización que HealthKit derive desde la app compañera. Una solicitud completada no implica acceso concedido: se comprueba el permiso de escritura de entrenamientos antes de comenzar. No se puede consultar el permiso de lectura para deducir si fue denegado.

Si se denegó escribir entrenamientos, cambiarlo en Salud → perfil → Apps → Workoutes. Los comandos de inicio fallidos se recuerdan para que el mismo mensaje de WatchConnectivity no repita el aviso al cerrar «OK».

## Modo de prueba del simulador

Para probar sesiones nuevas, abrir ambas apps en un par emparejado e iniciar desde el iPhone y desde el Watch. En ambos casos, el historial se guarda en el iPhone y el progreso se refleja en el reloj.

Verificado el 12 de octubre de 2026 en iPhone 18 Pro + Apple Watch SE 3 de Device Hub: inicio desde iPhone, selección durante la sesión, nombre/peso/repeticiones/series en Watch, doble toque, avance automático tras dos minutos, restauración del descanso al relanzar ambas apps, tres series que marcan el ejercicio como hecho, siguiente bloque genérico y cierre con historial local identificado como preview. Pasaron 21 pruebas de entrenamiento y las compilaciones Debug para simuladores y Release para dispositivos. La autorización y el registro real de sensores siguen pendientes de validación en hardware.

El 16 de octubre el usuario informó de una primera ejecución correcta en hardware y de una segunda sesión que llegó al iPhone con pulso y calorías, pero cuyos controles quedaron bloqueados por el estado de WatchConnectivity. Se añadió mirroring de HealthKit, reconexión y fallback entre canales inmediatos. Pasaron 83 pruebas en iOS Simulator, incluidas cuatro de selección sin WatchConnectivity, reintento con identidad conservada y fallo sin dejar acciones en cola. La corrección del enlace de HealthKit requiere una nueva prueba con esta versión instalada en ambos dispositivos físicos.

El 23 de octubre se verificaron en un simulador Apple Watch SE 3 de 44 mm las dos páginas verticales, el acceso lateral a controles y el regreso por deslizamiento, el retroceso a un descanso, la reapertura de la última serie de un ejercicio completado y el avance por doble toque. Pasaron cinco pruebas de retroceso, conservación de series, restauración y reconciliación del historial sin duplicados. Estas comprobaciones de interfaz usan una sesión local de ejemplo identificada como preview; no validan sensores ni vibración.
