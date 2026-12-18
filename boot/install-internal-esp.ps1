<#
.SYNOPSIS
  Install the TW220 Linux boot chain on the tablet's INTERNAL EFI partition.

.DESCRIPTION
  The TW220 firmware (Ntmer 6.0.230710.BOOT.MXF.1.1.c1-00033-MAKENA-1):
    - does not boot from USB media, even with a boot entry pointing there;
    - ignores BootNext (bcdedit bootsequence), and only follows BootOrder;
    - checks only the first Authenticode signature (make-esp.sh strips the
      shim down to its Microsoft UEFI CA 2023 signature for this reason).
  So shim, MokManager, systemd-boot (grub.efi) and the UKIs live on the
  internal ESP next to Windows' files. Linux's root filesystem can stay on
  USB: the kernel brings up USB itself.

  Copies, from a staging folder made by boot/make-esp.sh:
    EFI\tw220\{shimaa64.efi,MokManager.efi,grub.efi,TW220-MOK.cer}
    EFI\Linux\*.efi
    loader\loader.conf
  Windows' own EFI\Microsoft and EFI\Boot are never touched.
  Then creates a "TW220 Linux" firmware entry (once) and, with -LinuxFirst,
  puts it first in BootOrder. systemd-boot's menu also lists Windows.

  Prerequisite: Microsoft UEFI CA 2023 in db (BRINGUP.md section A).

  Run elevated:
    powershell -ExecutionPolicy Bypass -File install-internal-esp.ps1 -Stage <folder> [-LinuxFirst]

  Undo:
    mountvol S: /S; Remove-Item -Recurse S:\EFI\tw220, S:\EFI\Linux, S:\loader; mountvol S: /D
    bcdedit /delete <id from linux-boot-entry-id.txt>
#>
param(
	[Parameter(Mandatory)] [string] $Stage,
	[switch] $LinuxFirst,
	[string] $IdFile = (Join-Path $env:USERPROFILE 'tw220-secureboot-backup\linux-boot-entry-id.txt')
)
$ErrorActionPreference = 'Stop'

$files = @('EFI\tw220\shimaa64.efi','EFI\tw220\MokManager.efi','EFI\tw220\grub.efi','EFI\tw220\TW220-MOK.cer','loader\loader.conf')
$files += Get-ChildItem -LiteralPath (Join-Path $Stage 'EFI\Linux') -Filter *.efi | ForEach-Object { "EFI\Linux\$($_.Name)" }
foreach ($f in $files) { if (-not (Test-Path -LiteralPath (Join-Path $Stage $f))) { throw "missing in stage: $f" } }

$need = ($files | ForEach-Object { (Get-Item -LiteralPath (Join-Path $Stage $_)).Length } | Measure-Object -Sum).Sum
& mountvol.exe S: /S
try {
	$free = (Get-PSDrive S).Free
	"ESP free {0:N1} MiB, need up to {1:N1} MiB" -f ($free/1MB), ($need/1MB)
	if ($need -gt $free + 1MB) { throw 'not enough space on the internal ESP' }
	New-Item -ItemType Directory -Force S:\EFI\tw220, S:\EFI\Linux, S:\loader | Out-Null
	foreach ($f in $files) {
		$src = Join-Path $Stage $f; $dst = Join-Path 'S:\' $f
		Copy-Item -LiteralPath $src -Destination $dst -Force
		if ((Get-FileHash -LiteralPath $src).Hash -ne (Get-FileHash -LiteralPath $dst).Hash) { throw "hash mismatch: $dst" }
		"  ok  $dst"
	}
	"ESP free now {0:N1} MiB" -f ((Get-PSDrive S).Free/1MB)
} finally { & mountvol.exe S: /D }

$id = if (Test-Path $IdFile) { (Get-Content $IdFile).Trim() } else { '' }
$fw = (& bcdedit.exe /enum firmware) -join "`n"
if (-not $id -or $fw -notmatch [regex]::Escape($id)) {
	$out = & bcdedit.exe /copy '{bootmgr}' /d 'TW220 Linux'
	$id = [regex]::Match(($out -join ' '), '\{[0-9a-fA-F-]+\}').Value
	if (-not $id) { throw "bcdedit /copy failed: $out" }
	& bcdedit.exe /set $id path '\EFI\tw220\shimaa64.efi' | Out-Null
	New-Item -ItemType Directory -Force (Split-Path $IdFile) | Out-Null
	Set-Content -Path $IdFile -Value $id
	"Created firmware entry $id"
} else { "Firmware entry exists: $id" }
if ($LinuxFirst) { & bcdedit.exe /set '{fwbootmgr}' displayorder $id /addfirst | Out-Null; 'Linux is first in BootOrder' }
& bcdedit.exe /enum '{fwbootmgr}'
