<#
  SIM7600 All-in-One Diagnostic & Fix
  Luis / SPARWAN — 2026
#>

#Requires -RunAsAdministrator

$ErrorActionPreference = "Continue"
$baudRate = 115200

Write-Host "`n======================================" -ForegroundColor Cyan
Write-Host " SIM7600 DIAGNOSTIC ALL-IN-ONE" -ForegroundColor Cyan
Write-Host "======================================`n" -ForegroundColor Cyan

# -------------------------------------------------------------
# STEP 1 — Redémarrage des services réseau mobile
# -------------------------------------------------------------
Write-Host "[1/5] Redemarrage des services WWAN / PhoneSvc..." -ForegroundColor Yellow
foreach ($svc in @("WwanSvc", "PhoneSvc", "NcbService")) {
    try {
        Restart-Service -Name $svc -Force -ErrorAction Stop
        Write-Host "  OK  $svc redemarre" -ForegroundColor Green
    } catch {
        Write-Host "  KO  $svc : $($_.Exception.Message)" -ForegroundColor Red
    }
}

# -------------------------------------------------------------
# STEP 2 — Inventaire des ports COM disponibles
# -------------------------------------------------------------
Write-Host "`n[2/5] Ports COM detectes :" -ForegroundColor Yellow
$ports = [System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object
if (-not $ports) {
    Write-Host "  Aucun port COM detecte. Modem non branche ou driver absent." -ForegroundColor Red
    exit 1
}
$ports | ForEach-Object { Write-Host "  - $_" }

# -------------------------------------------------------------
# STEP 3 — Auto-detection du AT port (envoie "AT" et cherche "OK")
# -------------------------------------------------------------
Write-Host "`n[3/5] Recherche du AT port..." -ForegroundColor Yellow
$atPort = $null

function Send-AT {
    param($PortName, $Command, $WaitMs = 500)
    $p = New-Object System.IO.Ports.SerialPort $PortName, $baudRate, None, 8, one
    $p.ReadTimeout = 2000
    $p.NewLine = "`r"
    try {
        $p.Open()
        Start-Sleep -Milliseconds 100
        $p.DiscardInBuffer()
        $p.WriteLine($Command)
        Start-Sleep -Milliseconds $WaitMs
        $response = $p.ReadExisting()
        $p.Close()
        return $response
    } catch {
        if ($p.IsOpen) { $p.Close() }
        return $null
    }
}

foreach ($portName in $ports) {
    Write-Host "  Test $portName ... " -NoNewline
    $resp = Send-AT -PortName $portName -Command "AT"
    if ($resp -match "OK") {
        Write-Host "AT port trouve" -ForegroundColor Green
        $atPort = $portName
        break
    } else {
        Write-Host "pas de reponse" -ForegroundColor DarkGray
    }
}

if (-not $atPort) {
    Write-Host "`n  Aucun AT port ne repond. Causes possibles :" -ForegroundColor Red
    Write-Host "  - Le modem est en PID 9011 (mode par defaut). Relance ton script CUSBPIDSWITCH=9003."
    Write-Host "  - Un autre programme occupe le port (fermer PuTTY, autre PowerShell)."
    Write-Host "  - Driver SimTech HS-USB absent (verifier dans devmgmt.msc)."
    exit 1
}

# -------------------------------------------------------------
# STEP 4 — Suite de diagnostic AT
# -------------------------------------------------------------
Write-Host "`n[4/5] Diagnostic AT sur $atPort :" -ForegroundColor Yellow

$tests = [ordered]@{
    "AT"              = "Test communication"
    "ATI"             = "Identification module"
    "AT+CPIN?"        = "Etat SIM (doit etre READY)"
    "AT+CCID"         = "ICCID carte SIM"
    "AT+CIMI"         = "IMSI (identite abonne)"
    "AT+CSQ"          = "Qualite signal (premiere valeur > 10 = OK)"
    "AT+COPS?"        = "Operateur enregistre"
    "AT+CREG?"        = "Enregistrement reseau (x,1 ou x,5 = OK)"
    "AT+CGREG?"       = "Enregistrement GPRS"
    "AT+CEREG?"       = "Enregistrement LTE"
}

$results = @{}

foreach ($cmd in $tests.Keys) {
    $desc = $tests[$cmd]
    Write-Host "`n  >>> $cmd  ($desc)" -ForegroundColor Cyan
    $resp = Send-AT -PortName $atPort -Command $cmd -WaitMs 700
    if ($resp) {
        $clean = ($resp -split "`r`n" | Where-Object { $_ -and $_ -notmatch "^\s*$" -and $_ -ne $cmd }) -join " | "
        Write-Host "      $clean"
        $results[$cmd] = $resp
    } else {
        Write-Host "      (pas de reponse)" -ForegroundColor DarkGray
        $results[$cmd] = ""
    }
}

# -------------------------------------------------------------
# STEP 5 — Interpretation et verdict
# -------------------------------------------------------------
Write-Host "`n[5/5] Analyse des resultats :" -ForegroundColor Yellow

$simOk = $false
$networkOk = $false
$signalOk = $false

# CPIN
if ($results["AT+CPIN?"] -match "READY") {
    Write-Host "  OK  SIM detectee et deverrouillee" -ForegroundColor Green
    $simOk = $true
} elseif ($results["AT+CPIN?"] -match "SIM PIN") {
    Write-Host "  !!  SIM verrouillee par PIN. Utiliser : AT+CPIN=`"xxxx`"" -ForegroundColor Yellow
} elseif ($results["AT+CPIN?"] -match "ERROR|not inserted|CME ERROR: 10") {
    Write-Host "  KO  SIM non detectee par le modem" -ForegroundColor Red
    Write-Host "      Causes : faux contact, adaptateur nano/micro defaillant, SIM endommagee."
} else {
    Write-Host "  ??  Etat SIM indetermine" -ForegroundColor DarkYellow
}

# CSQ
if ($results["AT+CSQ"] -match "\+CSQ:\s*(\d+),") {
    $rssi = [int]$Matches[1]
    if ($rssi -eq 99) {
        Write-Host "  KO  Aucun signal (CSQ=99)" -ForegroundColor Red
    } elseif ($rssi -lt 10) {
        Write-Host "  !!  Signal faible (CSQ=$rssi)" -ForegroundColor Yellow
        $signalOk = $true
    } else {
        Write-Host "  OK  Signal correct (CSQ=$rssi)" -ForegroundColor Green
        $signalOk = $true
    }
}

# CREG
if ($results["AT+CREG?"] -match "\+CREG:\s*\d+,([015])") {
    $stat = $Matches[1]
    switch ($stat) {
        "1" { Write-Host "  OK  Enregistre reseau local" -ForegroundColor Green; $networkOk = $true }
        "5" { Write-Host "  OK  Enregistre en roaming" -ForegroundColor Green; $networkOk = $true }
        "0" { Write-Host "  KO  Non enregistre, aucune recherche" -ForegroundColor Red }
    }
} elseif ($results["AT+CREG?"] -match "\+CREG:\s*\d+,2") {
    Write-Host "  !!  Recherche reseau en cours..." -ForegroundColor Yellow
} elseif ($results["AT+CREG?"] -match "\+CREG:\s*\d+,3") {
    Write-Host "  KO  Enregistrement refuse (SIM rejetee par operateur)" -ForegroundColor Red
}

# -------------------------------------------------------------
# Remediation proposee
# -------------------------------------------------------------
Write-Host "`n======================================" -ForegroundColor Cyan
Write-Host " ACTIONS RECOMMANDEES" -ForegroundColor Cyan
Write-Host "======================================" -ForegroundColor Cyan

if (-not $simOk) {
    Write-Host "`n> Tentative de reset logiciel du modem (AT+CFUN=1,1)..." -ForegroundColor Yellow
    $null = Send-AT -PortName $atPort -Command "AT+CFUN=1,1" -WaitMs 1000
    Write-Host "  Reset envoye. Attendre ~20s que le module reboot, puis relancer le script."
    Write-Host "`n> Si SIM toujours absente apres reset :"
    Write-Host "  1. Debrancher le dongle USB, attendre 10s, rebrancher"
    Write-Host "  2. Reinserer la SIM en verifiant le contact (adaptateur nano si besoin)"
    Write-Host "  3. Tester avec une autre SIM connue fonctionnelle"
    Write-Host "  4. Verifier que le SIM7600CE supporte bien les bandes de l'operateur FR"
    Write-Host "     (B1/B3/B8 en France ; CE = China Edition, bandes partielles)"
}
elseif ($simOk -and -not $networkOk) {
    Write-Host "`n> SIM OK mais pas de reseau. Forcer recherche operateur :"
    Write-Host "  AT+COPS=0   (mode automatique)"
    Write-Host "  AT+COPS=?   (liste des operateurs visibles - attention, peut prendre 1min)"
    Write-Host "`n> Verifier que le SIM7600CE couvre les bandes LTE FR (B3/B7/B20)."
}
elseif ($simOk -and $networkOk) {
    Write-Host "`n  Tout est OK cote modem. Si Windows ne voit toujours pas la SIM :"
    Write-Host "  - Le modem est probablement expose en mode serie uniquement, pas en MBIM"
    Write-Host "  - Verifier dans devmgmt.msc la presence d'un 'Mobile Broadband Device'"
    Write-Host "  - Sinon, le driver SimTech est en mode COM-only, reinstaller en mode NDIS/MBIM"
}

Write-Host "`n======================================`n" -ForegroundColor Cyan
