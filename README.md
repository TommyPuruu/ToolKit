# ToolKit

<p align="center">
  <img src="docs/icon-light.png" width="180" alt="Icona di ToolKit, aspetto chiaro">
  <img src="docs/icon-dark.png" width="180" alt="Icona di ToolKit, aspetto scuro">
</p>

<p align="center">
  <a href="https://github.com/TommyPuruu/ToolKit/releases/latest/download/ToolKit.dmg"><b>Scarica ToolKit per macOS (DMG)</b></a><br>
  macOS 15 o successivo · Apple Silicon e Intel
</p>

**ToolKit** è un'app nativa per macOS che riunisce in un'unica finestra gli strumenti che di solito richiedono tante app diverse: pulisce il Mac, alleggerisce i file, converte fra **219 formati**, trasforma le immagini in vettoriale, scarica video e analizza i colori.

Lavora **sul tuo Mac, senza caricare i tuoi file da nessuna parte**: Internet serve solo per scaricare i video. Prima di eliminare o modificare qualcosa ti mostra sempre cosa farà e aspetta la tua conferma, e quando la chiudi non resta nessun processo attivo. Scritta in Swift 6 e SwiftUI.

<p align="center">
  <img src="docs/panoramica.png" width="80%" alt="Panoramica dell'app">
  <img src="docs/pulizia.png" width="49%" alt="Spazzatura di sistema: risultati dell'analisi">
  <img src="docs/vettoriale.png" width="49%" alt="Da foto a vettoriale: confronto fra originale e risultato">
  <img src="docs/convertitore.png" width="49%" alt="Convertitore universale">
  <img src="docs/colori.png" width="49%" alt="Colori: ruota, valori e armonie">
</p>

<p align="center"><sub>Schermate con dati d'esempio.</sub></p>

## Cosa fa

| | |
|---|---|
| **Pulizia** | Trova cache, log, residui di Xcode, allegati di Mail, cestini e file grandi o vecchi. Elimina solo ciò che confermi. |
| **Alleggerimento** | Riduce foto, PDF, documenti, audio e video senza perdita di qualità, mantenendo il formato originale. |
| **Archivi** | Crea ed estrae ZIP, 7Z, TAR, DMG, ISO e altri. |
| **Convertitore** | Immagini, video, audio, documenti, ebook, dati, 3D e altro. Gli originali non vengono mai modificati; alcuni formati specialistici richiedono strumenti esterni gratuiti. |
| **Da foto a vettoriale** | Trasforma foto, loghi e disegni in SVG, PDF o EPS. |
| **PDF** | Unisce, divide e comprime. |
| **Scarica video** | Video, audio e sottotitoli da YouTube, nella qualità che scegli. Tutto incluso, niente da installare. |
| **Colori** | Ruota, esagoni, contagocce, armonie e ogni valore del colore, da HEX a OKLCH. |
| **Sistema** | Memoria e processi, e il blocco della tastiera per pulire fisicamente il Mac. |

## Installazione

Apri il DMG e trascina ToolKit in Applicazioni. L'app non è autenticata da Apple: al primo avvio macOS la blocca. Vai in Impostazioni di Sistema › Privacy e sicurezza e premi «Apri comunque».

## Architettura

```mermaid
flowchart TB
    subgraph App["App · Window singola (Scene `Window`, nessuna sottofinestra)"]
        Root["RootView · NavigationSplitView<br/>Sidebar ricercabile + Detail"]
        Sheet["ConfirmationSheetView<br/>(sheet dentro la finestra)"]
    end
    subgraph Core
        Guard["FileSystemGuard<br/>SIP · Keychain · /System · iCloud"]
        Gate["ConfirmationGatekeeper<br/>ActionPlan → ApprovedPlan"]
        Op["FileOperator<br/>unico punto che modifica il disco"]
        Priv["PrivilegedExecutor<br/>osascript una tantum, nessun helper"]
        Sched["ThermalAwareTaskScheduler<br/>P/E-core · batteria · Low Power · termica"]
        Perm["PermissionManager + FolderAccessStore"]
    end
    subgraph M1["Modulo 1 · Junk Cleaner"]
        Scanners["Cache · Log · Xcode · Preferenze · Lingue · Binari universali<br/>Mail · Cestini · File grandi · RAM/processi · Media ottimizzabili"]
    end
    subgraph M2["Modulo 2 · Compressore lossless"]
        Engine["InPlaceOptimizerEngine"] --> Strategies["JPEG · PNG · TIFF/HEIC · SVG · PDF · OOXML/ODF/EPUB · WAV · FLAC · MP4/MOV · MKV"]
        Arch["ArchiveEngine · ZIP · 7Z · TAR.* · DMG · ISO · GMA · VPK · BSP"]
    end
    subgraph M3["Modulo 3 · Convertitore"]
        Registry["ConversionRegistry"] --> Native["Motori nativi<br/>ImageIO · AVFoundation/VideoToolbox · PDFKit · AppKit Text · WebKit · ModelIO/SceneKit"]
        Registry --> Adapter["LocalToolAdapter<br/>FFmpeg · LibreOffice · Pandoc · Calibre · GDAL · …"]
        Catalog["FormatCatalog · 219 formati · MIME/UTType"]
    end
    subgraph M4["Modulo 4 · Scarica video"]
        Downloader["VideoDownloader<br/>informazioni · qualità · sottotitoli · avanzamento"] --> Embedded["EmbeddedHelpers<br/>yt-dlp · FFmpeg · QuickJS inclusi nell'app"]
    end
    Root --> M1 & M2 & M3 & M4
    M1 & M2 -->|ActionPlan| Gate --> Sheet --> Gate -->|ApprovedPlan| Op --> Guard
    Op --> Priv
    M1 & M2 & M3 --> Sched
```

Regola del consenso, garantita dai tipi: `FileOperator.execute` accetta solo un `ApprovedPlan`, il cui inizializzatore è `fileprivate` a `ConfirmationGatekeeper` e viene creato solo dal pulsante di conferma. Prima di ogni operazione, il percorso viene ricontrollato da `FileSystemGuard`. Il convertitore crea sempre file nuovi e non sovrascrive mai gli originali.

## Scarica video

Incolli un link di YouTube e l'app mostra copertina, titolo, autore, descrizione, durata, visualizzazioni e mi piace. Si scelgono poi contenuto (video, solo audio, solo sottotitoli), formato e qualità fra quelle che il video offre davvero. La finestra di salvataggio propone `titolo.estensione` in Download.

- È l'unica parte dell'app che usa Internet, e solo su richiesta.
- yt-dlp, FFmpeg (build LGPL compatta) e QuickJS sono dentro l'app: chi la scarica non installa nulla. `Tools/build-helpers.sh` li prepara da sorgenti ufficiali con SHA-256 fissato; licenze in `Contents/Resources/Helpers/Licenze`.
- "Aggiorna motore" scarica l'ultima versione ufficiale di yt-dlp e la usa solo se il checksum corrisponde.
- Il link viene ridotto all'identificativo del video prima di arrivare alla riga di comando.
- Nessun aggiramento di DRM, video privati o a pagamento. Scarica solo contenuti tuoi, con licenza libera o per cui hai il permesso.

## Da foto a vettoriale

Trasforma foto, loghi e disegni in SVG, PDF o EPS, tutto in locale e senza componenti esterni. Quattro stili (Logo, Illustrazione, Foto, Bianco e nero), numero di colori, dettaglio, morbidezza delle curve e rimozione dello sfondo, con confronto prima/dopo e vista dei contorni.

- I colori vengono ridotti in OKLab; i bordi fra due zone sono tracciati una volta sola e condivisi, quindi non restano fessure né sovrapposizioni.
- Ogni bordo è diviso agli angoli e approssimato con linee e curve di Bézier; le immagini piccole vengono ingrandite prima, per avere bordi precisi.
- Le zone sono a colore pieno: una fotografia diventa in stile poster, le sfumature non vengono ricostruite. Le scritte diventano forme, non testo modificabile.
- Verifica: `ToolKit --selftest-vector <cartella> [immagine]` (solo Debug).

## Struttura

```
Sources/
  App/            ToolKitApp (Window singola, AppDelegate, AppModel), DebugSelfTest (solo Debug)
  Core/
    Navigation/   Tool (strumenti + SF Symbols), RootView (split view, router, sheet)
    Security/     FileSystemGuard, ConfirmationGatekeeper, FileOperator, PrivilegedExecutor,
                  CodeSignInspector, PermissionManager (+ FolderAccessStore)
    Performance/  ThermalAwareTaskScheduler
    Formats/      Zlib, ZipArchive (lettore/scrittore ZIP nativo)
    Support/      ProcessRunner, ProcessStreamer, EmbeddedHelpers, FileUtilities (fts sizer), LocalToolLocator
  Modules/
    JunkCleaner/        scanner, view model, viste (Panoramica, sezioni, File grandi, Memoria, Permessi)
    LosslessCompressor/ engine + strategie, ArchiveEngine, viste
    UniversalConverter/ FormatCatalog, ConversionRegistry, motori nativi, LocalToolAdapter, viste
    Vectorizer/         Vectorizer (colori, zone, bordi, curve), VectorDrawing (SVG, PDF, EPS), view model, vista
    VideoDownloader/    modelli e scelta delle tracce, VideoDownloader (yt-dlp), view model, vista
  UI/Components/  DropZone, FilePreviewRow, ProgressRingView, SectionCard, ConfirmationSheetView
```

## Colori

Ruota, tavolozza a esagoni e rettangolo saturazione/luminosità, più il contagocce di sistema per prendere un colore da qualsiasi punto dello schermo. Cursori HSB, RGB, HSL e CMYK, opacità, campo HEX/`rgb()`, armonie e colori recenti. Per ogni colore mostra HEX, RGB, HSB, HSL, HWB, CMYK, Lab, LCH, OKLab, OKLCH, XYZ, Display P3, luminanza, contrasto WCAG, temperatura, nome CSS più vicino e il codice per CSS, SwiftUI, NSColor e UIColor. Verifica delle formule: `ToolKit --selftest-colors` (solo Debug).

## Pulizia

Per pulire fisicamente il Mac: blocca tutti i tasti (lettere, modificatori, tasti funzione, volume, luminosità e tasti multimediali) con un event tap di sistema e copre ogni schermo di nero o di bianco. Si sblocca tenendo premuto per 3 secondi il pulsante sullo schermo o allo scadere del timer di sicurezza; chiudendo l'app la tastiera torna subito attiva. Richiede il permesso Accessibilità. Verifica: `ToolKit --selftest-cleaning` (solo Debug).

## Build

```bash
cp local.env.example local.env  # Team ID per la firma (e percorso di Xcode se non standard)
./build.sh                      # xcodegen + xcodebuild Debug
                                # la prima volta compila anche i componenti inclusi (circa 3 minuti)
./make-dmg.sh                   # build Release firmata + ToolKit.dmg nella cartella superiore
./make-share-dmg.sh             # copia anonima da condividere: firma generica, nessun dato personale
```

Verifica end-to-end dei motori (solo Debug): genera file campione, li converte e li rilegge, crea ed estrae archivi, testa le regole del guard ed esegue una scansione in sola lettura.

```bash
build.noindex/DerivedData/Build/Products/Debug/ToolKit.app/Contents/MacOS/ToolKit --selftest /tmp/toolkit-test --video "/System/Library/Wallpapers/.default/Golden Gate.mov"
```

Prova del download su YouTube (usa Internet):

```bash
build.noindex/DerivedData/Build/Products/Debug/ToolKit.app/Contents/MacOS/ToolKit --selftest-download /tmp/toolkit-download
```

## Limiti dichiarati

- **YouTube**: cambia spesso e può limitare le richieste, soprattutto per i sottotitoli tradotti automaticamente. L'app ritenta da sola e poi lo segnala.

- **Strumenti esterni opzionali**: i formati specialistici (WebM e AV1 in uscita, Office legacy, ebook Kindle, CAD DWG, GIS, WOFF2, FBX…) richiedono strumenti locali installati dall'utente; l'app indica per ognuno il comando `brew`. FFmpeg è incluso in versione compatta (MP3, Opus, MKV, AVI, H.264 hardware); se ne trova una completa installata, l'app usa quella.
- **Non realizzabili offline senza Hancom**: output HWPX e HWP. HWP si legge tramite LibreOffice o pyhwp.
- **EOT e FON**: non supportati.
- **Live Photo**: le coppie HEIC+MOV vanno importate insieme in Foto.
- **PhotoKit** non permette alle app di terze parti di svuotare "Eliminati di recente": l'app apre Foto. Allo stesso modo il Cestino di Mail va svuotato da Mail, per non corrompere l'indice.
- **Video**: l'opzione "HEVC percettivamente identico" ricodifica e non è bit-exact. È disattivata di default e segnalata nel riepilogo.
- **App Sandbox disattivata**: un pulitore di sistema deve leggere `~/Library/Caches`, `/Library/Logs` e altri percorsi simili. Hardened Runtime resta attivo.

## Licenza

© 2026 TommyPuruu. Tutti i diritti riservati. Puoi scaricare e usare l'app gratuitamente e leggere il codice, ma non copiarlo, modificarlo, ridistribuirlo o venderlo senza permesso scritto. I componenti di terzi mantengono le loro licenze. Testo completo in [LICENSE](LICENSE).
