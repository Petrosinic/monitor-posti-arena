<#
    Crea le DUE attivita' pianificate che lavorano mentre il PC e' acceso:

      1. il controllo dei posti, che avvisa su Telegram quando se ne liberano
      2. l'ascolto dei comandi, che risponde a /situazione sul bot

    Nessuna delle due sveglia il computer o lo tiene sveglio: a PC spento o in
    sospensione non fanno niente, e riprendono da sole appena torna acceso.

    Uso:
        .\Crea attivita pianificata.ps1              crea (o aggiorna) le attivita'
        .\Crea attivita pianificata.ps1 -Minuti 5    controllo ogni 5 minuti invece di 10
        .\Crea attivita pianificata.ps1 -Rimuovi     le cancella entrambe
#>

param(
    [int]$Minuti = 10,
    [switch]$Rimuovi
)

$ErrorActionPreference = "Stop"
$NomeAttivita = "Monitor posti Arena"
$NomeComandi = "Monitor posti Arena - comandi"
$Cartella = Split-Path -Parent $MyInvocation.MyCommand.Path

# Un turno di ascolto dura poco meno di questi minuti e poi il processo esce:
# lo rilancia la pianificazione. Se un turno muore si resta sordi per questi
# minuti, non per sempre.
$MinutiAscolto = 5

function Scrivi($testo, $colore = "Gray") { Write-Host $testo -ForegroundColor $colore }

# --- rimozione ------------------------------------------------------------ #

if ($Rimuovi) {
    foreach ($nome in @($NomeAttivita, $NomeComandi)) {
        try {
            Unregister-ScheduledTask -TaskName $nome -Confirm:$false
            Scrivi "Attivita' '$nome' rimossa." "Yellow"
        } catch {
            Scrivi "Nessuna attivita' chiamata '$nome' da rimuovere." "Yellow"
        }
    }
    Scrivi "Il monitor non partira' piu' da solo e il bot non rispondera' ai comandi." "Yellow"
    return
}

# --- controlli preliminari ------------------------------------------------ #

$Script = Join-Path $Cartella "monitor_arena.py"
if (-not (Test-Path $Script)) {
    Scrivi "ERRORE: non trovo monitor_arena.py accanto a questo script." "Red"
    Scrivi "Questo file deve stare nella cartella del monitor." "Red"
    return
}

$Pythonw = Join-Path $env:LOCALAPPDATA "Python\pythoncore-3.14-64\pythonw.exe"
if (-not (Test-Path $Pythonw)) {
    # ripiego: cerco pythonw accanto al python nel PATH
    $py = (Get-Command python -ErrorAction SilentlyContinue).Source
    if ($py) { $Pythonw = Join-Path (Split-Path -Parent $py) "pythonw.exe" }
}
if (-not (Test-Path $Pythonw)) {
    Scrivi "ERRORE: non trovo pythonw.exe (il Python senza finestra)." "Red"
    Scrivi "Dimmelo e adattiamo il percorso." "Red"
    return
}

$Config = Join-Path $Cartella "config.json"
$telegramOk = $false
if (Test-Path $Config) {
    $c = Get-Content $Config -Raw | ConvertFrom-Json
    $telegramOk = [bool]$c.telegram.bot_token -and [bool]$c.telegram.chat_id
}

Scrivi ""
Scrivi "Configurazione che sto per registrare:" "Cyan"
Scrivi "  1) $NomeAttivita"
Scrivi "     monitor_arena.py once     ogni $Minuti minuti, tutto il giorno, piu' uno all'accesso"
Scrivi "  2) $NomeComandi"
Scrivi "     monitor_arena.py comandi  ogni $MinutiAscolto minuti: risponde a /situazione sul bot"
Scrivi "  programma     $Pythonw"
Scrivi "  cartella      $Cartella"
Scrivi "  finestra      nessuna (pythonw non apre console)"
Scrivi ""

# --- creazione ------------------------------------------------------------ #

$azione = New-ScheduledTaskAction -Execute $Pythonw `
    -Argument "monitor_arena.py once" -WorkingDirectory $Cartella
$azioneComandi = New-ScheduledTaskAction -Execute $Pythonw `
    -Argument "monitor_arena.py comandi" -WorkingDirectory $Cartella

# DUE trigger, e il motivo conta.
#
# La ripetizione di un trigger parte quando quel trigger SCATTA. Attaccarla al
# solo trigger "all'accesso" sembra funzionare ma non funziona: se registri
# l'attivita' mentre sei gia' loggato, l'accesso e' gia' avvenuto, il trigger
# non scattera' fino al prossimo riavvio, e nel frattempo non gira niente.
# Si riconosce da "prossimo avvio" vuoto in Get-ScheduledTaskInfo.
#
# Quindi: un trigger GIORNALIERO che si riarma ogni giorno e ripete per 24 ore
# e' quello che garantisce la copertura continua; quello all'accesso serve solo
# a fare un controllo subito dopo il login invece di aspettare fino a $Minuti.
function New-TriggerRipetuto([int]$ogniMinuti) {
    $giornaliero = New-ScheduledTaskTrigger -Daily -At "00:00"
    $modello = New-ScheduledTaskTrigger -Once -At (Get-Date) `
        -RepetitionInterval (New-TimeSpan -Minutes $ogniMinuti) `
        -RepetitionDuration (New-TimeSpan -Days 1)
    $giornaliero.Repetition = $modello.Repetition
    return @($giornaliero, (New-ScheduledTaskTrigger -AtLogOn))
}

function New-ImpostazioniTask([int]$limiteMinuti) {
    # IgnoreNew conta per l'ascolto: due processi che interrogano Telegram
    # insieme si contendono i messaggi e l'API risponde "Conflict".
    return New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -MultipleInstances IgnoreNew `
        -StartWhenAvailable `
        -ExecutionTimeLimit (New-TimeSpan -Minutes $limiteMinuti)
}

Register-ScheduledTask -TaskName $NomeAttivita -Action $azione `
    -Trigger (New-TriggerRipetuto $Minuti) -Settings (New-ImpostazioniTask 5) -Force `
    -Description "Controlla i posti liberi per Il Lago dei Cigni e avvisa su Telegram. Gira solo a PC acceso." | Out-Null

# Il limite di esecuzione deve superare la durata del turno di ascolto,
# altrimenti Windows lo ucciderebbe prima che finisca da solo.
Register-ScheduledTask -TaskName $NomeComandi -Action $azioneComandi `
    -Trigger (New-TriggerRipetuto $MinutiAscolto) `
    -Settings (New-ImpostazioniTask ($MinutiAscolto + 5)) -Force `
    -Description "Ascolta i comandi del bot Telegram (/situazione). Gira solo a PC acceso." | Out-Null

Scrivi "Attivita' registrate." "Green"
Scrivi ""

if (-not $telegramOk) {
    Scrivi "ATTENZIONE: in config.json mancano bot_token o chat_id." "Yellow"
    Scrivi "Il monitor girera' ma non potra' avvisarti: lancia '1 - Configura Telegram.bat'." "Yellow"
    Scrivi ""
}

Scrivi "Faccio partire subito un controllo di verifica..." "Cyan"
Start-ScheduledTask -TaskName $NomeAttivita
Start-ScheduledTask -TaskName $NomeComandi
Start-Sleep -Seconds 45

# Verifica che conta davvero: senza un prossimo avvio l'attivita' esiste ma
# non ripetera' niente. E' l'errore in cui sono caduto la prima volta, e si
# vede solo guardando qui.
$tutteOk = $true
foreach ($nome in @($NomeAttivita, $NomeComandi)) {
    $info = Get-ScheduledTaskInfo -TaskName $nome
    Scrivi ""
    Scrivi "  $nome" "Cyan"
    Scrivi "  ultimo avvio      $($info.LastRunTime)"
    Scrivi "  esito             $($info.LastTaskResult)  (0 = tutto bene)"
    Scrivi "  prossimo avvio    $($info.NextRunTime)"
    if (-not $info.NextRunTime) { $tutteOk = $false }
}

Scrivi ""
if (-not $tutteOk) {
    Scrivi "ATTENZIONE: a un'attivita' manca il prossimo avvio programmato." "Red"
    Scrivi "Esiste ma non si ripetera'. Segnalamelo." "Red"
} else {
    Scrivi "Verificato: entrambe hanno un prossimo avvio previsto." "Green"
}

$log = Join-Path $Cartella "monitor.log"
if (Test-Path $log) {
    Scrivi ""
    Scrivi "Ultime righe del log:" "Cyan"
    Get-Content $log -Tail 4 | ForEach-Object { Scrivi "  $_" }
}

Scrivi ""
Scrivi "Fatto, ma solo mentre il PC e' acceso:" "Green"
Scrivi "  - controlla i posti ogni $Minuti minuti" "Green"
Scrivi "  - risponde a /situazione sul bot entro $MinutiAscolto minuti" "Green"
Scrivi "Per fermare tutto:  .\Crea attivita pianificata.ps1 -Rimuovi" "Gray"
