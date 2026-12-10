# ToolKit

Suite nativa macOS (Swift 6 + SwiftUI, macOS 15+) in un'unica finestra: Junk Cleaner, compressore lossless "in-place" e convertitore universale offline.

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
    Root --> M1 & M2 & M3
    M1 & M2 -->|ActionPlan| Gate --> Sheet --> Gate -->|ApprovedPlan| Op --> Guard
    Op --> Priv
    M1 & M2 & M3 --> Sched
```

Regola del consenso, garantita dai tipi: `FileOperator.execute` accetta solo un `ApprovedPlan`, il cui inizializzatore è `fileprivate` a `ConfirmationGatekeeper` e viene creato solo dal pulsante di conferma. Prima di ogni operazione, il percorso viene ricontrollato da `FileSystemGuard`. Il convertitore crea sempre file nuovi e non sovrascrive mai gli originali.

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
    Support/      ProcessRunner, FileUtilities (fts sizer), LocalToolLocator
  Modules/
    JunkCleaner/        scanner, view model, viste (Panoramica, sezioni, File grandi, Memoria, Permessi)
    LosslessCompressor/ engine + strategie, ArchiveEngine, viste
    UniversalConverter/ FormatCatalog, ConversionRegistry, motori nativi, LocalToolAdapter, viste
  UI/Components/  DropZone, FilePreviewRow, ProgressRingView, SectionCard, ConfirmationSheetView
```

## Build

```bash
cp local.env.example local.env  # Team ID per la firma (e percorso di Xcode se non standard)
./build.sh                      # xcodegen + xcodebuild Debug
./make-dmg.sh                   # build Release firmata + ToolKit.dmg nella cartella superiore
```

Verifica end-to-end dei motori (solo Debug): genera file campione, li converte e li rilegge, crea ed estrae archivi, testa le regole del guard ed esegue una scansione in sola lettura.

```bash
build/DerivedData/Build/Products/Debug/ToolKit.app/Contents/MacOS/ToolKit --selftest /tmp/toolkit-test --video "/System/Library/Wallpapers/.default/Golden Gate.mov"
```

## Limiti dichiarati

- **Strumenti esterni opzionali**: i formati specialistici (MKV/WebM/AV1, MP3, Office legacy, ebook Kindle, CAD DWG, GIS, WOFF2, FBX…) richiedono strumenti locali installati dall'utente; l'app indica per ognuno il comando `brew`. Il bundle non li include (licenze e dimensioni), ma `LocalToolLocator` li cerca prima in `Contents/Helpers`.
- **Non realizzabili offline senza Hancom**: output HWPX e HWP. HWP si legge tramite LibreOffice o pyhwp.
- **EOT e FON**: non supportati.
- **Live Photo**: le coppie HEIC+MOV vanno importate insieme in Foto.
- **PhotoKit** non permette alle app di terze parti di svuotare "Eliminati di recente": l'app apre Foto. Allo stesso modo il Cestino di Mail va svuotato da Mail, per non corrompere l'indice.
- **Video**: l'opzione "HEVC percettivamente identico" ricodifica e non è bit-exact. È disattivata di default e segnalata nel riepilogo.
- **App Sandbox disattivata**: un pulitore di sistema deve leggere `~/Library/Caches`, `/Library/Logs` e altri percorsi simili. Hardened Runtime resta attivo.
