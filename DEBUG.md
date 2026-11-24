# BrightSync — Architettura, diagnostica e troubleshooting

Documento tecnico per sviluppatori. Nessun dato personale o specifico di una
macchina.

## Architettura (moduli)

| Modulo | Responsabilità |
|--------|----------------|
| `main.m` | bootstrap `NSApplication` (accessory) |
| `BSAppDelegate` | UI: status item + popover con layout dinamico (`relayout`) |
| `BSEngine` | stato (lum/contrasto/nitidezza/caldo), persistenza, caldo **e luminosità** automatici, scelta backend per-display |
| `BSGammaBackend` | gamma table (`CGSetDisplayTransferByFormula`) + Kelvin |
| `BSDDCBackend` | DDC/CI via `IOAVService` (VCP 0x10/0x12/0x87) + matching display↔servizio |
| `BSMonitorProfile` | profili monitor JSON (match per vendor/model, capacità) |
| `BSEventTap` | tasti luminosità (media-key NX_SYSDEFINED + F14/F15) |
| `BSSolar` | alba/tramonto (modalità 3 di caldo/luminosità automatici, via CoreLocation) |

## Come funziona

1. **Enumerazione display** — `CGGetActiveDisplayList`; si saltano gli integrati
   (`CGDisplayIsBuiltin`). Si agisce sugli **esterni**.
2. **Backend ibrido per-display** — per ogni monitor `BSEngine` sceglie:
   - **DDC** se supportato (probe in lettura, oppure forzato da profilo/UI):
     luminosità via VCP `0x10`, contrasto `0x12`, nitidezza `0x87`; il tono caldo
     resta sulla gamma (brightness gamma = 100, solo virata colore);
   - **gamma** altrimenti: luminosità + caldo insieme (fallback universale).
3. **Tono caldo in Kelvin** — `BSGammaBackend` converte la temperatura target in
   moltiplicatori RGB (corpo nero, Tanner Helland), ancorati al neutro 6500K
   (warmth 0 = nessuna virata). `BSEngine` mappa warmth 0–100 ↔ 6500–2700K lineare
   in mired.
4. **Profili monitor** — `BSMonitorProfile` carica i JSON dal bundle e dalla
   cartella utente; il match (vendor/model) può forzare il DDC e dichiarare quali
   controlli esporre, con scale per-controllo (`controlsMax`).
5. **Tasti luminosità** — `CGEventTap` (sessione) **solo** su `NSEventTypeSystemDefined`
   per i media-key Apple (codici 2/3), che consuma; il resto passa invariato. F14/F15
   (107/113) sono scorciatoie globali `RegisterEventHotKey` senza modificatori
   (funzionano anche con l'input sicuro attivo). Il tap richiede **Accessibilità**.
6. **Caldo e luminosità automatici** — `BSEngine.updateAutoWarmth` /
   `updateAutoBrightness` (+ `effectiveBrightness`): modalità *tema scuro* (osserva
   `AppleInterfaceThemeChangedNotification`), *orari* (timer al minuto) o
   *alba/tramonto* (`BSSolar` + `CoreLocation`, posizione in cache). Di notte la
   luminosità scende gradualmente e il tono si scalda; di giorno risale.
7. **Persistenza** — tutte le impostazioni in `NSUserDefaults`, riapplicate
   all'avvio.
8. **Switch tema chiaro/scuro** — `osascript` su *System Events* **in background**
   (non blocca il main); richiede **Automazione**.
9. **DDC fuori dal main thread** — tutto l'I/O I2C (lento) gira su una coda seriale
   dedicata in `BSDDCBackend`; i metodi pubblici sono non-bloccanti (scritture
   coalescate), così il callback dell'event tap non viene mai rallentato.

## DDC/CI: scritture vs letture

Su Apple Silicon (`IOAVService`) le **scritture** DDC sono affidabili, le
**letture** spesso no (su molti Samsung falliscono del tutto). Per questo il
supporto DDC non si rileva solo in lettura: c'è la modalità **forza DDC**
(write-only), attivabile da profilo monitor o dall'interruttore in Impostazioni.
Lo strumento `ddcprobe.m` resta utile per verificare a mano se un monitor risponde:

```sh
clang -fobjc-arc -framework Foundation -framework IOKit -o ddcprobe ddcprobe.m
./ddcprobe   # cambia la luminosità via DDC e dice quali display rispondono
```

Se i monitor **non** cambiano con `ddcprobe`, il DDC lì non è usabile → BrightSync
ricade automaticamente sulla gamma.

## Requisiti di build

- macOS 12+; `xcode-select --install` (Command Line Tools).
- `make-cert.sh` (firma stabile), `make-icon.sh` (icone), `build.sh` (compila).
- ImageMagick facoltativo (icona barra con sfondo trasparente; altrimenti fallback `sips`).

## Troubleshooting

| Sintomo | Causa / soluzione |
|--------|-------------------|
| I media-key luminosità non fanno nulla | Permesso Accessibilità non attivo (F14/F15 non ne hanno bisogno). Menù → *"Concedi permesso Accessibilità…"* e attiva l'app in *Impostazioni → Privacy e sicurezza → Accessibilità*. Dopo aver concesso, l'app **aggancia il tap automaticamente entro ~2s** (poll `AXIsProcessTrusted`): **niente riavvio**. |
| Permesso concesso ma i tasti ancora muti | La tastiera potrebbe mandare i tasti come F14/F15 invece dei media-key — gestiti da `BSEventTap` con `RegisterEventHotKey` (log: «scorciatoie F14/F15 registrate»). Controlla con `log show --last 1d --predicate 'subsystem == "com.local.brightsync"'`. |
| Il permesso si perde a ogni build | Due cause: (1) firma ad-hoc invece del cert stabile → lancia `./make-cert.sh`; (2) il bundle installato viene **cancellato** prima di ricopiarlo: cancellare un'app fa **purgare a macOS la sua voce TCC**. `build.sh` aggiorna `/Applications` **in-place** (`rsync`, niente `rm -rf`) proprio per questo. |
| Il permesso si perde dopo un reboot | App su **volume esterno**: la TCC è instabile. Installa in `/Applications` (disco interno). |
| Contrasto/nitidezza non compaiono | Sono mostrati solo se un profilo monitor li dichiara e il DDC è attivo. Aggiungi un profilo JSON per il tuo monitor (vedi README). |
| Nitidezza fuori scala / valori assurdi | La scala DDC del controllo non è 0–100: imposta `controlsMax` nel profilo (es. C49HG9x: sharpness 25 = OSD ×4). |
| La luminosità si resetta dopo logout/riavvio | La gamma viene azzerata dal sistema al logout. L'app la riapplica all'avvio (utile abbinare l'avvio al login). |
| Lo schermo è troppo scuro e ho chiuso l'app | Riavvia l'app e alza, oppure menù → *"Ripristina (neutro, 100%)"* (`CGDisplayRestoreColorSyncSettings`). |
| Nessun monitor esterno rilevato | L'app salta i display integrati; verifica che gli esterni siano attivi (`CGGetActiveDisplayList`). |
| Conflitto con altre app di luminosità (es. Lunar/MonitorControl) | Possono sovrascrivere la gamma. Chiudine una. |
| Lo switch tema non fa nulla / chiede un permesso | Serve **Automazione → System Events**: *Impostazioni → Privacy e sicurezza → Automazione*. Al primo click macOS chiede conferma. |

## Verifica permesso da terminale

```sh
# requisito di firma designato (deve ancorare al certificato, non al cdhash):
codesign -d -r- BrightSync.app
# atteso: identifier "<bundle-id>" and certificate leaf = H"…"
```

## Note di progetto

- Bundle identifier mantenuto costante anche dopo eventuali rinomine, così
  l'autorizzazione Accessibilità e le impostazioni salvate non si perdono.
- Il valore VCP di luminosità (per il probe DDC) è `0x10`; pacchetto I2C su Apple
  Silicon: chip `0x37`, data `0x51`, checksum con seed `0x6E ^ 0x51`.
