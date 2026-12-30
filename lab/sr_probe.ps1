# sr_probe.ps1 - can Windows turn a WAV file into Bulgarian text?
#
#   powershell -ExecutionPolicy Bypass -File sr_probe.ps1
#   powershell -ExecutionPolicy Bypass -File sr_probe.ps1 -Wav C:\temp\test.wav
#
# Best WAV format: 16 kHz, 16-bit, mono PCM (other PCM formats usually work too).
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less files as ANSI.

param([string]$Wav = "")

$ErrorActionPreference = "Continue"
Write-Host "=== 1. Recognizers in the registry ===" -ForegroundColor Cyan
$roots = @(
  @{ Name = "SAPI (classic)";        Path = "HKLM:\SOFTWARE\Microsoft\Speech\Recognizers\Tokens" },
  @{ Name = "OneCore (Settings)";    Path = "HKLM:\SOFTWARE\Microsoft\Speech_OneCore\Recognizers\Tokens" }
)
$oneCoreBg = @()
foreach ($r in $roots) {
  Write-Host "-- $($r.Name): $($r.Path)"
  if (-not (Test-Path $r.Path)) { Write-Host "   (key not found)"; continue }
  foreach ($k in Get-ChildItem $r.Path) {
    $name = (Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue).'(default)'
    $lang = (Get-ItemProperty (Join-Path $k.PSPath "Attributes") -ErrorAction SilentlyContinue).Language
    Write-Host ("   {0}  [lang {1}]  {2}" -f $k.PSChildName, $lang, $name)
    if ($r.Path -like "*OneCore*" -and "$lang" -match "(^|;)402($|;)") {
      $oneCoreBg += "HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech_OneCore\Recognizers\Tokens\" + $k.PSChildName
    }
  }
}

Write-Host ""
Write-Host "=== 2. What System.Speech (= SAPI) sees ===" -ForegroundColor Cyan
Add-Type -AssemblyName System.Speech
$installed = [System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers()
foreach ($ri in $installed) { Write-Host ("   {0,-6} {1}" -f $ri.Culture.Name, $ri.Name) }
$bg = $installed | Where-Object { $_.Culture.Name -eq "bg-BG" } | Select-Object -First 1
if ($bg) { Write-Host "   -> SAPI has a Bulgarian recognizer" -ForegroundColor Green }
else     { Write-Host "   -> SAPI does NOT see a Bulgarian recognizer" -ForegroundColor Yellow }

Write-Host ""
Write-Host "=== 3. Can SAPI load the OneCore Bulgarian recognizer? ===" -ForegroundColor Cyan
foreach ($id in $oneCoreBg) {
  try {
    $rec = New-Object -ComObject SAPI.SpInprocRecognizer
    $tok = New-Object -ComObject SAPI.SpObjectToken
    $tok.SetId($id, "", $false)
    $rec.Recognizer = $tok
    Write-Host "   OK: SAPI loaded $id" -ForegroundColor Green
  } catch {
    Write-Host "   NO: $id -> $($_.Exception.Message)" -ForegroundColor Yellow
  }
}
if ($oneCoreBg.Count -eq 0) { Write-Host "   (no OneCore recognizer with language 402 found)" }

if ($Wav -ne "") {
  Write-Host ""
  Write-Host "=== 4. Trying to transcribe $Wav ===" -ForegroundColor Cyan
  if (-not (Test-Path $Wav)) {
    Write-Host "   File not found: $Wav" -ForegroundColor Yellow
  } else {
    $use = $bg
    if (-not $use) {
      Write-Host "   No bg-BG in System.Speech, using the first installed one just for comparison..."
      $use = $installed | Select-Object -First 1
    }
    if ($use) {
      try {
        $eng = New-Object System.Speech.Recognition.SpeechRecognitionEngine($use)
        $eng.LoadGrammar((New-Object System.Speech.Recognition.DictationGrammar))
        $eng.SetInputToWaveFile((Resolve-Path $Wav).Path)
        $n = 0
        while ($true) {
          $res = $eng.Recognize()
          if ($res -eq $null) { break }
          Write-Host ("   [{0:N2}] {1}" -f $res.Confidence, $res.Text)
          $n++
        }
        Write-Host "   ($n phrases, recognizer: $($use.Culture.Name))"
      } catch {
        Write-Host "   Error: $($_.Exception.Message)" -ForegroundColor Yellow
      }
    } else {
      Write-Host "   No recognizers at all."
    }
  }
}

Write-Host ""
Write-Host "Copy the whole output and paste it in the chat." -ForegroundColor Cyan