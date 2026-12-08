# Prints the label of the Titan router connected to this PC by cable.
#
#   1. Takes the router's own credentials from the router (the first
#      request after a fresh flash or a reset button press needs no login).
#   2. Appends them to labels.csv next to this script: support finds a
#      lost label by MAC there.
#   3. Renders label.html (58 x 40 mm, two QR codes) with headless Chrome
#      or Edge and prints it on the label printer directly, so the default
#      printer of Windows does not matter.
#
# When the router has already given its label away (printed before), the
# label is printed again from labels.csv, found by the router's MAC.

param(
	[string]$Router = '192.168.14.1',
	[string]$Printer = 'Xprinter XP-365B'
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$csv = Join-Path $here 'labels.csv'

function Fail([string]$msg) {
	Write-Host ''
	Write-Host $msg -ForegroundColor Red
	exit 1
}

# --- 1. credentials ------------------------------------------------------
Write-Host "Роутер $Router..."
try {
	$d = Invoke-RestMethod -Uri "http://$Router/cgi-bin/panel?action=api_label" -TimeoutSec 15
} catch {
	Fail 'Роутер не отвечает. Проверьте кабель (порт LAN) и подождите, пока он загрузится.'
}

if ($d.error -eq 'login') {
	# Printed before: take it from our own records, by the router's MAC.
	$mac = ''
	$n = Get-NetNeighbor -IPAddress $Router -ErrorAction SilentlyContinue |
		Where-Object { $_.LinkLayerAddress -and $_.LinkLayerAddress -ne '00-00-00-00-00-00' } | Select-Object -First 1
	if ($n) { $mac = $n.LinkLayerAddress }
	if (-not $mac) {
		# Older Windows or an empty neighbour cache: ask arp.
		$line = (arp -a $Router) -match ('^\s*' + [regex]::Escape($Router) + '\s')
		if ($line) { $mac = ($line[0] -split '\s+')[2] }
	}
	$mac = ($mac -replace '-', ':').ToUpper()
	$row = $null
	if ($mac -and (Test-Path $csv)) {
		$row = Import-Csv $csv | Where-Object { $_.mac -eq $mac } | Select-Object -Last 1
	}
	if (-not $row) {
		Fail "Наклейку этого роутера уже печатали, а в labels.csv его ($mac) нет. Зажмите на роутере Reset на 3 секунды, дождитесь перезагрузки и запустите снова."
	}
	Write-Host "Наклейку уже печатали, берём данные из labels.csv ($mac)"
	$d = [pscustomobject]@{ ssid = $row.ssid; key = $row.key; user = 'admin'; pass = $row.pass; mac = $row.mac; ip = $row.ip }
} elseif ($d.error) {
	Fail 'У роутера нет своих паролей: на нём старая прошивка. Прошейте текущую.'
} else {
	# --- 2. records ------------------------------------------------------
	[pscustomobject]@{
		date = (Get-Date -Format 'yyyy-MM-dd HH:mm')
		mac  = $d.mac; ssid = $d.ssid; key = $d.key; pass = $d.pass; ip = $d.ip
	} | Export-Csv $csv -Append -NoTypeInformation -Encoding UTF8
}

Write-Host "Wi-Fi: $($d.ssid) / $($d.ssid)-5G   пароль: $($d.key)   настройки: admin / $($d.pass)"

# --- 3. render -----------------------------------------------------------
$browser = @(
	"$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
	"${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
	"$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe",
	"${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
	"$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $browser) { Fail 'Не найден Chrome или Edge.' }

$ssid5 = if ($d.ssid5) { $d.ssid5 } else { "$($d.ssid)-5G" }
$json = [pscustomobject]@{ ssid = $d.ssid; ssid5 = $ssid5; key = $d.key; user = 'admin'; pass = $d.pass; mac = $d.mac; ip = $d.ip } | ConvertTo-Json -Compress
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
$png = Join-Path $env:TEMP 'titan-label.png'
Remove-Item $png -ErrorAction SilentlyContinue
$page = 'file:///' + ((Join-Path $here 'label.html') -replace '\\', '/') + '?bare=1#d=' + $b64
$bprof = Join-Path $env:TEMP 'titan-label-browser'

# 58 x 40 mm is 219 x 151 CSS px; dpi/96 scales it to the printer's dots.
Add-Type -AssemblyName System.Drawing
$ps0 = New-Object System.Drawing.Printing.PrinterSettings
$ps0.PrinterName = $Printer
if (-not $ps0.IsValid) { Fail "Принтер '$Printer' не найден." }
$mg = $ps0.CreateMeasurementGraphics()
$dpi = $mg.DpiX
$mg.Dispose()
$scale = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.####}', $dpi / 96)
$bargs = @(
	'--headless=new', '--disable-gpu', '--hide-scrollbars', '--no-first-run',
	"--user-data-dir=$bprof", "--force-device-scale-factor=$scale",
	'--window-size=219,151', '--virtual-time-budget=4000',
	"--screenshot=$png", $page
)
Start-Process -FilePath $browser -ArgumentList $bargs -Wait -WindowStyle Hidden
if (-not (Test-Path $png)) { Fail 'Не удалось нарисовать наклейку.' }

# --- 4. print ------------------------------------------------------------
Add-Type -AssemblyName System.Drawing
$img = [System.Drawing.Image]::FromFile($png)
try {
	$doc = New-Object System.Drawing.Printing.PrintDocument
	$doc.PrinterSettings.PrinterName = $Printer
	if (-not $doc.PrinterSettings.IsValid) { Fail "Принтер '$Printer' не найден." }
	# Hundredths of an inch: 58 mm = 228, 40 mm = 157.
	$doc.DefaultPageSettings.PaperSize = New-Object System.Drawing.Printing.PaperSize('Titan 58x40', 228, 157)
	$doc.DefaultPageSettings.Margins = New-Object System.Drawing.Printing.Margins(0, 0, 0, 0)
	$doc.DefaultPageSettings.Landscape = $false
	$doc.DocumentName = "Titan label $($d.ssid)"
	$doc.PrintController = New-Object System.Drawing.Printing.StandardPrintController
	# Thermal printers print dots, not greys: the anti-aliased edges of the
	# rendering are cut to pure black or white (threshold) instead of being
	# dithered by the driver, and the picture goes 1:1 onto the printer's
	# dots (203 dpi), so nothing gets resampled.
	$attr = New-Object System.Drawing.Imaging.ImageAttributes
	$attr.SetThreshold(0.6)
	$doc.add_PrintPage({
		param($sender, $e)
		$gr = $e.Graphics
		$gr.PageUnit = [System.Drawing.GraphicsUnit]::Pixel
		$gr.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
		$gr.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
		$w = [int][Math]::Round(58 / 25.4 * $gr.DpiX)
		$h = [int][Math]::Round(40 / 25.4 * $gr.DpiY)
		$rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
		$gr.DrawImage($img, $rect, 0, 0, $img.Width, $img.Height, [System.Drawing.GraphicsUnit]::Pixel, $attr)
		$e.HasMorePages = $false
	})
	$doc.Print()
} finally {
	$img.Dispose()
}

Write-Host ''
Write-Host "Напечатано: $($d.ssid)" -ForegroundColor Green
