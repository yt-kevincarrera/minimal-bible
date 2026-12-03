# Versiones bíblicas y actualizaciones

La lectura y la búsqueda funcionan sin conexión una vez instalada la edición. El catálogo se consulta desde el botón con el nombre de la versión activa. Las actualizaciones del texto descargan únicamente los libros modificados. Una descarga interrumpida retoma los libros ya verificados.

## Preparar el catálogo bíblico

Guarda las fuentes autorizadas fuera del repo. El importador acepta un JSON por edición con claves de libro canónicas del 1 al 66, o los nombres descritos en [Datos bíblicos](../assets/data/README.md). Cada libro contiene un mapa de capítulos y cada capítulo un mapa de versículos.

Desde la versión 1.3, una clave como `"1-3"` identifica un pasaje que abarca esos tres versículos. Publica estas ediciones en `bibles-ranges.json`. Los instaladores anteriores consultan `bibles.json`, que conserva las ediciones con versículos individuales. Adjunta ambos catálogos a cada nueva release de la app.

En una carpeta privada, crea `bible-sources.json` junto al texto de cada edición habilitada. Usa el aviso exacto que autorizó su editorial.

```json
{
  "editions": [
    {
      "id": "reina-valera-1960",
      "name": "Reina-Valera 1960",
      "credit": "<aviso editorial aprobado>",
      "source": "reina-valera-1960.json"
    },
    {
      "id": "nueva-traduccion-viviente",
      "name": "Nueva Traducción Viviente",
      "credit": "<aviso editorial aprobado>",
      "source": "nueva-traduccion-viviente.json"
    }
  ]
}
```

Dios Habla Hoy de 66 libros, Traducción en Lenguaje Actual y Nueva Versión Internacional se añaden al mismo archivo con sus fuentes y avisos correspondientes. Conserva el mismo identificador si luego corriges el texto. Usa `--bundle reina-valera-1960` para que la distribución arranque directamente con esa edición, incluso sin red. El catálogo muestra las ediciones adicionales y conserva la que elija el lector.

```powershell
py -B tools/prepare_bible_catalog.py C:/Privado/Biblia/bible-sources.json --out distribution/bible --bundle reina-valera-1960
```

Sube primero `books/` y al final `bibles.json`. Sirve ambos por HTTPS desde el mismo origen, sin redirecciones. Si sirves la app web desde otro origen, habilita el acceso cruzado al catálogo y a los libros. La carpeta `distribution/` y los archivos de la edición preinstalada están ignorados por Git.

## Preparar una actualización de la app

El actualizador integrado sirve para la distribución directa en Android. El primer paquete con esta función se instala completo. En adelante, Ajustes muestra un punto cuando el canal anuncia una actualización compatible. El instalador de Android confirma el cambio. Si la versión publicada no tiene una descarga parcial para ese paquete exacto, la pantalla ofrece la descarga completa.

Hasta la 1.3.0, La Biblia se firmó con la clave de depuración de Android. Desde la 1.3.1 usa su propia clave de publicación y un linaje de firma que prueba el cambio, así que las instalaciones anteriores se actualizan sin perder datos. Señala el archivo de propiedades con la variable de entorno `BIBLE_SIGNING_PROPERTIES`. Ese archivo externo contiene `storeFile`, `storePassword`, `keyAlias` y `keyPassword` de la clave nueva, y además `lineageFile`, `previousStoreFile`, `previousKeyAlias` y `previousStorePassword`. Las rutas relativas se resuelven desde el archivo de propiedades.

Con `lineageFile`, `tools/build_apk.ps1` vuelve a firmar cada APK con `apksigner`. Android 6 a 8 siguen viendo la clave anterior, que no entiende la rotación. Android 9 o posterior ve la clave nueva y el linaje, que no deja volver a la clave anterior. Conserva juntos la clave nueva, el linaje y la clave anterior mientras la app admita Android 8 o anterior: sin ellos no se puede publicar una actualización. El actualizador integrado acepta una actualización con la misma firma o con un linaje que incluye la firma instalada. En Android 9 o posterior, el actualizador de la 1.3.0 solo admite la misma firma, así que esas instalaciones reciben la 1.3.1 desde Kevin Store o con el APK completo.

```powershell
./tools/build_apk.ps1 -BibleCatalogUrl 'https://example.org/bible/bibles.json' -AppUpdatesUrl 'https://example.org/app/updates.json' -BuildName '1.1.0' -BuildNumber 1002
```

Guarda los paquetes firmados que ya distribuiste. Arma un archivo privado `app-release.json` con un destino por arquitectura y los paquetes base admitidos. En `versionCode` escribe el código real que reporta el paquete de esa arquitectura al inspeccionarlo con `apkanalyzer manifest version-code`.

```json
{
  "version": "1.1.0",
  "targets": [
    {
      "abi": "arm64-v8a",
      "versionCode": 1002,
      "apk": "LaBiblia-1.1.0-arm64-v8a.apk",
      "bases": ["LaBiblia-1.0.0-arm64-v8a.apk"]
    }
  ]
}
```

```powershell
py -B tools/prepare_app_update.py C:/Privado/Biblia/app-release.json --out distribution/app
```

Sube primero `apk/` y publica `updates.json` al final. Sirve los binarios sin compresión adicional y con soporte para solicitudes de rango. El cliente aprovecha el rango para retomar la descarga en el byte que alcanzó. El generador omite las descargas parciales que quedarían tan grandes como el paquete completo.

Para GitHub Releases, añade `--github-release OWNER/REPO` al generador de actualizaciones. Adjunta los archivos que genera en el directorio de salida al release correspondiente a `vX.Y.Z`. Configura `AppUpdatesUrl` con la URL del repositorio seguida de `/releases/latest/download/updates.json`. Los enlaces a los binarios quedan fijados al tag para que una descarga guardada se pueda reanudar después de publicar una versión posterior.

La descarga de la app sigue en Android mientras la pantalla esté apagada. El teléfono puede aplazar la red o detener el servicio por sus propias restricciones. Al volver a la app puedes recuperar el avance guardado. Pausar conserva los bytes y cancelar los descarta. Si el usuario concede permiso para mostrar notificaciones, puede seguir el avance desde la notificación del sistema.
