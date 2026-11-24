# BrightSync — Audit di sicurezza e privacy

Sintesi: **app locale, nessuna rete, nessuna raccolta dati. Una autorizzazione
obbligatoria (Accessibilità) più due opzionali (Automazione, Localizzazione),
tutte usate in modo strettamente limitato.** Tutte le affermazioni sotto sono
verificabili dai sorgenti in questo pacchetto.

## Permessi richiesti

| Permesso | Perché | Ambito |
|----------|--------|--------|
| **Accessibilità** | ricevere i media-key luminosità della tastiera (F14/F15 non ne hanno bisogno) | un solo `CGEventTap` |
| **Automazione → System Events** | switch tema chiaro/scuro | un solo comando AppleScript fisso |
| **Localizzazione** *(opzionale)* | calcolare alba/tramonto per il caldo automatico | richiesta **solo** se scegli la modalità "Alba/tramonto" |

Niente root, niente helper/daemon, niente kernel extension. L'app gira come
utente normale. Automazione e Localizzazione sono **opzionali**: servono solo a
funzioni specifiche (switch tema / caldo su alba-tramonto); se le neghi, tutto il
resto continua a funzionare. La posizione è usata **solo** in locale per il
calcolo astronomico (`BSSolar`), **non** lascia il dispositivo (l'app non ha
rete) ed è memorizzata in cache come due numeri (lat/long) in `NSUserDefaults`.

## Privacy della tastiera (punto chiave)

Una app che "intercetta la tastiera" merita attenzione. Verifica onesta:

- L'event tap è registrato **solo** su `NSEventTypeSystemDefined` (i tasti
  multimediali): non riceve i `keyDown`, quindi non vede le lettere né gli altri
  tasti normali.
- I tasti **F14/F15** (che alcune tastiere mandano al posto dei media-key luminosità)
  non passano dal tap: sono due **scorciatoie globali** registrate con
  `RegisterEventHotKey`, senza modificatori. macOS consegna all'app solo quei due
  tasti, anche quando l'input sicuro è attivo; con un modificatore (Cmd/Ctrl/Opt/Shift)
  il tasto non corrisponde alla scorciatoia e passa normalmente. Senza modificatori,
  invece, F14/F15 sono riservati all'app: le altre app non li ricevono.
- **Cosa fa l'app con gli eventi del tap**: legge **solo** il codice del media-key e
  agisce **solo** sui codici luminosità (`NX_KEYTYPE_BRIGHTNESS_UP/DOWN`, 2/3), che
  consuma (ritorna `NULL`). **Ogni altro evento è restituito invariato** (`return event`).
- **Log**: l'app scrive nel log di sistema (`os_log`, subsystem `com.local.brightsync`,
  categoria `tap`) solo eventi di stato del tap e la **direzione** di un tasto
  luminosità («su/giù», «F14/F15»). Nessun altro tasto viene registrato.
- **Garanzia strutturale**: l'app non ha codice di rete (vedi sotto), quindi niente
  può lasciare la macchina.

(Riferimento: `BSEventTap.m`, funzioni `tapCallback`, `hotKeyHandler` e `registerHotKeys`.)

## Switch tema chiaro/scuro

Lo switch esegue **un unico comando AppleScript fisso** (`set dark mode to
true/false` su *System Events*), via `osascript` **in un processo separato e in
background** (così il prompt Automazione non blocca il main thread). **Non** esegue
script arbitrari: l'unico valore interpolato è il booleano on/off, quindi nessun
rischio di injection. Richiede l'autorizzazione **Automazione** (macOS chiede
conferma la prima volta).

## Rete e dati

- **Nessuna chiamata di rete.** Nessun `URLSession`/`CFNetwork`/socket nel codice
  dell'app. Niente telemetria, analytics o auto-update.
- **Nessuna raccolta dati.** La persistenza è in `NSUserDefaults`, locale, e
  contiene le impostazioni dell'app: `brightness`, `warmth`, `contrast`,
  `sharpness`, `steps`, `useDDC`, `autoWarmthMode`, `nightKelvin`, `warmStartHour`,
  `warmEndHour`, `autoBrightnessMode`, `nightBrightness`. **Unico dato di
  contesto**: se usi la modalità *Alba/tramonto*, la posizione viene messa in cache
  come due numeri (`latitude`, `longitude`) — vedi sopra. Viene **rimossa** quando
  nessuna modalità auto la usa più o se neghi il permesso. Nessun altro dato personale.
- **Accesso a file** limitato a: `NSUserDefaults`, le risorse del bundle, e i
  **profili monitor JSON** in `Resources/Profiles/` (bundle) e
  `~/Library/Application Support/BrightSync/Profiles/` (addon utente: l'app crea
  la cartella se manca, poi legge soltanto i JSON che contiene). Nessun altro
  accesso al filesystem.

## Controllo dei monitor

L'app usa due meccanismi, entrambi reversibili e a livello display (nessuna
scrittura su kernel):

- **Gamma software (API pubbliche CoreGraphics)**: `CGSetDisplayTransferByFormula`
  e `CGDisplayRestoreColorSyncSettings`. È il backend universale di compatibilità.
- **DDC/CI hardware (API privata IOKit `IOAVService*`)**: usata in `BSDDCBackend.m`
  per regolare luminosità/contrasto/nitidezza reali del monitor (gli stessi comandi
  del menu fisico, standard DDC/CI VCP). ⚠️ **Nota di trasparenza**: `IOAVService*`
  **non** è API pubblica documentata da Apple (è il metodo usato anche da
  MonitorControl/Lunar su Apple Silicon, dove non esiste alternativa pubblica per
  il DDC). Invia solo comandi I2C DDC/CI standard al monitor; nessun accesso
  privilegiato al sistema. Se preferisci evitarla, disattiva "Luminosità hardware
  (DDC)" e l'app usa solo la gamma pubblica.
- `ddcprobe.m` resta uno strumento diagnostico separato e facoltativo.

## Dipendenze e provenienza

- **Zero dipendenze di terze parti.** Solo framework di sistema: `Cocoa`,
  `CoreGraphics`, `ApplicationServices`, `IOKit`, `ServiceManagement` (avvio al
  login), `CoreLocation` (alba/tramonto, opzionale).
- **Nessun binario precompilato** in questo pacchetto: si compila dai sorgenti con
  `clang` (Command Line Tools).

## Firma del codice

- L'app si firma con un **certificato self-signed locale** (`make-cert.sh`), serve
  solo a mantenere stabile l'autorizzazione Accessibilità tra le build sulla
  stessa macchina.
- La **chiave privata resta nel portachiavi dello sviluppatore e NON è inclusa**
  in questo pacchetto. Ogni sviluppatore genera la propria.
- La password del `.p12` in `make-cert.sh` è generata a caso a ogni esecuzione:
  serve solo a trasportare il `.p12` temporaneo fino all'import nel portachiavi,
  non viene salvata e non è scritta nel repository.
- L'import limita l'accesso alla chiave **solo a `codesign`** (`-T /usr/bin/codesign`,
  **senza** `-A`): nessun'altra app può usare la chiave di firma senza prompt.
- Il certificato **non** è notarizzato/trusted da Gatekeeper: build locale, non
  pensata per distribuzione a utenti finali così com'è.

## Note per chi revisiona

- L'autorizzazione Accessibilità è di per sé potente (permetterebbe un tap su tutti
  i tasti): la garanzia è nel **codice**, dove la mask del tap contiene solo
  `NSEventTypeSystemDefined`, l'app agisce solo sui tasti luminosità e non
  salva/trasmette nulla (vedi sopra).
- Per un controllo completo: leggere `tapCallback`/`install` e `hotKeyHandler`/`registerHotKeys` in `BSEventTap.m` e i
  comandi DDC in `BSDDCBackend.m`.

## Comandi di verifica rapida

```sh
# NB: i grep escludono ddcprobe.m, che è uno strumento diagnostico SEPARATO e NON
# compilato nell'app (build.sh non lo include); usa printf solo lì, a mano.
grep -rn "URLSession\|CFNetwork\|socket(" --exclude=ddcprobe.m *.m   # atteso: nulla
grep -rn "IOAVService" BSDDCBackend.m                                # DDC hardware (API privata)
grep -rn "fopen\|writeToFile\|NSLog\|printf\|fprintf" --exclude=ddcprobe.m *.m  # atteso: nessun logging su file
grep -rn "os_log" --exclude=ddcprobe.m *.m                          # solo stato del tap e direzione dei tasti luminosità
grep -rn "osascript\|set dark mode" --exclude=ddcprobe.m *.m         # un solo comando fisso (switch tema)
```
