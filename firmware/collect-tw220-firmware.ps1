<#
Run ON THE ROBO & KALA TABLET, in Windows, from an elevated PowerShell:
    powershell -ExecutionPolicy Bypass -File .\collect-tw220-firmware.ps1 -Dest D:\tw220-fw

Read-only. It:
  1. copies the device-signed Qualcomm firmware the Linux DTS expects out of the DriverStore,
  2. copies TW220 SSC sensor configs, socinfo, sns_reg.conf, and Windows FastRPC sensor registry into sensors-rootfs\,
  3. writes a SHA-256 manifest,
  4. reports Secure Boot state and whether the db holds the 2023 Microsoft UEFI CA (needed by shim 16.1),
  5. reports BitLocker status (it never prints or saves the recovery key).
Copy the -Dest folder to the desktop as robo-kala-omarchy\firmware\tw220\.
#>
param(
    [Parameter(Mandatory = $true)][string]$Dest
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $Dest | Out-Null

# Names referenced by sc8280xp-ntmer-tw220.dts (firmware-name = "qcom/sc8280xp/Ntmer/tw220/...")
$wanted = @(
    'qcadsp8280.mbn',     # audio DSP (also battery/USB-C via pmic_glink)
    'qccdsp8280.mbn',     # compute DSP
    'qcslpi8280.mbn',     # sensors DSP
    'qcdxkmsuc8280.mbn',  # GPU zap shader
    'qcvss8280.mbn'       # video codec (iris)
)
# Protection-domain maps used by the in-kernel pd-mapper / remoteprocs
$extraPatterns = @('*adsp*.jsn', '*cdsp*.jsn', '*slpi*.jsn', '*battmgr*.jsn')

$repo = Join-Path $env:WINDIR 'System32\DriverStore\FileRepository'
$found = @{}
foreach ($name in $wanted) {
    $hits = Get-ChildItem -Path $repo -Recurse -Filter $name -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending
    if ($hits) {
        $src = $hits[0]
        Copy-Item $src.FullName -Destination (Join-Path $Dest $name) -Force
        $found[$name] = $src.FullName
        if ($hits.Count -gt 1) { Write-Host "note: $name has $($hits.Count) copies; took newest: $($src.FullName)" }
    } else {
        Write-Warning "missing: $name"
    }
}
foreach ($pat in $extraPatterns) {
    Get-ChildItem -Path $repo -Recurse -Filter $pat -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Group-Object Name | ForEach-Object {
            Copy-Item $_.Group[0].FullName -Destination (Join-Path $Dest $_.Name) -Force
            $found[$_.Name] = $_.Group[0].FullName
        }
}

# Collect TW220 SSC sensor configs, socinfo, sns_reg.conf, and FastRPC persistent registry (read-only)
$sensorRoot = Join-Path $Dest 'sensors-rootfs'
$cfgDst = Join-Path $sensorRoot 'sensors\config'
$regDst = Join-Path $sensorRoot 'sensors\registry'
$socDst = Join-Path $sensorRoot 'socinfo'
New-Item -ItemType Directory -Force -Path $cfgDst, $regDst, $socDst | Out-Null

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
function Copy-LfText([string]$Src, [string]$Dst) {
    $text = [System.IO.File]::ReadAllText($Src)
    $text = $text.Replace("`r`n", "`n").Replace("`r", "`n")
    [System.IO.File]::WriteAllText($Dst, $text, $utf8NoBom)
}

$sensorPkg = Get-ChildItem -Path $repo -Directory -Filter 'qcSensorsConfigQRD8280*' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
$sensorCfgCount = 0
$socCount = 0
$hasSnsRegConf = $false
if ($sensorPkg) {
    $jsonHits = Get-ChildItem -Path $sensorPkg.FullName -File -Filter '*.json' -ErrorAction SilentlyContinue
    foreach ($jf in $jsonHits) {
        Copy-Item $jf.FullName -Destination (Join-Path $cfgDst $jf.Name) -Force
        $sensorCfgCount++
    }
    $regConfSrc = Join-Path $sensorPkg.FullName 'sns_reg_config'
    if (Test-Path $regConfSrc) {
        Copy-LfText $regConfSrc (Join-Path $sensorRoot 'sensors\sns_reg.conf')
        $hasSnsRegConf = $true
    } else {
        Write-Warning "missing sns_reg_config in $($sensorPkg.FullName)"
    }
    foreach ($sf in @('hw_platform', 'platform_subtype', 'platform_subtype_id', 'platform_version', 'revision', 'soc_id')) {
        $sfSrc = Join-Path $sensorPkg.FullName $sf
        if (Test-Path $sfSrc) {
            Copy-LfText $sfSrc (Join-Path $socDst $sf)
            $socCount++
        } else {
            Write-Warning "missing socinfo file $sf in $($sensorPkg.FullName)"
        }
    }
} else {
    Write-Warning "missing DriverStore folder matching qcSensorsConfigQRD8280* (SSC sensors will not work)"
}

$winRegSrc = @(
    (Join-Path $env:WINDIR 'System32\fastRPC\persist\sensors\registry\registry'),
    (Join-Path $env:ProgramData 'fastRPC\persist\sensors\registry\registry')
) | Where-Object { Test-Path $_ } | Select-Object -First 1
$regFileCount = 0
if ($winRegSrc) {
    $regFiles = Get-ChildItem -Path $winRegSrc -File -ErrorAction SilentlyContinue
    foreach ($rf in $regFiles) {
        Copy-Item $rf.FullName -Destination (Join-Path $regDst $rf.Name) -Force
        $regFileCount++
    }
} else {
    Write-Warning "Windows FastRPC sensor registry not found under System32 or ProgramData; created empty $regDst"
}

$manifest = Join-Path $Dest 'MANIFEST.txt'
"Collected $(Get-Date -Format s) from $env:COMPUTERNAME" | Out-File -Encoding utf8 $manifest
(Get-CimInstance Win32_ComputerSystem | Select-Object Manufacturer, Model | Format-List | Out-String).Trim() |
    Out-File -Append -Encoding utf8 $manifest
foreach ($f in Get-ChildItem $Dest -File | Where-Object Name -ne 'MANIFEST.txt') {
    $h = (Get-FileHash $f.FullName -Algorithm SHA256).Hash
    "$h  $($f.Name)  <=  $($found[$f.Name])" | Out-File -Append -Encoding utf8 $manifest
}
@(
    ""
    "--- SSC sensors (sensors-rootfs) ---"
    ("driverstore_pkg: {0}" -f ($(if ($sensorPkg) { $sensorPkg.FullName } else { "MISSING" })))
    ("registry_src:    {0}" -f ($(if ($winRegSrc) { $winRegSrc } else { "MISSING" })))
    ("counts:          config/*.json=$sensorCfgCount  socinfo/*=$socCount  sns_reg.conf=$hasSnsRegConf  registry/*=$regFileCount")
) | Out-File -Append -Encoding utf8 $manifest
Get-Content $manifest

Write-Host "`n--- Secure Boot ---"
try {
    Write-Host "Secure Boot enabled: $(Confirm-SecureBootUEFI)"
    $db = [System.Text.Encoding]::ASCII.GetString((Get-SecureBootUEFI -Name db).Bytes)
    foreach ($ca in 'Microsoft Corporation UEFI CA 2011', 'Microsoft UEFI CA 2023', 'Windows UEFI CA 2023') {
        Write-Host ("db contains '{0}': {1}" -f $ca, $db.Contains($ca))
    }
    $dbx = (Get-SecureBootUEFI -Name dbx).Bytes.Length
    Write-Host "dbx size: $dbx bytes"
} catch {
    Write-Warning "Secure Boot query failed (run elevated): $_"
}

Write-Host "`n--- BitLocker (status only) ---"
try {
    Get-BitLockerVolume -MountPoint $env:SystemDrive |
        Select-Object MountPoint, VolumeStatus, ProtectionStatus, EncryptionPercentage | Format-List
    Write-Host "If protection is On: make sure the recovery key is saved (aka.ms/myrecoverykey) BEFORE touching boot settings."
} catch {
    Write-Warning "BitLocker query failed (run elevated): $_"
}
